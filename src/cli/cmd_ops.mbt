///|
async fn cmd_reload(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    eprintln(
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
    } else if args[i] == "--only" && i + 1 < args.length() {
      only_name = args[i + 1]
      i = i + 2
    } else {
      i = i + 1
    }
  }
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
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
  if args.length() < 1 {
    eprintln(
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
    eprintln("[moond] error: daemon is not running")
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
