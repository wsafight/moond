///|
fn option_value_available(args : ArrayView[String], index : Int32) -> Bool {
  if index + 1 >= args.length() {
    return false
  }
  let value = args[index + 1]
  // A single-dash value such as `-project` is a legitimate directory, profile
  // name, or app name. Double-dash tokens are treated as options rather than
  // silently consumed as missing values.
  if value.length() == 0 || value == "--" || value.has_prefix("--") {
    return false
  }
  true
}

///|
fn required_option_value(args : ArrayView[String], index : Int32) -> String? {
  if !option_value_available(args, index) {
    return None
  }
  Some(args[index + 1])
}

///|
async fn cmd_reload(args : ArrayView[String]) -> Int32 {
  let mut target = ""
  let mut wait_ms : Int32 = 300
  let mut only_name = ""
  let mut env_profile = ""
  let mut options_done = false
  let mut i = 0
  while i < args.length() {
    let arg = args[i]
    if !options_done && arg == "--" {
      options_done = true
      i = i + 1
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
    } else if !options_done && arg.has_prefix("--") {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else if !options_done &&
      target.length() > 0 &&
      arg.has_prefix("-") &&
      arg != "-" {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else if target.length() > 0 {
      eprintln("[moond] error: unexpected argument '\{arg}'")
      return 1
    } else {
      target = arg
      i = i + 1
    }
  }
  if target.length() == 0 {
    eprintln(
      "error: missing app name or config file. Usage: moond reload <name|config.json> [--only <name>] [--wait <ms>]",
    )
    return 1
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  if target.has_suffix(".json") {
    let default_cwd = @env.current_dir().unwrap_or(".")
    let reqs = match
      load_config_requests(target, default_cwd, env_profile, only_name) {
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
        eprintln("[moond] error (\{item.name}): \{msg}")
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
    eprintln("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_scale(args : ArrayView[String]) -> Int32 {
  if args.length() < 2 {
    eprintln("error: missing arguments. Usage: moond scale <name> <instances>")
    return 1
  }
  let name = args[0]
  let instances = @string.parse_int(args[1]) catch { _ => -1 }
  if instances <= 0 {
    eprintln("error: instances must be a positive integer")
    return 1
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  let req : @protocol.ScaleRequest = { name, instances, }
  let (ok, msg) = post_api(port, "/apps/scale", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    eprintln("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_simple_name_action(
  action : String,
  path : String,
  args : ArrayView[String],
) -> Int32 {
  let mut target = ""
  let mut only_name = ""
  let mut env_profile = ""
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
    } else if !options_done && arg.has_prefix("--") {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else if !options_done &&
      target.length() > 0 &&
      arg.has_prefix("-") &&
      arg != "-" {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else if target.length() > 0 {
      eprintln("[moond] error: unexpected argument '\{arg}'")
      return 1
    } else {
      // Unknown dash tokens are accepted as the target when none was supplied,
      // because validated app names may begin with a single `-`. `--` remains
      // available for targets that look like known options.
      target = arg
      i = i + 1
    }
  }
  if target.length() == 0 {
    eprintln(
      "error: missing app name or config file. Usage: moond \{action} <name|config.json> [--only <name>]",
    )
    return 1
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  if target.has_suffix(".json") {
    let default_cwd = @env.current_dir().unwrap_or(".")
    let reqs = match
      load_config_requests(target, default_cwd, env_profile, only_name) {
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
        eprintln("[moond] error (\{item.name}): \{msg}")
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
    eprintln("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_flush(args : ArrayView[String]) -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  let name = if args.length() > 0 { args[0] } else { "" }
  let req : @protocol.FlushRequest = { name, }
  let (ok, msg) = post_api(port, "/apps/flush", @json.ToJson::to_json(req))
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    eprintln("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_save() -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  let (ok, msg) = post_api(port, "/state/save", Json::null())
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    eprintln("[moond] error: \{msg}")
    1
  }
}

///|
async fn cmd_resurrect(exe_path : String) -> Int32 {
  let port = @protocol.moond_port()
  if !ensure_daemon_running(exe_path, port) {
    eprintln("[moond] error: failed to start moond daemon on port \{port}")
    return 1
  }
  let (ok, msg) = post_api(port, "/state/resurrect", Json::null())
  if ok {
    println("[moond] \{msg}")
    0
  } else {
    eprintln("[moond] error: \{msg}")
    1
  }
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
    eprintln("[moond] error: \{msg}")
    1
  }
}
