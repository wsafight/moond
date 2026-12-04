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
fn collect_proxy_targets(app : ManagedApp) -> Array[Int32] {
  let preferred : Array[Int32] = []
  let fallback : Array[Int32] = []
  for inst in app.instances {
    if inst.status == "online" {
      let port = worker_proxy_port(app, inst.id)
      if port > 0 && port <= 65535 {
        fallback.push(port)
        if inst.health_status != "unhealthy" {
          preferred.push(port)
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
async fn relay_tcp_bidirectional(
  client : @socket.Tcp,
  upstream : @socket.Tcp,
) -> Unit {
  @async.with_task_group(fn(g) {
    g.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      while true {
        let chunk = client.read() catch { _ => None }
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
        let chunk = upstream.read() catch { _ => None }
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
async fn handle_proxy_client(app : ManagedApp, client : @socket.Tcp) -> Unit {
  defer client.close()
  let targets = collect_proxy_targets(app)
  if targets.length() == 0 {
    return
  }
  let n = targets.length()
  let start = app.proxy_rr % n
  app.proxy_rr = (app.proxy_rr + 1) & 0x3fffffff
  for attempt = 0; attempt < n; attempt = attempt + 1 {
    let port = targets[(start + attempt) % n]
    let upstream_opt : @socket.Tcp? = try {
      @async.with_timeout(1500, async fn() {
        let addr = @socket.Addr::parse("127.0.0.1:\{port}")
        Some(@socket.Tcp::connect(addr))
      })
    } catch {
      _ => None
    }
    match upstream_opt {
      Some(upstream) => {
        defer upstream.close()
        relay_tcp_bidirectional(client, upstream)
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
  match self.proxy_server {
    Some(server) => {
      server.close()
      self.proxy_server = None
    }
    None => ()
  }
  match self.proxy_task {
    Some(task) => {
      task.cancel()
      @async.protect_from_cancel(async fn() {
        ignore(task.wait() catch { _ => () })
      }) catch {
        _ => ()
      }
      self.proxy_task = None
    }
    None => ()
  }
}
