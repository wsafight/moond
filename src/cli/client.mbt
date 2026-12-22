///|
async fn eprintln(msg : String) -> Unit {
  @stdio.stderr.write(@utf8.encode("\{msg}\n")) catch {
    _ => println(msg)
  }
}

///|
async fn read_auth_headers() -> Map[@http.CaseInsensitiveString, String] {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  let token_path = @protocol.daemon_token_file(@protocol.moond_home())
  let raw = @fs.read_text(token_path) catch { _ => "" }
  let token = raw.trim().to_owned()
  if token.length() > 0 {
    headers[@http.CaseInsensitiveString("authorization")] = "Bearer \{token}"
  }
  headers
}

///|
async fn is_daemon_online(port : Int32) -> Bool {
  let url = "\{@protocol.daemon_base_url(port)}/health"
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.get(url),
  ) catch {
    e => Err(e)
  }
  match res {
    Ok((hdr, _)) => hdr.code == 200
    Err(_) => false
  }
}

///|
async fn is_daemon_pid_alive(home : String) -> Bool {
  let pid_file = @protocol.daemon_pid_file(home)
  let exists = @fs.exists(pid_file) catch { _ => false }
  if !exists {
    return false
  }
  let raw = @fs.read_text(pid_file) catch { _ => "" }
  let pid_str = raw.trim().to_owned()
  let pid = @string.parse_int(pid_str) catch { _ => 0 }
  @sys.is_alive(pid)
}

///|
async fn ensure_daemon_running(exe_path : String, port : Int32) -> Bool {
  if is_daemon_online(port) {
    return true
  }
  let home = @protocol.moond_home()
  @fs.mkdir(home, recursive=true, allow_existing=true)
  @fs.mkdir(@protocol.logs_dir(home), recursive=true, allow_existing=true)
  // Avoid duplicate spawn if another daemon process is already starting up
  if !is_daemon_pid_alive(home) {
    let log_file = @protocol.daemon_log_file(home)
    let orphan = @process.spawn_orphan(
      exe_path,
      ["daemon", "--detach"],
      stdin=@process.Empty,
      stdout=@process.AppendFile(log_file),
      stderr=@process.AppendFile(log_file),
    )
    orphan.close()
  }
  for i = 0; i < 60; i = i + 1 {
    @async.sleep(50)
    if is_daemon_online(port) {
      return true
    }
  }
  false
}

///|
async fn post_api(
  port : Int32,
  path : String,
  payload : Json,
) -> (Bool, String) {
  let url = "\{@protocol.daemon_base_url(port)}\{path}"
  let headers = read_auth_headers()
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.post_json(url, payload, headers~),
  ) catch {
    e => Err(e)
  }
  match res {
    Err(e) => (false, "failed to reach moond daemon: \{e}")
    Ok((hdr, body)) => {
      let parsed : Result[@protocol.ApiResponse, Error] = Ok(
        @json.from_json(body.json()),
      ) catch {
        e => Err(e)
      }
      match parsed {
        Ok(api_resp) => (api_resp.ok && hdr.code < 400, api_resp.message)
        Err(_) => (hdr.code < 400, "status \{hdr.code}")
      }
    }
  }
}

///|
async fn load_config_requests(
  config_path : String,
  default_cwd : String,
  env_profile : String,
  only_name : String,
) -> Array[@protocol.StartRequest]? {
  let text = @fs.read_text(config_path) catch {
    e => {
      eprintln("[moond] error: failed to read '\{config_path}': \{e}")
      return None
    }
  }
  let absolute_config = @protocol.resolve_cwd(default_cwd, config_path)
  let config_dir = @protocol.config_dirname(absolute_config)
  let reqs = @protocol.parse_config_json(text, config_dir, env_profile~) catch {
    e => {
      eprintln("[moond] error: invalid config '\{config_path}': \{e}")
      return None
    }
  }
  if only_name.length() == 0 {
    return Some(reqs)
  }
  let filtered : Array[@protocol.StartRequest] = []
  for req in reqs {
    if req.name == only_name {
      filtered.push(req)
    }
  }
  if filtered.length() == 0 {
    eprintln("[moond] error: app '\{only_name}' not found in '\{config_path}'")
    return None
  }
  Some(filtered)
}
