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
      #|  moond start <config.json> [--only <name>] [--env <profile>]
      #|                                               Start apps from moond.json
      #|  moond apply <config.json> [--only <name>] [--env <profile>] [--wait <ms>]
      #|                                               Start missing apps, reload existing (alias: startOrReload)
      #|  moond ls [--json]                            List managed apps and instances
      #|  moond monit [--once]                         Live terminal monitor (CPU%, RSS, health)
      #|  moond describe <name>                        Show detailed config and metrics
      #|  moond logs <name> [-n <lines>] [--err] [-f]  Show or follow app logs
      #|  moond flush [name|all]                       Truncate logs for one or all apps
      #|  moond stop <name|name:id|all|config.json> [--only <name>]
      #|                                               Gracefully stop app(s) or instance
      #|  moond restart <name|name:id|all|config.json> [--only <name>]
      #|                                               Restart app(s) or instance
      #|  moond reload <name|name:id|all|config.json> [--only <name>] [--wait <ms>]
      #|                                               Zero-downtime rolling reload
      #|  moond scale <name> <instances>               Dynamically scale instance count
      #|  moond delete <name|all|config.json> [--only <name>]
      #|                                               Stop and remove app(s)
      #|  moond save                                   Save running app list to state.json
      #|  moond resurrect                              Restore apps from state.json
      #|  moond startup [systemd|launchd]              Generate boot startup config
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
      #|  --log-retain <count>       Rotated log backups to keep (default: 3)
      #|  --merge-logs               Merge stdout/stderr logs across instances
      #|  --time                     Prefix each log line with local timestamp
      #|  --kill-timeout <ms>        Graceful SIGTERM timeout in ms (default: 3000)
      #|  --max-memory-restart <sz>  Auto-restart when RSS exceeds size (e.g. 512M, 1G)
      #|  --cron-restart <expr>      5-field cron schedule for periodic rolling reload
      #|  --health-url <url>         HTTP GET health check probe URL
      #|  --health-tcp <host:port>   TCP connect health check probe address
      #|  --health-interval <ms>     Health check interval in ms (default: 5000)
      #|  --health-retries <count>   Consecutive failures before reload (default: 3)
      #|  --watch [path]             Watch file/dir changes and auto-reload (repeatable)
      #|  --ignore-watch <pattern>   Ignore matching watch paths (repeatable)
      #|  --watch-delay <ms>         Debounce delay before auto-reload (default: 500)
      #|  --only <name>              Filter a single app when operating on moond.json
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
async fn load_config_requests(
  config_path : String,
  default_cwd : String,
  env_profile : String,
  only_name : String,
) -> Array[@protocol.StartRequest]? {
  let text = @fs.read_text(config_path) catch {
    e => {
      println("[moond] error: failed to read '\{config_path}': \{e}")
      return None
    }
  }
  let reqs = @protocol.parse_config_json(text, default_cwd, env_profile~) catch {
    e => {
      println("[moond] error: invalid config '\{config_path}': \{e}")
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
    println("[moond] error: app '\{only_name}' not found in '\{config_path}'")
    return None
  }
  Some(filtered)
}

///|
async fn start_from_config(
  exe_path : String,
  config_path : String,
  default_cwd : String,
  env_profile : String,
  only_name : String,
) -> Int32 {
  let reqs = match
    load_config_requests(config_path, default_cwd, env_profile, only_name) {
    Some(r) => r
    None => return 1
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
async fn cmd_apply(exe_path : String, args : ArrayView[String]) -> Int32 {
  let mut config_path = ""
  let mut only_name = ""
  let mut env_profile = ""
  let mut wait_ms : Int32 = 300
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if arg == "--only" && i + 1 < args.length() {
      only_name = args[i + 1]
      i = i + 2
    } else if (arg == "--env" || arg == "-e") && i + 1 < args.length() {
      env_profile = args[i + 1]
      i = i + 2
    } else if (arg == "--wait" || arg == "--wait-ms") && i + 1 < args.length() {
      wait_ms = @string.parse_int(args[i + 1]) catch { _ => 300 }
      i = i + 2
    } else if config_path.length() == 0 {
      config_path = arg
      i = i + 1
    } else {
      i = i + 1
    }
  }
  if config_path.length() == 0 {
    println(
      "error: missing config file. Usage: moond apply <config.json> [--only <name>] [--env <profile>] [--wait <ms>]",
    )
    return 1
  }
  let default_cwd = @env.current_dir().unwrap_or(".")
  let reqs = match
    load_config_requests(config_path, default_cwd, env_profile, only_name) {
    Some(r) => r
    None => return 1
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
  ignore(wait_ms)
  let mut failed = 0
  for req in reqs {
    let (ok, msg) = post_api(port, "/apps/apply", @json.ToJson::to_json(req))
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
  let mut env_profile = ""
  let mut only_name = ""
  let mut max_restarts = @protocol.DEFAULT_MAX_RESTARTS
  let mut restart_delay_ms = @protocol.DEFAULT_RESTART_DELAY_MS
  let mut min_uptime_ms = @protocol.DEFAULT_MIN_UPTIME_MS
  let mut max_log_bytes = @protocol.DEFAULT_MAX_LOG_BYTES
  let watch : Array[String] = []
  let ignore_watch : Array[String] = []
  let mut watch_delay_ms = @protocol.DEFAULT_WATCH_DELAY_MS
  let mut watch_flag_without_path = false
  let mut kill_timeout_ms = @protocol.DEFAULT_KILL_TIMEOUT_MS
  let mut max_memory_bytes : Int64 = 0L
  let mut cron_restart = ""
  let mut health_url = ""
  let mut health_tcp = ""
  let mut health_interval_ms = @protocol.DEFAULT_HEALTH_INTERVAL_MS
  let mut health_retries = @protocol.DEFAULT_HEALTH_RETRIES
  let mut log_retain = @protocol.DEFAULT_LOG_RETAIN
  let mut merge_logs = false
  let mut log_time = false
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
        None => env_profile = args[i + 1]
      }
      i = i + 2
    } else if arg == "--only" && i + 1 < args.length() {
      only_name = args[i + 1]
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
    } else if arg == "--watch" || arg == "-w" {
      if i + 1 < args.length() &&
        !args[i + 1].has_prefix("-") &&
        args[i + 1] != "--" {
        watch.push(args[i + 1])
        i = i + 2
      } else {
        watch_flag_without_path = true
        i = i + 1
      }
    } else if arg == "--ignore-watch" && i + 1 < args.length() {
      ignore_watch.push(args[i + 1])
      i = i + 2
    } else if arg == "--watch-delay" && i + 1 < args.length() {
      watch_delay_ms = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_WATCH_DELAY_MS
      }
      i = i + 2
    } else if arg == "--kill-timeout" && i + 1 < args.length() {
      kill_timeout_ms = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_KILL_TIMEOUT_MS
      }
      i = i + 2
    } else if arg == "--max-memory-restart" && i + 1 < args.length() {
      match @protocol.parse_memory_bytes(args[i + 1]) {
        Some(bytes) => max_memory_bytes = bytes
        None => {
          println(
            "[moond] error: invalid --max-memory-restart value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--cron-restart" && i + 1 < args.length() {
      cron_restart = args[i + 1]
      i = i + 2
    } else if arg == "--health-url" && i + 1 < args.length() {
      health_url = args[i + 1]
      i = i + 2
    } else if arg == "--health-tcp" && i + 1 < args.length() {
      health_tcp = args[i + 1]
      i = i + 2
    } else if arg == "--health-interval" && i + 1 < args.length() {
      health_interval_ms = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_HEALTH_INTERVAL_MS
      }
      i = i + 2
    } else if arg == "--health-retries" && i + 1 < args.length() {
      health_retries = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_HEALTH_RETRIES
      }
      i = i + 2
    } else if arg == "--log-retain" && i + 1 < args.length() {
      log_retain = @string.parse_int(args[i + 1]) catch {
        _ => @protocol.DEFAULT_LOG_RETAIN
      }
      i = i + 2
    } else if arg == "--merge-logs" {
      merge_logs = true
      i = i + 1
    } else if arg == "--time" {
      log_time = true
      i = i + 1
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
    return start_from_config(
      exe_path,
      cmd_parts[0],
      cwd,
      env_profile,
      only_name,
    )
  }
  if watch_flag_without_path && watch.length() == 0 {
    watch.push(cwd)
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
    watch,
    ignore_watch,
    watch_delay_ms,
    kill_timeout_ms,
    max_memory_bytes,
    cron_restart,
    health_url,
    health_tcp,
    health_interval_ms,
    health_retries,
    log_retain,
    merge_logs,
    log_time,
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
fn format_memory(rss_bytes : Int64) -> String {
  if rss_bytes <= 0L {
    return "-"
  }
  if rss_bytes < 1024L * 1024L {
    let kb = rss_bytes / 1024L
    "\{kb}KB"
  } else if rss_bytes < 1024L * 1024L * 1024L {
    let mb10 = rss_bytes * 10L / (1024L * 1024L)
    let whole = mb10 / 10L
    let frac = mb10 % 10L
    "\{whole}.\{frac}MB"
  } else {
    let gb10 = rss_bytes * 10L / (1024L * 1024L * 1024L)
    let whole = gb10 / 10L
    let frac = gb10 % 10L
    "\{whole}.\{frac}GB"
  }
}

///|
fn format_cpu(cpu_ms : Int64) -> String {
  if cpu_ms <= 0L {
    return "-"
  }
  if cpu_ms < 1000L {
    "\{cpu_ms}ms"
  } else {
    let sec10 = cpu_ms / 100L
    let whole = sec10 / 10L
    let frac = sec10 % 10L
    "\{whole}.\{frac}s"
  }
}

///|
fn format_cpu_pct(tenths : Int32, status : String) -> String {
  if status != "online" {
    return "-"
  }
  let whole = tenths / 10
  let frac = tenths % 10
  "\{whole}.\{frac}%"
}

///|
async fn cmd_ls(args : ArrayView[String]) -> Int32 {
  let mut as_json = false
  for arg in args {
    if arg == "--json" || arg == "-j" {
      as_json = true
    }
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    if as_json {
      println("{\"ok\":false,\"daemon_running\":false,\"apps\":[]}")
    } else {
      println("moond daemon is not running.")
    }
    return 0
  }
  let url = "\{@protocol.daemon_base_url(port)}/apps"
  let headers = read_auth_headers()
  let (hdr, body) = @http.get(url, headers~)
  if hdr.code == 401 {
    println("[moond] error: unauthorized (token mismatch)")
    return 1
  }
  let raw_json = body.json()
  if as_json {
    println(raw_json.stringify())
    return 0
  }
  let resp : @protocol.AppsResponse = @json.from_json(raw_json)
  if resp.apps.length() == 0 {
    println("No apps running (daemon pid=\{resp.daemon_pid}).")
    return 0
  }
  println(
    "\{pad_right("NAME", 16)} \{pad_right("ID", 3)} \{pad_right("PID", 7)} \{pad_right("STATUS", 11)} \{pad_right("RESTARTS", 8)} \{pad_right("UPTIME", 8)} \{pad_right("CPU", 7)} \{pad_right("MEM", 9)} CMD",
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
      let cpu = format_cpu_pct(inst.cpu_tenths, inst.status)
      let mem = format_memory(inst.rss_bytes)
      println(
        "\{pad_right(app.name, 16)} \{pad_right("\{inst.id}", 3)} \{pad_right(pid_str, 7)} \{pad_right(inst.status, 11)} \{pad_right("\{inst.restarts}", 8)} \{pad_right(uptime, 8)} \{pad_right(cpu, 7)} \{pad_right(mem, 9)} \{full_cmd}",
      )
    }
  }
  0
}

///|
async fn cmd_monit(args : ArrayView[String]) -> Int32 {
  let mut once = false
  for arg in args {
    if arg == "--once" {
      once = true
    }
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("moond daemon is not running.")
    return 1
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  ignore(
    @async.handle_cancellation(async fn() {
      while true {
        let url = "\{@protocol.daemon_base_url(port)}/apps"
        let headers = read_auth_headers()
        let (hdr, body) = @http.get(url, headers~)
        if hdr.code != 200 {
          println("[moond] error: daemon returned status \{hdr.code}")
          return
        }
        let resp : @protocol.AppsResponse = @json.from_json(body.json())
        let mut total_inst = 0
        let mut online_inst = 0
        let mut total_rss = 0L
        let mut total_cpu_tenths = 0
        for app in resp.apps {
          for inst in app.instances {
            total_inst = total_inst + 1
            if inst.status == "online" {
              online_inst = online_inst + 1
              total_rss = total_rss + inst.rss_bytes
              total_cpu_tenths = total_cpu_tenths + inst.cpu_tenths
            }
          }
        }
        if !once {
          println("\u{001b}[2J\u{001b}[H")
        }
        println(
          "moond monit (v\{VERSION}) | daemon pid=\{resp.daemon_pid} | \{@sys.local_timestamp()} | Ctrl+C to exit",
        )
        println(
          "Summary: apps=\{resp.apps.length()}  instances=\{online_inst}/\{total_inst} online  total_cpu=\{format_cpu_pct(total_cpu_tenths, "online")}  total_mem=\{format_memory(total_rss)}",
        )
        println(
          "------------------------------------------------------------------------------------------",
        )
        println(
          "\{pad_right("NAME", 16)} \{pad_right("ID", 3)} \{pad_right("PID", 7)} \{pad_right("STATUS", 11)} \{pad_right("HEALTH", 10)} \{pad_right("CPU", 7)} \{pad_right("MEM", 9)} \{pad_right("RESTARTS", 8)} UPTIME",
        )
        for app in resp.apps {
          for inst in app.instances {
            let pid_str = if inst.pid > 0 { "\{inst.pid}" } else { "-" }
            let uptime = format_uptime(
              resp.now_ms,
              inst.started_at,
              inst.status,
            )
            let cpu = format_cpu_pct(inst.cpu_tenths, inst.status)
            let mem = format_memory(inst.rss_bytes)
            println(
              "\{pad_right(app.name, 16)} \{pad_right("\{inst.id}", 3)} \{pad_right(pid_str, 7)} \{pad_right(inst.status, 11)} \{pad_right(inst.health_status, 10)} \{pad_right(cpu, 7)} \{pad_right(mem, 9)} \{pad_right("\{inst.restarts}", 8)} \{uptime}",
            )
          }
        }
        if once {
          return
        }
        @async.sleep(1000)
      }
    }),
  )
  0
}

///|
async fn cmd_describe(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    println("error: missing app name. Usage: moond describe <name>")
    return 1
  }
  let name = args[0]
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  let url = "\{@protocol.daemon_base_url(port)}/apps"
  let headers = read_auth_headers()
  let (hdr, body) = @http.get(url, headers~)
  if hdr.code == 401 {
    println("[moond] error: unauthorized (token mismatch)")
    return 1
  }
  let resp : @protocol.AppsResponse = @json.from_json(body.json())
  for app in resp.apps {
    if app.name == name {
      println("App: \{app.name}")
      println("  cmd:            \{app.cmd}")
      println(
        "  args:           \{@json.ToJson::to_json(app.args).stringify()}",
      )
      println("  cwd:            \{app.cwd}")
      println("  env:            \{@json.ToJson::to_json(app.env).stringify()}")
      println("  max_restarts:   \{app.max_restarts}")
      println("  restart_delay:  \{app.restart_delay_ms}ms")
      println("  min_uptime:     \{app.min_uptime_ms}ms")
      println("  kill_timeout:   \{app.kill_timeout_ms}ms")
      println(
        "  max_log_bytes:  \{app.max_log_bytes} (retain=\{app.log_retain}, merge=\{app.merge_logs}, time=\{app.log_time})",
      )
      if app.max_memory_bytes > 0L {
        println("  max_memory:     \{format_memory(app.max_memory_bytes)}")
      }
      if app.cron_restart.length() > 0 {
        println("  cron_restart:   \{app.cron_restart}")
      }
      if app.health_url.length() > 0 || app.health_tcp.length() > 0 {
        let probe = if app.health_url.length() > 0 {
          app.health_url
        } else {
          "tcp://\{app.health_tcp}"
        }
        println(
          "  health_probe:   \{probe} (interval=\{app.health_interval_ms}ms, retries=\{app.health_retries})",
        )
      }
      if app.watch.length() > 0 {
        println(
          "  watch:          \{@json.ToJson::to_json(app.watch).stringify()} (delay=\{app.watch_delay_ms}ms)",
        )
        if app.ignore_watch.length() > 0 {
          println(
            "  ignore_watch:   \{@json.ToJson::to_json(app.ignore_watch).stringify()}",
          )
        }
      }
      println("  instances:      \{app.instances.length()}")
      for inst in app.instances {
        let uptime = format_uptime(resp.now_ms, inst.started_at, inst.status)
        println(
          "  - [\{inst.id}] status=\{inst.status} health=\{inst.health_status} pid=\{inst.pid} cpu=\{format_cpu_pct(inst.cpu_tenths, inst.status)} (\{format_cpu(inst.cpu_ms)}) mem=\{format_memory(inst.rss_bytes)} uptime=\{uptime} restarts=\{inst.restarts} exit_code=\{inst.exit_code}",
        )
        println("        out_log: \{inst.out_log}")
        println("        err_log: \{inst.err_log}")
      }
      return 0
    }
  }
  println("[moond] error: app '\{name}' not found")
  1
}

///|
async fn cmd_reload(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    println(
      "error: missing app name or config file. Usage: moond reload <name|config.json> [--only <name>] [--wait <ms>]",
    )
    return 1
  }
  let target = args[0]
  let mut wait_ms : Int32 = 300
  let mut only_name = ""
  let mut i = 1
  while i < args.length() {
    if (args[i] == "--wait" || args[i] == "--wait-ms") && i + 1 < args.length() {
      wait_ms = @string.parse_int(args[i + 1]) catch { _ => 300 }
      i = i + 2
    } else if args[i] == "--only" && i + 1 < args.length() {
      only_name = args[i + 1]
      i = i + 2
    } else {
      i = i + 1
    }
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  if target.has_suffix(".json") {
    let default_cwd = @env.current_dir().unwrap_or(".")
    let reqs = match load_config_requests(target, default_cwd, "", only_name) {
      Some(r) => r
      None => return 1
    }
    let mut failed = 0
    for item in reqs {
      let req : @protocol.ReloadRequest = { name: item.name, wait_ms, }
      let (ok, msg) = post_api(port, "/apps/reload", @json.ToJson::to_json(req))
      if ok {
        println("[moond] \{msg}")
      } else {
        println("[moond] error (\{item.name}): \{msg}")
        failed = failed + 1
      }
    }
    return if failed > 0 { 1 } else { 0 }
  }
  let req : @protocol.ReloadRequest = { name: target, wait_ms, }
  let (ok, msg) = post_api(port, "/apps/reload", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_scale(args : ArrayView[String]) -> Int32 {
  if args.length() < 2 {
    println("error: missing arguments. Usage: moond scale <name> <instances>")
    return 1
  }
  let name = args[0]
  let instances = @string.parse_int(args[1]) catch { _ => -1 }
  if instances <= 0 {
    println("error: instances must be a positive integer")
    return 1
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  let req : @protocol.ScaleRequest = { name, instances, }
  let (ok, msg) = post_api(port, "/apps/scale", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    println("[moond] error: \{msg}")
    1
  }
}

///|
fn cmd_startup(exe_path : String, args : ArrayView[String]) -> Int32 {
  let target = if args.length() > 0 {
    args[0]
  } else {
    match @sys.platform_name() {
      "macos" => "launchd"
      _ => "systemd"
    }
  }
  let home = @protocol.moond_home()
  let port = @protocol.moond_port()
  if target == "systemd" {
    println("# Save to ~/.config/systemd/user/moond.service")
    println(
      "# Then run: systemctl --user daemon-reload && systemctl --user enable --now moond",
    )
    println("")
    println("[Unit]")
    println("Description=moond MoonBit Process Manager")
    println("After=network.target")
    println("")
    println("[Service]")
    println("Type=forking")
    println("Environment=MOOND_HOME=\{home}")
    println("Environment=MOOND_PORT=\{port}")
    println("ExecStart=\{exe_path} resurrect")
    println("ExecStop=\{exe_path} kill")
    println("Restart=on-failure")
    println("")
    println("[Install]")
    println("WantedBy=default.target")
    0
  } else if target == "launchd" {
    println("<!-- Save to ~/Library/LaunchAgents/io.moond.daemon.plist -->")
    println(
      "<!-- Then run: launchctl load -w ~/Library/LaunchAgents/io.moond.daemon.plist -->",
    )
    println("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
    println(
      "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
    )
    println("<plist version=\"1.0\">")
    println("<dict>")
    println("  <key>Label</key>")
    println("  <string>io.moond.daemon</string>")
    println("  <key>ProgramArguments</key>")
    println("  <array>")
    println("    <string>\{exe_path}</string>")
    println("    <string>resurrect</string>")
    println("  </array>")
    println("  <key>EnvironmentVariables</key>")
    println("  <dict>")
    println("    <key>MOOND_HOME</key>")
    println("    <string>\{home}</string>")
    println("    <key>MOOND_PORT</key>")
    println("    <string>\{port}</string>")
    println("  </dict>")
    println("  <key>RunAtLoad</key>")
    println("  <true/>")
    println("</dict>")
    println("</plist>")
    0
  } else {
    println(
      "error: unsupported startup target '\{target}'. Use 'systemd' or 'launchd'.",
    )
    1
  }
}

///|
async fn cmd_simple_name_action(
  action : String,
  path : String,
  args : ArrayView[String],
) -> Int32 {
  if args.length() < 1 {
    println(
      "error: missing app name or config file. Usage: moond \{action} <name|config.json> [--only <name>]",
    )
    return 1
  }
  let target = args[0]
  let mut only_name = ""
  let mut i = 1
  while i < args.length() {
    if args[i] == "--only" && i + 1 < args.length() {
      only_name = args[i + 1]
      i = i + 2
    } else {
      i = i + 1
    }
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    println("[moond] error: daemon is not running")
    return 1
  }
  if target.has_suffix(".json") {
    let default_cwd = @env.current_dir().unwrap_or(".")
    let reqs = match load_config_requests(target, default_cwd, "", only_name) {
      Some(r) => r
      None => return 1
    }
    let mut failed = 0
    for item in reqs {
      let req : @protocol.NameRequest = { name: item.name, }
      let (ok, msg) = post_api(port, path, @json.ToJson::to_json(req))
      if ok {
        println("[moond] \{msg}")
      } else {
        println("[moond] error (\{item.name}): \{msg}")
        failed = failed + 1
      }
    }
    return if failed > 0 { 1 } else { 0 }
  }
  let req : @protocol.NameRequest = { name: target, }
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
  let offsets : Array[Int64] = []
  let merged_path = if use_err {
    @protocol.merged_err_log_path(home, name)
  } else {
    @protocol.merged_out_log_path(home, name)
  }
  if @fs.exists(merged_path) {
    paths.push(merged_path)
    let file_sz = @fs.file_size(merged_path) catch { _ => 0L }
    offsets.push(file_sz)
    let lines = @fs.read_lines(merged_path)
    let start = if lines.length() > lines_limit {
      lines.length() - lines_limit
    } else {
      0
    }
    println("==> \{merged_path} <==")
    for j = start; j < lines.length(); j = j + 1 {
      println(lines[j])
    }
  }
  let mut idx : Int32 = 0
  while idx < 64 {
    let path = if use_err {
      @protocol.err_log_path(home, name, idx)
    } else {
      @protocol.out_log_path(home, name, idx)
    }
    if @fs.exists(path) {
      paths.push(path)
      let file_sz = @fs.file_size(path) catch { _ => 0L }
      offsets.push(file_sz)
      let lines = @fs.read_lines(path)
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
          let size = @fs.file_size(path) catch { _ => continue }
          let prev_offset = offsets[p_idx]
          let read_from = if size < prev_offset { 0L } else { prev_offset }
          if size <= read_from {
            offsets[p_idx] = size
            continue
          }
          let chunk_opt : Bytes? = try {
            let file = @fs.open(path, mode=@fs.ReadOnly)
            defer file.close()
            file.at(read_from).read()
          } catch {
            _ => None
          }
          match chunk_opt {
            Some(bytes) if bytes.length() > 0 => {
              offsets[p_idx] = read_from + bytes.length().to_int64()
              let text = @utf8.decode_lossy(bytes)
              for line in text.split("\n") {
                let s = line.to_owned()
                if s.length() > 0 {
                  if paths.length() > 1 {
                    println("[\{name}-\{p_idx}] \{s}")
                  } else {
                    println(s)
                  }
                }
              }
            }
            _ => ()
          }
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
    "apply" | "startOrReload" => cmd_apply(exe_path, rest)
    "ls" | "list" | "status" => cmd_ls(rest)
    "monit" | "top" => cmd_monit(rest)
    "describe" | "desc" | "info" => cmd_describe(rest)
    "logs" => cmd_logs(rest)
    "flush" => cmd_flush(rest)
    "stop" => cmd_simple_name_action("stop", "/apps/stop", rest)
    "restart" => cmd_simple_name_action("restart", "/apps/restart", rest)
    "reload" => cmd_reload(rest)
    "scale" => cmd_scale(rest)
    "delete" | "rm" => cmd_simple_name_action("delete", "/apps/delete", rest)
    "save" => cmd_save()
    "resurrect" => cmd_resurrect(exe_path)
    "startup" => cmd_startup(exe_path, rest)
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
