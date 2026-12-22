///|
fn resolve_proxy_base_port(
  proxy_port : Int32,
  proxy_base_port : Int32,
) -> Int32 {
  if proxy_base_port > 0 {
    proxy_base_port
  } else {
    proxy_port + 1
  }
}

///|
fn worker_proxy_port(app : ManagedApp, inst_id : Int32) -> Int32 {
  resolve_proxy_base_port(app.proxy_port, app.proxy_base_port) + inst_id
}

///|
fn collect_proxy_targets(app : ManagedApp) -> Array[(ManagedInstance, Int32)] {
  let preferred : Array[(ManagedInstance, Int32)] = []
  let fallback : Array[(ManagedInstance, Int32)] = []
  for inst in app.instances {
    if inst.status == "online" && !inst.draining {
      let port = worker_proxy_port(app, inst.id)
      if port > 0 && port <= 65535 {
        fallback.push((inst, port))
        if inst.health_status != "unhealthy" {
          preferred.push((inst, port))
        }
      }
    }
  }
  if preferred.length() > 0 {
    preferred
  } else {
    fallback
  }
}

///|
async fn read_with_idle_timeout(sock : @socket.Tcp, idle_ms : Int32) -> Bytes? {
  if idle_ms <= 0 {
    return sock.read() catch { _ => None }
  }
  @async.with_timeout(idle_ms, async fn() { sock.read() catch { _ => None } }) catch {
    _ => None
  }
}

///|
async fn relay_tcp_bidirectional(
  client : @socket.Tcp,
  upstream : @socket.Tcp,
  idle_ms : Int32,
) -> Unit {
  @async.with_task_group(fn(g) {
    g.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      while true {
        let chunk = read_with_idle_timeout(client, idle_ms)
        match chunk {
          None => break
          Some(bytes) =>
            if bytes.length() > 0 {
              upstream.write(bytes) catch {
                _ => break
              }
            }
        }
      }
    })
    g.spawn_bg(allow_failure=true, async fn() {
      while true {
        let chunk = read_with_idle_timeout(upstream, idle_ms)
        match chunk {
          None => break
          Some(bytes) =>
            if bytes.length() > 0 {
              client.write(bytes) catch {
                _ => break
              }
            }
        }
      }
      g.return_immediately()
    })
  }) catch {
    _ => ()
  }
}

///|
/// Reserve one app-level connection slot before the first await (TCP connect),
/// otherwise concurrent accepts can all observe the same pre-connect count and
/// overshoot `proxy_max_conns`. `proxy_max_conns <= 0` means unlimited and does
/// not modify the counter.
fn try_reserve_proxy_slot(app : ManagedApp) -> Bool {
  if app.proxy_max_conns <= 0 {
    return true
  }
  if app.proxy_active_conns >= app.proxy_max_conns {
    return false
  }
  app.proxy_active_conns = app.proxy_active_conns + 1
  true
}

///|
fn release_proxy_app_slot(app : ManagedApp) -> Unit {
  app.proxy_active_conns = if app.proxy_active_conns > 0 {
    app.proxy_active_conns - 1
  } else {
    0
  }
}

///|
fn release_proxy_instance_slot(inst : ManagedInstance) -> Unit {
  inst.active_conns = if inst.active_conns > 0 {
    inst.active_conns - 1
  } else {
    0
  }
}

///|
async fn handle_proxy_client(app : ManagedApp, client : @socket.Tcp) -> Unit {
  defer client.close()
  // Capture whether this call reserved a slot: configuration may be reloaded
  // while connecting, and the matching release must still happen exactly once.
  let reserved = app.proxy_max_conns > 0
  if !try_reserve_proxy_slot(app) {
    return
  }
  defer (if reserved { release_proxy_app_slot(app) })
  let targets = collect_proxy_targets(app)
  if targets.length() == 0 {
    return
  }
  let n = targets.length()
  let start = app.proxy_rr % n
  app.proxy_rr = (app.proxy_rr + 1) & 0x3fffffff
  for attempt = 0; attempt < n; attempt = attempt + 1 {
    let (inst, port) = targets[(start + attempt) % n]
    let upstream_opt : @socket.Tcp? = @async.with_timeout(1500, async fn() {
      let addr = @socket.Addr::parse("127.0.0.1:\{port}")
      Some(@socket.Tcp::connect(addr))
    }) catch {
      _ => None
    }
    match upstream_opt {
      Some(upstream) => {
        // Instance counters only describe established upstream connections;
        // the app-level slot is already held during all connect attempts.
        inst.active_conns = inst.active_conns + 1
        defer {
          upstream.close()
          release_proxy_instance_slot(inst)
        }
        relay_tcp_bidirectional(client, upstream, app.proxy_idle_ms)
        return
      }
      None => continue
    }
  }
}

///|
async fn DaemonState::start_app_proxy(
  self : DaemonState,
  app : ManagedApp,
) -> (Bool, String) {
  if app.proxy_port <= 0 {
    return (true, "")
  }
  match app.proxy_server {
    Some(_) => return (true, "")
    None => ()
  }
  if app.proxy_port > 65535 {
    return (false, "proxy_port must be between 1 and 65535")
  }
  let server_res : Result[@socket.TcpServer, Error] = try {
    let addr = @socket.Addr::parse("0.0.0.0:\{app.proxy_port}")
    Ok(@socket.TcpServer::TcpServer(addr, reuse_addr=true))
  } catch {
    e => Err(e)
  }
  let server = match server_res {
    Ok(s) => s
    Err(e) =>
      return (false, "failed to bind proxy port \{app.proxy_port}: \{e}")
  }
  app.proxy_server = Some(server)
  let task = self.group.spawn(allow_failure=true, async fn() {
    server.run_forever(
      async fn(client) { handle_proxy_client(app, client) },
      allow_failure=true,
    ) catch {
      _ => ()
    }
  })
  app.proxy_task = Some(task)
  (true, "")
}

///|
async fn ManagedApp::stop_proxy(self : ManagedApp) -> Unit nocancel {
  // Take both handles before awaiting so concurrent cleanup cannot wait on the
  // same task or close the server while AcceptEx cancellation still needs it.
  let server = self.proxy_server
  let task = self.proxy_task
  self.proxy_server = None
  self.proxy_task = None
  // On Windows, cancelling a pending AcceptEx requires the listening socket to
  // remain open. Closing it first makes CancelIoEx fail and can leave the
  // coroutine waiting for an IOCP completion that was detached from the loop.
  match task {
    Some(task) => {
      task.cancel()
      @async.protect_from_cancel(async fn() {
        ignore(task.wait() catch { _ => () })
      }) catch {
        _ => ()
      }
    }
    None => ()
  }
  match server {
    Some(server) => server.close()
    None => ()
  }
}
