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
    eprintln("error: failed to start moond daemon on port \{port}")
    return 1
  }
  let mut failed = 0
  for req in reqs {
    let (ok, msg) = post_api(port, "/apps/start", @json.ToJson::to_json(req))
    if ok {
      println("[moond] \{msg}")
    } else {
      eprintln("[moond] error (\{req.name}): \{msg}")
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
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --wait value '\{args[i + 1]}'")
          return 1
        }
      }
      if parsed <= 0 {
        eprintln("[moond] error: --wait must be a positive integer")
        return 1
      }
      wait_ms = parsed
      i = i + 2
    } else if config_path.length() == 0 {
      config_path = arg
      i = i + 1
    } else {
      i = i + 1
    }
  }
  if config_path.length() == 0 {
    eprintln(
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
    eprintln("error: failed to start moond daemon on port \{port}")
    return 1
  }
  let mut failed = 0
  for req in reqs {
    let apply_req : @protocol.ApplyRequest = { app: req, wait_ms, }
    let (ok, msg) = post_api(
      port,
      "/apps/apply",
      @json.ToJson::to_json(apply_req),
    )
    if ok {
      println("[moond] \{msg}")
    } else {
      eprintln("[moond] error (\{req.name}): \{msg}")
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
  let mut log_compress = false
  let mut proxy_port : Int32 = 0
  let mut proxy_base_port : Int32 = 0
  let mut proxy_max_conns : Int32 = 0
  let mut proxy_idle_ms = @protocol.DEFAULT_PROXY_IDLE_MS
  let mut drain_timeout_ms = @protocol.DEFAULT_DRAIN_TIMEOUT_MS
  let mut wait_ready = false
  let mut webhook_url = ""
  let mut alert_cmd = ""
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
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --instances value '\{args[i + 1]}'")
          return 1
        }
      }
      if parsed <= 0 {
        eprintln("[moond] error: --instances must be >= 1")
        return 1
      }
      instances = parsed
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
        _ => {
          eprintln(
            "[moond] error: invalid --max-restarts value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--restart-delay" && i + 1 < args.length() {
      restart_delay_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --restart-delay value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--min-uptime" && i + 1 < args.length() {
      min_uptime_ms = @string.parse_int64(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --min-uptime value '\{args[i + 1]}'")
          return 1
        }
      }
      i = i + 2
    } else if arg == "--max-log-bytes" && i + 1 < args.length() {
      max_log_bytes = @string.parse_int64(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --max-log-bytes value '\{args[i + 1]}'",
          )
          return 1
        }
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
        _ => {
          eprintln(
            "[moond] error: invalid --watch-delay value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--kill-timeout" && i + 1 < args.length() {
      kill_timeout_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --kill-timeout value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--max-memory-restart" && i + 1 < args.length() {
      match @protocol.parse_memory_bytes(args[i + 1]) {
        Some(bytes) => max_memory_bytes = bytes
        None => {
          eprintln(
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
        _ => {
          eprintln(
            "[moond] error: invalid --health-interval value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--health-retries" && i + 1 < args.length() {
      health_retries = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --health-retries value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--log-retain" && i + 1 < args.length() {
      log_retain = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --log-retain value '\{args[i + 1]}'")
          return 1
        }
      }
      i = i + 2
    } else if arg == "--merge-logs" {
      merge_logs = true
      i = i + 1
    } else if arg == "--time" {
      log_time = true
      i = i + 1
    } else if arg == "--log-compress" {
      log_compress = true
      i = i + 1
    } else if arg == "--wait-ready" {
      wait_ready = true
      i = i + 1
    } else if arg == "--drain-timeout" && i + 1 < args.length() {
      drain_timeout_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --drain-timeout value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--webhook-url" && i + 1 < args.length() {
      webhook_url = args[i + 1]
      i = i + 2
    } else if arg == "--alert-cmd" && i + 1 < args.length() {
      alert_cmd = args[i + 1]
      i = i + 2
    } else if arg == "--proxy-max-conns" && i + 1 < args.length() {
      proxy_max_conns = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-max-conns value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--proxy-idle-ms" && i + 1 < args.length() {
      proxy_idle_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-idle-ms value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--proxy-port" && i + 1 < args.length() {
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --proxy-port value '\{args[i + 1]}'")
          return 1
        }
      }
      if parsed <= 0 || parsed > 65535 {
        eprintln("[moond] error: --proxy-port must be between 1 and 65535")
        return 1
      }
      proxy_port = parsed
      i = i + 2
    } else if arg == "--proxy-base-port" && i + 1 < args.length() {
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-base-port value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      if parsed <= 0 || parsed > 65535 {
        eprintln("[moond] error: --proxy-base-port must be between 1 and 65535")
        return 1
      }
      proxy_base_port = parsed
      i = i + 2
    } else if cmd_parts.length() == 0 && arg.has_prefix("-") {
      eprintln(
        "[moond] error: unknown option '\{arg}' (use '--' before command arguments)",
      )
      return 1
    } else {
      cmd_parts.push(arg)
      i = i + 1
    }
  }
  if cmd_parts.length() == 0 {
    eprintln(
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
    eprintln("error: failed to start moond daemon on port \{port}")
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
    log_compress,
    proxy_port,
    proxy_base_port,
    proxy_max_conns,
    proxy_idle_ms,
    drain_timeout_ms,
    wait_ready,
    webhook_url,
    alert_cmd,
  }
  let (ok, msg) = post_api(port, "/apps/start", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    eprintln("[moond] error: \{msg}")
    1
  }
}
