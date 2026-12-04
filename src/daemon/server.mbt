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
    Some(val) => val == "Bearer \{state.token}"
    None => false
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
    (@http.Post, "/apps/start") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.StartRequest, Error] = Ok(
        @protocol.parse_start_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid start request: \{e}",
          )
        Ok(start_req) => {
          let (ok, message) = state.start_app(start_req)
          let code = if ok { 200 } else { 400 }
          let reason = if ok { "OK" } else { "Bad Request" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/apply") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.StartRequest, Error] = Ok(
        @protocol.parse_start_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid apply request: \{e}",
          )
        Ok(apply_req) => {
          let (ok, message) = state.apply_app(apply_req, 300)
          let code = if ok { 200 } else { 400 }
          let reason = if ok { "OK" } else { "Bad Request" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/stop") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.NameRequest, Error] = Ok(
        @protocol.parse_name_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid stop request: \{e}",
          )
        Ok(name_req) => {
          let (ok, message) = state.stop_app(name_req.name)
          let code = if ok { 200 } else { 404 }
          let reason = if ok { "OK" } else { "Not Found" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/restart") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.NameRequest, Error] = Ok(
        @protocol.parse_name_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid restart request: \{e}",
          )
        Ok(name_req) => {
          let (ok, message) = state.restart_app(name_req.name)
          let code = if ok { 200 } else { 404 }
          let reason = if ok { "OK" } else { "Not Found" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/reload") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.ReloadRequest, Error] = Ok(
        @protocol.parse_reload_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid reload request: \{e}",
          )
        Ok(reload_req) => {
          let (ok, message) = state.reload_app(
            reload_req.name,
            reload_req.wait_ms,
          )
          let code = if ok { 200 } else { 404 }
          let reason = if ok { "OK" } else { "Not Found" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/scale") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.ScaleRequest, Error] = Ok(
        @protocol.parse_scale_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid scale request: \{e}",
          )
        Ok(scale_req) => {
          let (ok, message) = state.scale_app(
            scale_req.name,
            scale_req.instances,
          )
          let code = if ok { 200 } else { 400 }
          let reason = if ok { "OK" } else { "Bad Request" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/delete") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.NameRequest, Error] = Ok(
        @protocol.parse_name_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid delete request: \{e}",
          )
        Ok(name_req) => {
          let (ok, message) = state.delete_app(name_req.name)
          let code = if ok { 200 } else { 404 }
          let reason = if ok { "OK" } else { "Not Found" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
    (@http.Post, "/apps/flush") => {
      let body = conn.read_all()
      let parsed : Result[@protocol.FlushRequest, Error] = Ok(
        @protocol.parse_flush_request(body),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Err(e) =>
          send_api_resp(
            conn,
            400,
            "Bad Request",
            false,
            "invalid flush request: \{e}",
          )
        Ok(flush_req) => {
          let (ok, message) = state.flush_logs(flush_req.name)
          let code = if ok { 200 } else { 404 }
          let reason = if ok { "OK" } else { "Not Found" }
          send_api_resp(conn, code, reason, ok, message)
        }
      }
    }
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
pub async fn run_daemon(detach : Bool) -> Unit {
  if detach {
    ignore(@sys.setsid())
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  let home = @protocol.moond_home()
  let port = @protocol.moond_port()
  @fs.mkdir(home, recursive=true, allow_existing=true)
  @fs.mkdir(@protocol.logs_dir(home), recursive=true, allow_existing=true)
  let pid_file = @protocol.daemon_pid_file(home)
  let token_file = @protocol.daemon_token_file(home)
  let token = @protocol.generate_token()
  @fs.write_text(
    token_file,
    "\{token}\n",
    create_mode=@fs.CreateOrTruncate,
    permission=0o600,
  )
  @fs.write_text(
    pid_file,
    "\{@sys.getpid()}\n",
    create_mode=@fs.CreateOrTruncate,
  )
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  let server = @http.Server::Server(addr, reuse_addr=true)
  @async.with_task_group(async fn(group) {
    let state : DaemonState = {
      home,
      token,
      apps: Map([]),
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
}
