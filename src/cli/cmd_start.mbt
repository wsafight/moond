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
  let mut options_done = false
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if !options_done && arg == "--" {
      options_done = true
      i = i + 1
    } else if !options_done && arg == "--only" {
      only_name = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '--only' requires an app name")
          return 1
        }
      }
      i = i + 2
    } else if !options_done && (arg == "--env" || arg == "-e") {
      env_profile = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '\{arg}' requires a profile name")
          return 1
        }
      }
      i = i + 2
    } else if !options_done && (arg == "--wait" || arg == "--wait-ms") {
      let raw = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '\{arg}' requires a value")
          return 1
        }
      }
      let parsed = @string.parse_int(raw) catch {
        _ => {
          eprintln("[moond] error: invalid --wait value '\{raw}'")
          return 1
        }
      }
      if parsed <= 0 {
        eprintln("[moond] error: --wait must be a positive integer")
        return 1
      }
      wait_ms = parsed
      i = i + 2
    } else if !options_done && arg.has_prefix("-") && arg != "-" {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else if config_path.length() == 0 {
      config_path = arg
      i = i + 1
    } else {
      eprintln("[moond] error: unexpected argument '\{arg}'")
      return 1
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
fn start_option_requires_value(arg : String) -> Bool {
  [
    "--name", "-n", "--instances", "-i", "--env", "-e", "--only", "--cwd", "--max-restarts",
    "--restart-delay", "--min-uptime", "--max-log-bytes", "--ignore-watch", "--watch-delay",
    "--kill-timeout", "--max-memory-restart", "--cron-restart", "--health-url", "--health-tcp",
    "--health-interval", "--health-retries", "--log-retain", "--drain-timeout", "--webhook-url",
    "--alert-cmd", "--proxy-max-conns", "--proxy-idle-ms", "--proxy-port", "--proxy-base-port",
  ].contains(arg)
}

///|
/// In config mode `-e/--env` selects an `env_<profile>` section. KEY=VALUE
/// overrides belong to direct-command mode and must not silently replace the
/// selected profile.
fn config_env_profile(env_values : Array[String]) -> (String, String?) {
  let mut profile = ""
  for raw in env_values {
    if raw.contains("=") {
      return (
        "",
        Some(
          "KEY=VALUE environment overrides are not supported in config file mode; use --env <profile>",
        ),
      )
    }
    profile = raw
  }
  (profile, None)
}

///|
/// A `.json` token is a config file only when the remaining tokens are solely
/// config-mode --only/--env options. Any command argument, unknown flag, or
/// explicit `--` makes it an executable whose arguments pass through unchanged.
fn json_candidate_has_command_args(
  args : ArrayView[String],
  candidate : Int32,
) -> Bool {
  let mut i = candidate + 1
  while i < args.length() {
    let arg = args[i]
    if arg == "--only" || arg == "--env" || arg == "-e" {
      i = if i + 1 < args.length() { i + 2 } else { i + 1 }
      continue
    }
    return true
  }
  false
}

///|
async fn cmd_start(exe_path : String, args : ArrayView[String]) -> Int32 {
  let mut name = ""
  let mut instances : Int32 = 1
  let caller_cwd = @env.current_dir().unwrap_or(".")
  let mut cwd = caller_cwd
  let env_map : Map[String, String] = Map([])
  let mut env_profile = ""
  let env_values : Array[String] = []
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
  let mut config_mode = false
  let mut config_path = ""
  let mut unsupported_config_option = ""
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if passthrough {
      cmd_parts.push(arg)
      i = i + 1
      continue
    }
    if config_mode {
      if arg == "--only" {
        only_name = match required_option_value(args, i) {
          Some(value) => value
          None => {
            eprintln("[moond] error: option '--only' requires an app name")
            return 1
          }
        }
        i = i + 2
      } else if arg == "--env" || arg == "-e" {
        match required_option_value(args, i) {
          Some(value) => env_values.push(value)
          None => {
            eprintln("[moond] error: option '\{arg}' requires a profile name")
            return 1
          }
        }
        i = i + 2
      } else if arg.has_prefix("-") && arg != "-" {
        eprintln("[moond] error: unknown option '\{arg}' for config file mode")
        return 1
      } else {
        eprintln("[moond] error: unexpected argument '\{arg}' in config mode")
        return 1
      }
      continue
    }
    if cmd_parts.length() > 0 {
      // Once the command starts, ordinary arguments belong to it. '--'
      // remains supported as an explicit passthrough marker.
      if arg == "--" {
        passthrough = true
      } else {
        cmd_parts.push(arg)
      }
      i = i + 1
      continue
    }
    if arg != "--" &&
      arg != "--only" &&
      arg != "--env" &&
      arg != "-e" &&
      arg.has_prefix("-") &&
      arg != "-" {
      unsupported_config_option = arg
    }
    if arg == "--" {
      passthrough = true
      i = i + 1
    } else if (arg == "--name" || arg == "-n") &&
      option_value_available(args, i) {
      name = args[i + 1]
      i = i + 2
    } else if (arg == "-i" || arg == "--instances") &&
      option_value_available(args, i) {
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
    } else if (arg == "-e" || arg == "--env") && option_value_available(args, i) {
      env_values.push(args[i + 1])
      i = i + 2
    } else if arg == "--only" && option_value_available(args, i) {
      only_name = args[i + 1]
      i = i + 2
    } else if arg == "--cwd" && option_value_available(args, i) {
      cwd = args[i + 1]
      i = i + 2
    } else if arg == "--max-restarts" && option_value_available(args, i) {
      max_restarts = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --max-restarts value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--restart-delay" && option_value_available(args, i) {
      restart_delay_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --restart-delay value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--min-uptime" && option_value_available(args, i) {
      min_uptime_ms = @string.parse_int64(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --min-uptime value '\{args[i + 1]}'")
          return 1
        }
      }
      i = i + 2
    } else if arg == "--max-log-bytes" && option_value_available(args, i) {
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
    } else if arg == "--ignore-watch" && option_value_available(args, i) {
      ignore_watch.push(args[i + 1])
      i = i + 2
    } else if arg == "--watch-delay" && option_value_available(args, i) {
      watch_delay_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --watch-delay value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--kill-timeout" && option_value_available(args, i) {
      kill_timeout_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --kill-timeout value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--max-memory-restart" && option_value_available(args, i) {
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
    } else if arg == "--cron-restart" && option_value_available(args, i) {
      cron_restart = args[i + 1]
      i = i + 2
    } else if arg == "--health-url" && option_value_available(args, i) {
      health_url = args[i + 1]
      i = i + 2
    } else if arg == "--health-tcp" && option_value_available(args, i) {
      health_tcp = args[i + 1]
      i = i + 2
    } else if arg == "--health-interval" && option_value_available(args, i) {
      health_interval_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --health-interval value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--health-retries" && option_value_available(args, i) {
      health_retries = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --health-retries value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--log-retain" && option_value_available(args, i) {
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
    } else if arg == "--drain-timeout" && option_value_available(args, i) {
      drain_timeout_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --drain-timeout value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--webhook-url" && option_value_available(args, i) {
      webhook_url = args[i + 1]
      i = i + 2
    } else if arg == "--alert-cmd" && option_value_available(args, i) {
      alert_cmd = args[i + 1]
      i = i + 2
    } else if arg == "--proxy-max-conns" && option_value_available(args, i) {
      proxy_max_conns = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-max-conns value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--proxy-idle-ms" && option_value_available(args, i) {
      proxy_idle_ms = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-idle-ms value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      i = i + 2
    } else if arg == "--proxy-port" && option_value_available(args, i) {
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid --proxy-port value '\{args[i + 1]}'")
          return 1
        }
      }
      if parsed < 0 || parsed > 65535 {
        eprintln("[moond] error: --proxy-port must be between 0 and 65535")
        return 1
      }
      proxy_port = parsed
      i = i + 2
    } else if arg == "--proxy-base-port" && option_value_available(args, i) {
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln(
            "[moond] error: invalid --proxy-base-port value '\{args[i + 1]}'",
          )
          return 1
        }
      }
      if parsed < 0 || parsed > 65535 {
        eprintln("[moond] error: --proxy-base-port must be between 0 and 65535")
        return 1
      }
      proxy_base_port = parsed
      i = i + 2
    } else if start_option_requires_value(arg) {
      eprintln("[moond] error: option '\{arg}' requires a value")
      return 1
    } else if arg.has_prefix("-") && arg != "-" {
      eprintln(
        "[moond] error: unknown option '\{arg}' (use '--' before command arguments)",
      )
      return 1
    } else if arg.has_suffix(".json") &&
      !json_candidate_has_command_args(args, i) {
      if unsupported_config_option.length() > 0 {
        eprintln(
          "[moond] error: option '\{unsupported_config_option}' cannot be used in config file mode",
        )
        return 1
      }
      config_mode = true
      config_path = arg
      i = i + 1
    } else {
      cmd_parts.push(arg)
      i = i + 1
    }
  }
  if config_mode {
    let (selected_profile, profile_error) = config_env_profile(env_values)
    match profile_error {
      Some(message) => {
        eprintln("[moond] error: \{message}")
        return 1
      }
      None => ()
    }
    env_profile = selected_profile
    return start_from_config(
      exe_path, config_path, caller_cwd, env_profile, only_name,
    )
  }
  for raw in env_values {
    match parse_kv(raw) {
      Some((k, v)) => env_map[k] = v
      None => env_profile = raw
    }
  }
  if cmd_parts.length() == 0 {
    eprintln(
      "error: missing command. Usage: moond start [options] <cmd> [args...]",
    )
    return 1
  }
  cwd = @protocol.resolve_cwd(caller_cwd, cwd)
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
  match @protocol.validate_start_request(req) {
    Some(error) => {
      eprintln("[moond] error: \{error}")
      return 1
    }
    None => ()
  }
  let port = @protocol.moond_port()
  if !ensure_daemon_running(exe_path, port) {
    eprintln("error: failed to start moond daemon on port \{port}")
    return 1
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
