///|
async fn send_json(
  conn : @http.ServerConnection,
  status : Int32,
  reason : String,
  payload : Json,
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers[@http.CaseInsensitiveString("content-type")] = "application/json; charset=utf-8"
  conn.send_response(status, reason, extra_headers=headers)
  let bytes = @utf8.encode(payload.stringify())
  conn.write(bytes)
  conn.end_response()
}

///|
async fn send_api_resp(
  conn : @http.ServerConnection,
  status : Int32,
  reason : String,
  ok : Bool,
  message : String,
) -> Unit {
  let resp : @protocol.ApiResponse = { ok, message, }
  send_json(conn, status, reason, @json.ToJson::to_json(resp))
}

///|
fn is_authorized(state : DaemonState, req : @http.RequestHeader) -> Bool {
  match req.headers.get(@http.CaseInsensitiveString("authorization")) {
    Some(val) => @protocol.constant_time_eq(val, "Bearer \{state.token}")
    None => false
  }
}

///|
async fn[T] handle_json_post(
  conn : @http.ServerConnection,
  label : String,
  fail_status : Int32,
  fail_reason : String,
  parser : (Bytes) -> T raise,
  action : async (T) -> (Bool, String),
) -> Unit {
  let body = conn.read_all()
  let parsed : Result[T, Error] = Ok(parser(body)) catch { e => Err(e) }
  match parsed {
    Err(e) =>
      send_api_resp(conn, 400, "Bad Request", false, "invalid \{label}: \{e}")
    Ok(req) => {
      let (ok, message) = action(req)
      let code = if ok { 200 } else { fail_status }
      let reason = if ok { "OK" } else { fail_reason }
      send_api_resp(conn, code, reason, ok, message)
    }
  }
}

///|
async fn handle_request(
  state : DaemonState,
  req : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Unit {
  if req.meth == @http.Get && req.path == "/health" {
    send_api_resp(conn, 200, "OK", true, "ok")
    return
  }
  if !is_authorized(state, req) {
    conn.skip_request_body() catch {
      _ => ()
    }
    send_api_resp(conn, 401, "Unauthorized", false, "unauthorized")
    return
  }
  match (req.meth, req.path) {
    (@http.Get, "/apps") => {
      let resp : @protocol.AppsResponse = {
        ok: true,
        now_ms: @async.now(),
        daemon_pid: @sys.getpid(),
        apps: state.list_apps(),
      }
      send_json(conn, 200, "OK", @json.ToJson::to_json(resp))
    }
    (@http.Get, "/metrics") => {
      let body = format_prometheus_metrics(state.list_apps())
      let headers : Map[@http.CaseInsensitiveString, String] = Map([])
      headers[@http.CaseInsensitiveString("content-type")] = "text/plain; version=0.0.4; charset=utf-8"
      conn.send_response(200, "OK", extra_headers=headers)
      conn.write(@utf8.encode(body))
      conn.end_response()
    }
    (@http.Post, "/apps/ready") =>
      handle_json_post(
        conn,
        "ready request",
        404,
        "Not Found",
        @protocol.parse_ready_request,
        fn(ready_req) {
          state.mark_instance_ready(ready_req.name, ready_req.id)
        },
      )
    (@http.Post, "/apps/start") =>
      handle_json_post(
        conn,
        "start request",
        400,
        "Bad Request",
        @protocol.parse_start_request,
        async fn(start_req) { state.start_app(start_req) },
      )
    (@http.Post, "/apps/apply") =>
      handle_json_post(
        conn,
        "apply request",
        400,
        "Bad Request",
        @protocol.parse_apply_request,
        async fn(apply_req) {
          state.apply_app(apply_req.app, apply_req.wait_ms)
        },
      )
    (@http.Post, "/apps/stop") =>
      handle_json_post(
        conn,
        "stop request",
        404,
        "Not Found",
        @protocol.parse_name_request,
        async fn(name_req) { state.stop_app(name_req.name) },
      )
    (@http.Post, "/apps/restart") =>
      handle_json_post(
        conn,
        "restart request",
        404,
        "Not Found",
        @protocol.parse_name_request,
        async fn(name_req) { state.restart_app(name_req.name) },
      )
    (@http.Post, "/apps/reload") =>
      handle_json_post(
        conn,
        "reload request",
        404,
        "Not Found",
        @protocol.parse_reload_request,
        async fn(reload_req) {
          state.reload_app(reload_req.name, reload_req.wait_ms)
        },
      )
    (@http.Post, "/apps/scale") =>
      handle_json_post(
        conn,
        "scale request",
        400,
        "Bad Request",
        @protocol.parse_scale_request,
        async fn(scale_req) {
          state.scale_app(scale_req.name, scale_req.instances)
        },
      )
    (@http.Post, "/apps/delete") =>
      handle_json_post(
        conn,
        "delete request",
        404,
        "Not Found",
        @protocol.parse_name_request,
        async fn(name_req) { state.delete_app(name_req.name) },
      )
    (@http.Post, "/apps/flush") =>
      handle_json_post(
        conn,
        "flush request",
        404,
        "Not Found",
        @protocol.parse_flush_request,
        async fn(flush_req) { state.flush_logs(flush_req.name) },
      )
    (@http.Post, "/state/save") => {
      conn.skip_request_body() catch {
        _ => ()
      }
      let (ok, message) = state.save_state()
      let code = if ok { 200 } else { 500 }
      let reason = if ok { "OK" } else { "Internal Server Error" }
      send_api_resp(conn, code, reason, ok, message)
    }
    (@http.Post, "/state/resurrect") => {
      conn.skip_request_body() catch {
        _ => ()
      }
      let (ok, message) = state.resurrect_state()
      let code = if ok { 200 } else { 400 }
      let reason = if ok { "OK" } else { "Bad Request" }
      send_api_resp(conn, code, reason, ok, message)
    }
    (@http.Post, "/daemon/stop") => {
      conn.skip_request_body() catch {
        _ => ()
      }
      send_api_resp(conn, 200, "OK", true, "moond daemon shutting down")
      state.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        @async.sleep(50)
        state.stop_all()
        state.group.return_immediately()
      })
    }
    _ => send_api_resp(conn, 404, "Not Found", false, "not found: \{req.path}")
  }
}

///|
pub async fn run_daemon(detach : Bool) -> Int32 {
  if detach {
    ignore(@sys.setsid())
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  let home = @protocol.moond_home()
  let port = @protocol.moond_port()
  @fs.mkdir(home, recursive=true, allow_existing=true)
  @fs.mkdir(@protocol.logs_dir(home), recursive=true, allow_existing=true)
  @fs.chmod(home, 0o700) catch {
    _ => ()
  }
  @fs.chmod(@protocol.logs_dir(home), 0o700) catch {
    _ => ()
  }
  let lock_path = "\{home}/daemon.lock"
  let lock_file = @fs.open(
    lock_path,
    mode=@fs.ReadWrite,
    create_mode=@fs.CreateOrTruncate,
    permission=0o600,
  ) catch {
    e => {
      println("[moond] failed to open daemon lock \{lock_path}: \{e}")
      return 1
    }
  }
  defer lock_file.close()
  let locked = lock_file.try_lock(@fs.Exclusive) catch {
    e => {
      println("[moond] failed to lock \{lock_path}: \{e}")
      false
    }
  }
  if !locked {
    println("[moond] another daemon is already using \{home}")
    return 1
  }
  defer lock_file.unlock()
  @fs.chmod(lock_path, 0o600) catch {
    _ => ()
  }
  let pid_file = @protocol.daemon_pid_file(home)
  let token_file = @protocol.daemon_token_file(home)
  let sock_file = @protocol.socket_file(home)
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  // Bind port BEFORE writing token/pid files so a duplicate daemon cannot clobber an active daemon's credentials.
  let server = @http.Server::Server(addr, reuse_addr=true)
  ignore(@sys.uds_start_bridge(sock_file, port))
  let token = @protocol.generate_token()
  let token_tmp = "\{token_file}.tmp"
  @fs.write_text(
    token_tmp,
    "\{token}\n",
    create_mode=@fs.CreateOrTruncate,
    permission=0o600,
  )
  @fs.rename(token_tmp, token_file, replace=true)
  let pid_tmp = "\{pid_file}.tmp"
  @fs.write_text(
    pid_tmp,
    "\{@sys.getpid()}\n",
    create_mode=@fs.CreateOrTruncate,
    permission=0o600,
  )
  @fs.rename(pid_tmp, pid_file, replace=true)
  @fs.chmod(pid_file, 0o600) catch {
    _ => ()
  }
  @async.with_task_group(async fn(group) {
    let state : DaemonState = {
      home,
      port,
      token,
      apps: Map([]),
      worker_launcher: if @sys.platform_name() == "windows" {
        ""
      } else {
        @sys.current_exe_path()
      },
      shutting_down: false,
      group,
    }
    state.start_log_rotation_loop()
    state.start_watch_loop()
    state.start_metrics_and_guard_loop()
    state.start_health_check_loop()
    state.start_cron_loop()
    group.add_defer(async fn() nocancel {
      state.stop_all()
      @sys.uds_stop_bridge(sock_file)
      server.close()
      @fs.remove(pid_file, allow_missing=true) catch {
        _ => ()
      }
      @fs.remove(token_file, allow_missing=true) catch {
        _ => ()
      }
    })
    server.run_forever(
      async fn(req, conn) { handle_request(state, req, conn) },
      allow_failure=true,
    )
  })
  0
}
