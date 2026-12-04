///|
const VERSION : String = "0.1.0"

///|
fn print_help() -> Unit {
  println(
    (
      #|moond - Lightweight native process manager for MoonBit
      #|
      #|Usage:
      #|  moond start [options] <cmd> [args...]        Start and supervise an app
      #|  moond start <config.json>                    Start apps from moond.json
      #|  moond ls                                     List managed apps and instances
      #|  moond logs <name> [-n <lines>] [--err] [-f]  Show or follow app logs
      #|  moond flush [name]                           Truncate logs for one or all apps
      #|  moond stop <name>                            Gracefully stop an app
      #|  moond restart <name>                         Restart an app
      #|  moond delete <name>                          Stop and remove an app
      #|  moond save                                   Save running app list to state.json
      #|  moond resurrect                              Restore apps from state.json
      #|  moond kill                                   Stop all apps and exit daemon
      #|  moond daemon [--detach]                      Run the daemon process
      #|  moond version                                Show version
      #|  moond help                                   Show this help
      #|
      #|Start options:
      #|  --name, -n <name>          App name (default: command basename)
      #|  -i, --instances <count>    Number of instances (default: 1)
      #|  -e, --env KEY=VAL          Set environment variable (repeatable)
      #|  --cwd <dir>                Working directory (default: current dir)
      #|  --max-restarts <count>     Max consecutive restarts (default: 15)
      #|  --restart-delay <ms>       Base backoff delay in ms (default: 1000)
      #|  --min-uptime <ms>          Uptime to reset crash counter (default: 10000)
      #|  --max-log-bytes <bytes>    Rotate log when >= bytes (default: 10485760)
      #|  --                         Stop parsing moond options
      #|
      #|Environment:
      #|  MOOND_HOME                 State & logs directory (default: ~/.moond)
      #|  MOOND_PORT                 Daemon HTTP port (default: 19876)
    ),
  )
}

///|
fn basename(path : String) -> String {
  let parts : Array[String] = []
  for part in path.split("/") {
    let s = part.to_owned()
    if s.length() > 0 {
      parts.push(s)
    }
  }
  if parts.length() == 0 {
    "app"
  } else {
    parts[parts.length() - 1]
  }
}

///|
fn parse_kv(pair : String) -> (String, String)? {
  match pair.find("=") {
    None => None
    Some(idx) => {
      if idx <= 0 {
        return None
      }
      let key = pair[:idx].to_owned()
      let val = pair[idx + 1:].to_owned()
      Some((key, val))
    }
  }
}

///|
fn pad_right(s : String, width : Int32) -> String {
  if s.length() >= width {
    s
  } else {
    let buf = StringBuilder()
    buf.write_string(s)
    for i = s.length(); i < width; i = i + 1 {
      buf.write_char(' ')
    }
    buf.to_string()
  }
}

///|
fn format_uptime(now_ms : Int64, started_at : Int64, status : String) -> String {
  if status != "online" || started_at <= 0L || now_ms < started_at {
    return "-"
  }
  let secs = (now_ms - started_at) / 1000L
  if secs < 60L {
    "\{secs}s"
  } else if secs < 3600L {
    let m = secs / 60L
    let s = secs % 60L
    "\{m}m\{s}s"
  } else {
    let h = secs / 3600L
    let m = secs % 3600L / 60L
    "\{h}h\{m}m"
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
async fn start_from_config(
  exe_path : String,
  config_path : String,
  default_cwd : String,
) -> Int32 {
  let text = @fs.read_text(config_path) catch {
    e => {
      println("[moond] error: failed to read '\{config_path}': \{e}")
      return 1
    }
  }
  let reqs = @protocol.parse_config_json(text, default_cwd) catch {
    e => {
      println("[moond] error: invalid config '\{config_path}': \{e}")
      return 1
    }
  }
  if reqs.length() == 0 {
    println("[moond] config '\{config_path}' contains no apps")
    return 0
  }
  let port = @protocol.moond_port()
  if !ensure_daemon_running(exe_path, port) {
    println("error: failed to start moond daemon on port \{port}")
    return 1
  }
  let mut failed = 0
  for req in reqs {
    let (ok, msg) = post_api(port, "/apps/start", @json.ToJson::to_json(req))
    if ok {
      println("[moond] \{msg}")
    } else {
      println("[moond] error (\{req.name}): \{msg}")
      failed = failed + 1
    }
  }
  if failed > 0 {
    1
  } else {
    0
  }
}

///|
async fn cmd_start(exe_path : String, args : ArrayView[String]) -> Int32 {
  let mut name = ""
  let mut instances : Int32 = 1
  let mut cwd = @env.current_dir().unwrap_or(".")
  let env_map : Map[String, String] = Map([])
  let mut max_restarts = @protocol.DEFAULT_MAX_RESTARTS
  let mut restart_delay_ms = @protocol.DEFAULT_RESTART_DELAY_MS
  let mut min_uptime_ms = @protocol.DEFAULT_MIN_UPTIME_MS
  let mut max_log_bytes = @protocol.DEFAULT_MAX_LOG_BYTES
  let cmd_parts : Array[String] = []
  let mut passthrough = false
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if passthrough {
      cmd_parts.push(arg)
      i = i + 1
      continue
    }
    if arg == "--" {
      passthrough = true
      i = i + 1
    } else if (arg == "--name" || arg == "-n") && i + 1 < args.length() {
      name = args[i + 1]
      i = i + 2
    } else if (arg == "-i" || arg == "--instances") && i + 1 < args.length() {
      instances = @string.parse_int(args[i + 1]) catch { _ => 1 }
      i = i + 2
    } else if (arg == "-e" || arg == "--env") && i + 1 < args.length() {
      match parse_kv(args[i + 1]) {
        Some((k, v)) => env_map[k] = v
        None =>
          println("[moond] warning: ignoring invalid env '\{args[i + 1]}'")
      }
      i = i + 2
    } else if arg == "--cwd" && i + 1 < args.length() {
      cwd = args[i + 1]
      i = i + 2
    } else if arg == "--max-restarts" && i + 1 < args.length() {
      max_restarts = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_MAX_RESTARTS
      }
      i = i + 2
    } else if arg == "--restart-delay" && i + 1 < args.length() {
      restart_delay_ms = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_RESTART_DELAY_MS
      }
      i = i + 2
    } else if arg == "--min-uptime" && i + 1 < args.length() {
      min_uptime_ms = @string.parse_int64(args[i + 1]) catch {
        _ => @protocol.DEFAULT_MIN_UPTIME_MS
      }
      i = i + 2
    } else if arg == "--max-log-bytes" && i + 1 < args.length() {
      max_log_bytes = @string.parse_int64(args[i + 1]) catch {
        _ => @protocol.DEFAULT_MAX_LOG_BYTES
      }
      i = i + 2
    } else {
      cmd_parts.push(arg)
      i = i + 1
    }
  }
  if cmd_parts.length() == 0 {
    println(
      "error: missing command. Usage: moond start [options] <cmd> [args...]",
    )
    return 1
  }
  if cmd_parts.length() == 1 && !passthrough && cmd_parts[0].has_suffix(".json") {
    return start_from_config(exe_path, cmd_parts[0], cwd)
  }
  let cmd = cmd_parts[0]
  let cmd_args : Array[String] = []
  for j = 1; j < cmd_parts.length(); j = j + 1 {
    cmd_args.push(cmd_parts[j])
  }
  if name.length() == 0 {
    name = basename(cmd)
  }
  let port = @protocol.moond_port()
  if !ensure_daemon_running(exe_path, port) {
    println("error: failed to start moond daemon on port \{port}")
    return 1
  }
  let req : @protocol.StartRequest = {
    name,
    cmd,
    args: cmd_args,
    cwd,
    env: env_map,
    instances,
    max_restarts,
    restart_delay_ms,
    min_uptime_ms,
    max_log_bytes,
  }
  let (ok, msg) = post_api(port, "/apps/start", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_ls() -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("moond daemon is not running.")
    return 0
  }
  let url = "\{@protocol.daemon_base_url(port)}/apps"
  let headers = read_auth_headers()
  let (hdr, body) = @http.get(url, headers~)
  if hdr.code == 401 {
    println("[moond] error: unauthorized (token mismatch)")
    return 1
  }
  let resp : @protocol.AppsResponse = @json.from_json(body.json())
  if resp.apps.length() == 0 {
    println("No apps running (daemon pid=\{resp.daemon_pid}).")
    return 0
  }
  println(
    "\{pad_right("NAME", 18)} \{pad_right("ID", 4)} \{pad_right("PID", 8)} \{pad_right("STATUS", 12)} \{pad_right("RESTARTS", 9)} \{pad_right("UPTIME", 10)} CMD",
  )
  for app in resp.apps {
    let full_cmd = if app.args.length() == 0 {
      app.cmd
    } else {
      let buf = StringBuilder()
      buf.write_string(app.cmd)
      for a in app.args {
        buf.write_char(' ')
        buf.write_string(a)
      }
      buf.to_string()
    }
    for inst in app.instances {
      let pid_str = if inst.pid > 0 { "\{inst.pid}" } else { "-" }
      let uptime = format_uptime(resp.now_ms, inst.started_at, inst.status)
      println(
        "\{pad_right(app.name, 18)} \{pad_right("\{inst.id}", 4)} \{pad_right(pid_str, 8)} \{pad_right(inst.status, 12)} \{pad_right("\{inst.restarts}", 9)} \{pad_right(uptime, 10)} \{full_cmd}",
      )
    }
  }
  0
}

///|
async fn cmd_simple_name_action(
  action : String,
  path : String,
  args : ArrayView[String],
) -> Int32 {
  if args.length() < 1 {
    println("error: missing app name. Usage: moond \{action} <name>")
    return 1
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  let req : @protocol.NameRequest = { name: args[0], }
  let (ok, msg) = post_api(port, path, @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_flush(args : ArrayView[String]) -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  let name = if args.length() > 0 { args[0] } else { "" }
  let req : @protocol.FlushRequest = { name, }
  let (ok, msg) = post_api(port, "/apps/flush", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_save() -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  let (ok, msg) = post_api(port, "/state/save", Json::null())
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_resurrect(exe_path : String) -> Int32 {
  let port = @protocol.moond_port()
  if !ensure_daemon_running(exe_path, port) {
    println("[moond] error: failed to start moond daemon on port \{port}")
    return 1
  }
  let (ok, msg) = post_api(port, "/state/resurrect", Json::null())
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_logs(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    println(
      "error: missing app name. Usage: moond logs <name> [-n <lines>] [--err] [-f]",
    )
    return 1
  }
  let name = args[0]
  let mut lines_limit : Int32 = 50
  let mut use_err = false
  let mut follow = false
  let mut i = 1
  while i < args.length() {
    let arg = args[i]
    if arg == "-n" && i + 1 < args.length() {
      lines_limit = @string.parse_int(args[i + 1]) catch { _ => 50 }
      i = i + 2
    } else if arg == "--err" {
      use_err = true
      i = i + 1
    } else if arg == "-f" || arg == "--follow" {
      follow = true
      i = i + 1
    } else {
      i = i + 1
    }
  }
  let home = @protocol.moond_home()
  let paths : Array[String] = []
  let line_counts : Array[Int32] = []
  let mut idx : Int32 = 0
  while idx < 64 {
    let path = if use_err {
      @protocol.err_log_path(home, name, idx)
    } else {
      @protocol.out_log_path(home, name, idx)
    }
    if @fs.exists(path) {
      paths.push(path)
      let lines = @fs.read_lines(path)
      line_counts.push(lines.length())
      let start = if lines.length() > lines_limit {
        lines.length() - lines_limit
      } else {
        0
      }
      println("==> \{path} <==")
      for j = start; j < lines.length(); j = j + 1 {
        println(lines[j])
      }
      idx = idx + 1
    } else {
      break
    }
  }
  if paths.length() == 0 {
    println("[moond] no log files found for '\{name}'")
    return 1
  }
  if !follow {
    return 0
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  ignore(
    @async.handle_cancellation(async fn() {
      while true {
        @async.sleep(200)
        for p_idx = 0; p_idx < paths.length(); p_idx = p_idx + 1 {
          let path = paths[p_idx]
          let lines = @fs.read_lines(path) catch { _ => [] }
          let prev = line_counts[p_idx]
          let start = if lines.length() < prev { 0 } else { prev }
          for j = start; j < lines.length(); j = j + 1 {
            if paths.length() > 1 {
              println("[\{name}-\{p_idx}] \{lines[j]}")
            } else {
              println(lines[j])
            }
          }
          line_counts[p_idx] = lines.length()
        }
      }
    }),
  )
  0
}

///|
async fn cmd_kill() -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] daemon is not running")
    return 0
  }
  let (ok, msg) = post_api(port, "/daemon/stop", Json::null())
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn main {
  let all_args = @env.args()
  let exe_path = if all_args.length() > 0 { all_args[0] } else { "moond" }
  if all_args.length() < 2 {
    print_help()
    return
  }
  let subcmd = all_args[1]
  let rest = all_args[2:]
  let code = match subcmd {
    "daemon" => {
      let detach = rest.length() > 0 && rest[0] == "--detach"
      @daemon.run_daemon(detach)
      0
    }
    "start" => cmd_start(exe_path, rest)
    "ls" | "list" | "status" => cmd_ls()
    "logs" => cmd_logs(rest)
    "flush" => cmd_flush(rest)
    "stop" => cmd_simple_name_action("stop", "/apps/stop", rest)
    "restart" => cmd_simple_name_action("restart", "/apps/restart", rest)
    "delete" | "rm" => cmd_simple_name_action("delete", "/apps/delete", rest)
    "save" => cmd_save()
    "resurrect" => cmd_resurrect(exe_path)
    "kill" => cmd_kill()
    "version" | "--version" | "-v" => {
      println("moond \{VERSION}")
      0
    }
    "help" | "--help" | "-h" => {
      print_help()
      0
    }
    _ => {
      println("unknown command: \{subcmd}")
      print_help()
      1
    }
  }
  if code != 0 {
    @env.exit(code)
  }
}
