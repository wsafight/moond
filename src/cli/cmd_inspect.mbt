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
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.get(url, headers~),
  ) catch {
    e => Err(e)
  }
  let (hdr, body) = match res {
    Ok(v) => v
    Err(e) => {
      eprintln("[moond] error: failed to reach moond daemon: \{e}")
      return 1
    }
  }
  if hdr.code == 401 {
    eprintln("[moond] error: unauthorized (token mismatch)")
    return 1
  }
  let raw_json = body.json() catch {
    e => {
      eprintln("[moond] error: invalid response from daemon: \{e}")
      return 1
    }
  }
  if as_json {
    println(raw_json.stringify())
    return 0
  }
  let resp : @protocol.AppsResponse = @json.from_json(raw_json) catch {
    e => {
      eprintln("[moond] error: failed to decode apps response: \{e}")
      return 1
    }
  }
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
    eprintln("moond daemon is not running.")
    return 1
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  let raw_tty = if !once { @sys.tty_enable_raw() } else { false }
  defer (if raw_tty { @sys.tty_restore() })
  let mut exit_code : Int32 = 0
  let mut selected : Int32 = 0
  let mut show_logs = false
  let mut status_msg = ""
  ignore(
    @async.handle_cancellation(async fn() {
      let mut running = true
      while running {
        let url = "\{@protocol.daemon_base_url(port)}/apps"
        let headers = read_auth_headers()
        let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
          @http.get(url, headers~),
        ) catch {
          e => Err(e)
        }
        let (hdr, body) = match res {
          Ok(v) => v
          Err(e) => {
            eprintln("[moond] error: failed to reach daemon: \{e}")
            exit_code = 1
            return
          }
        }
        if hdr.code != 200 {
          eprintln("[moond] error: daemon returned status \{hdr.code}")
          exit_code = 1
          return
        }
        let resp : @protocol.AppsResponse = @json.from_json(body.json()) catch {
          e => {
            eprintln("[moond] error: invalid response from daemon: \{e}")
            exit_code = 1
            return
          }
        }
        let flat : Array[(@protocol.AppInfo, @protocol.InstanceInfo)] = []
        let mut total_inst = 0
        let mut online_inst = 0
        let mut total_rss = 0L
        let mut total_cpu_tenths = 0
        for app in resp.apps {
          for inst in app.instances {
            flat.push((app, inst))
            total_inst = total_inst + 1
            if inst.status == "online" {
              online_inst = online_inst + 1
              total_rss = total_rss + inst.rss_bytes
              total_cpu_tenths = total_cpu_tenths + inst.cpu_tenths
            }
          }
        }
        if flat.length() == 0 {
          selected = 0
        } else if selected >= flat.length() {
          selected = flat.length() - 1
        } else if selected < 0 {
          selected = 0
        }
        if !once {
          println("\u{001b}[2J\u{001b}[H")
        }
        let controls = if raw_tty {
          "[j/k] select  [l] logs  [r] restart  [R] reload  [+/-] scale  [q] quit"
        } else {
          "Ctrl+C to exit"
        }
        println(
          "moond monit (v\{@protocol.VERSION}) | daemon pid=\{resp.daemon_pid} | \{@sys.local_timestamp()} | \{controls}",
        )
        println(
          "Summary: apps=\{resp.apps.length()}  instances=\{online_inst}/\{total_inst} online  total_cpu=\{format_cpu_pct(total_cpu_tenths, "online")}  total_mem=\{format_memory(total_rss)}",
        )
        if status_msg.length() > 0 {
          println("Action: \{status_msg}")
        }
        println(
          "--------------------------------------------------------------------------------------------",
        )
        println(
          "  \{pad_right("NAME", 16)} \{pad_right("ID", 3)} \{pad_right("PID", 7)} \{pad_right("STATUS", 11)} \{pad_right("HEALTH", 10)} \{pad_right("CPU", 7)} \{pad_right("MEM", 9)} \{pad_right("RESTARTS", 8)} UPTIME",
        )
        for idx = 0; idx < flat.length(); idx = idx + 1 {
          let (app, inst) = flat[idx]
          let marker = if raw_tty && idx == selected { "> " } else { "  " }
          let pid_str = if inst.pid > 0 { "\{inst.pid}" } else { "-" }
          let uptime = format_uptime(resp.now_ms, inst.started_at, inst.status)
          let cpu = format_cpu_pct(inst.cpu_tenths, inst.status)
          let mem = format_memory(inst.rss_bytes)
          println(
            "\{marker}\{pad_right(app.name, 16)} \{pad_right("\{inst.id}", 3)} \{pad_right(pid_str, 7)} \{pad_right(inst.status, 11)} \{pad_right(inst.health_status, 10)} \{pad_right(cpu, 7)} \{pad_right(mem, 9)} \{pad_right("\{inst.restarts}", 8)} \{uptime}",
          )
        }
        if show_logs && flat.length() > 0 {
          let (sel_app, sel_inst) = flat[selected]
          println(
            "--- Inline Logs: \{sel_app.name}:\{sel_inst.id} (\{sel_inst.out_log}) ---",
          )
          let sz = @fs.file_size(sel_inst.out_log) catch { _ => 0L }
          let tail = read_tail_lines(sel_inst.out_log, sz, 8)
          for line in tail {
            println("  \{line}")
          }
        }
        if once {
          return
        }
        // Poll keys frequently (every 100ms) for snappy interactive TUI response
        for _tick = 0; _tick < 10; _tick = _tick + 1 {
          if raw_tty {
            let key = @sys.tty_read_key()
            if key == 'q'.to_int() || key == 3 {
              running = false
              break
            } else if key == 'j'.to_int() && flat.length() > 0 {
              selected = (selected + 1) % flat.length()
              break
            } else if key == 'k'.to_int() && flat.length() > 0 {
              selected = (selected + flat.length() - 1) % flat.length()
              break
            } else if key == 'l'.to_int() {
              show_logs = !show_logs
              break
            } else if key == 'r'.to_int() && flat.length() > 0 {
              let (sel_app, sel_inst) = flat[selected]
              let req : @protocol.NameRequest = {
                name: "\{sel_app.name}:\{sel_inst.id}",
              }
              let (_, msg) = post_api(
                port,
                "/apps/restart",
                @json.ToJson::to_json(req),
              )
              status_msg = msg
              break
            } else if key == 'R'.to_int() && flat.length() > 0 {
              let (sel_app, _) = flat[selected]
              let req : @protocol.ReloadRequest = {
                name: sel_app.name,
                wait_ms: 300,
              }
              let (_, msg) = post_api(
                port,
                "/apps/reload",
                @json.ToJson::to_json(req),
              )
              status_msg = msg
              break
            } else if (key == '+'.to_int() || key == '='.to_int()) &&
              flat.length() > 0 {
              let (sel_app, _) = flat[selected]
              let req : @protocol.ScaleRequest = {
                name: sel_app.name,
                instances: sel_app.instances.length() + 1,
              }
              let (_, msg) = post_api(
                port,
                "/apps/scale",
                @json.ToJson::to_json(req),
              )
              status_msg = msg
              break
            } else if key == '-'.to_int() && flat.length() > 0 {
              let (sel_app, _) = flat[selected]
              if sel_app.instances.length() > 1 {
                let req : @protocol.ScaleRequest = {
                  name: sel_app.name,
                  instances: sel_app.instances.length() - 1,
                }
                let (_, msg) = post_api(
                  port,
                  "/apps/scale",
                  @json.ToJson::to_json(req),
                )
                status_msg = msg
                break
              }
            }
          }
          @async.sleep(100)
        }
      }
    }),
  )
  exit_code
}

///|
async fn cmd_describe(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    eprintln("error: missing app name. Usage: moond describe <name>")
    return 1
  }
  let name = args[0]
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("[moond] error: daemon is not running")
    return 1
  }
  let url = "\{@protocol.daemon_base_url(port)}/apps"
  let headers = read_auth_headers()
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.get(url, headers~),
  ) catch {
    e => Err(e)
  }
  let (hdr, body) = match res {
    Ok(v) => v
    Err(e) => {
      eprintln("[moond] error: failed to reach moond daemon: \{e}")
      return 1
    }
  }
  if hdr.code == 401 {
    eprintln("[moond] error: unauthorized (token mismatch)")
    return 1
  }
  let resp : @protocol.AppsResponse = @json.from_json(body.json()) catch {
    e => {
      eprintln("[moond] error: invalid response from daemon: \{e}")
      return 1
    }
  }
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
      if app.proxy_port > 0 {
        let base = if app.proxy_base_port > 0 {
          app.proxy_base_port
        } else {
          app.proxy_port + 1
        }
        println(
          "  tcp_proxy:      0.0.0.0:\{app.proxy_port} -> workers 127.0.0.1:\{base}..(\{base + app.instances.length() - 1}) (max_conns=\{app.proxy_max_conns}, idle=\{app.proxy_idle_ms}ms, drain=\{app.drain_timeout_ms}ms)",
        )
      }
      if app.wait_ready {
        println("  wait_ready:     true")
      }
      if app.webhook_url.length() > 0 {
        println("  webhook_url:    \{app.webhook_url}")
      }
      if app.alert_cmd.length() > 0 {
        println("  alert_cmd:      \{app.alert_cmd}")
      }
      println("  instances:      \{app.instances.length()}")
      for inst in app.instances {
        let uptime = format_uptime(resp.now_ms, inst.started_at, inst.status)
        println(
          "  - [\{inst.id}] status=\{inst.status} health=\{inst.health_status} ready=\{inst.ready} conns=\{inst.active_conns} pid=\{inst.pid} cpu=\{format_cpu_pct(inst.cpu_tenths, inst.status)} (\{format_cpu(inst.cpu_ms)}) mem=\{format_memory(inst.rss_bytes)} uptime=\{uptime} restarts=\{inst.restarts} exit_code=\{inst.exit_code}",
        )
        println("        out_log: \{inst.out_log}")
        println("        err_log: \{inst.err_log}")
      }
      return 0
    }
  }
  eprintln("[moond] error: app '\{name}' not found")
  1
}

///|
async fn cmd_metrics() -> Int32 {
  let port = @protocol.moond_port()
  if !is_daemon_online(port) {
    eprintln("moond daemon is not running.")
    return 1
  }
  let url = "\{@protocol.daemon_base_url(port)}/metrics"
  let headers = read_auth_headers()
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.get(url, headers~),
  ) catch {
    e => Err(e)
  }
  match res {
    Err(e) => {
      eprintln("[moond] error: failed to fetch metrics: \{e}")
      1
    }
    Ok((hdr, body)) => {
      if hdr.code != 200 {
        eprintln("[moond] error: daemon returned HTTP \{hdr.code}")
        return 1
      }
      let text = body.text() catch { _ => "" }
      @stdio.stdout.write(@utf8.encode(text)) catch {
        _ => println(text)
      }
      0
    }
  }
}

///|
fn xml_escape(s : String) -> String {
  let buf = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s[i].to_int().unsafe_to_char()
    match ch {
      '&' => buf.write_string("&amp;")
      '<' => buf.write_string("&lt;")
      '>' => buf.write_string("&gt;")
      '"' => buf.write_string("&quot;")
      '\'' => buf.write_string("&apos;")
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn exe_path_has_separator(path : String, windows : Bool) -> Bool {
  path.contains("/") || (windows && path.contains("\\"))
}

///|
fn is_absolute_exe_path(path : String, windows : Bool) -> Bool {
  if path.has_prefix("/") {
    return true
  }
  if !windows || path.length() < 3 {
    return false
  }
  if path[1] == ':' && (path[2] == '/' || path[2] == '\\') {
    return true
  }
  (path[0] == '\\' && path[1] == '\\') || (path[0] == '/' && path[1] == '/')
}

///|
fn join_exe_path(dir : String, name : String, windows : Bool) -> String {
  if dir.length() == 0 {
    return name
  }
  let last = dir[dir.length() - 1]
  let separator = if windows { "\\" } else { "/" }
  if last == '/' || (windows && last == '\\') {
    "\{dir}\{name}"
  } else {
    "\{dir}\{separator}\{name}"
  }
}

///|
fn split_exe_search_path(value : String, separator : Char) -> Array[String] {
  let parts : Array[String] = []
  let mut start = 0
  for i = 0; i < value.length(); i = i + 1 {
    if value[i].to_int() == separator.to_int() {
      parts.push(value[start:i].to_owned())
      start = i + 1
    }
  }
  parts.push(value[start:].to_owned())
  parts
}

///|
fn windows_executable_extensions(pathext : String) -> Array[String] {
  let source = if pathext.trim().length() == 0 {
    ".COM;.EXE;.BAT;.CMD"
  } else {
    pathext
  }
  let extensions : Array[String] = []
  for raw_ext in split_exe_search_path(source, ';') {
    let ext = raw_ext.trim().to_owned()
    if ext.length() > 0 {
      extensions.push(if ext.has_prefix(".") { ext } else { ".\{ext}" })
    }
  }
  if extensions.length() == 0 {
    extensions.push(".EXE")
  }
  extensions
}

///|
async fn find_executable_in_path(
  path_value : String,
  exe_name : String,
  windows : Bool,
  pathext : String,
) -> String? {
  if exe_name.length() == 0 {
    return None
  }
  let extensions : Array[String] = if windows {
    windows_executable_extensions(pathext)
  } else {
    []
  }
  for
    raw_dir in split_exe_search_path(
      path_value,
      if windows {
        ';'
      } else {
        ':'
      },
    ) {
    let mut dir = raw_dir
    if windows &&
      dir.length() >= 2 &&
      dir[0] == '"' &&
      dir[dir.length() - 1] == '"' {
      dir = dir[1:dir.length() - 1].to_owned()
    }
    if dir.length() == 0 {
      dir = @env.current_dir().unwrap_or(".")
    }
    let names : Array[String] = [exe_name]
    if windows {
      for ext in extensions {
        names.push("\{exe_name}\{ext}")
      }
    }
    for name in names {
      let candidate = join_exe_path(dir, name, windows)
      // A directory can pass access(X_OK) on Unix and a directory named
      // `moond` exists on Windows; neither is a usable executable file.
      let kind = @fs.kind(candidate) catch { _ => @fs.FileKind::Unknown }
      let regular = kind == @fs.FileKind::Regular
      let executable = if windows {
        true
      } else {
        @fs.can_execute(candidate) catch {
          _ => false
        }
      }
      let usable = regular && executable
      if usable {
        let real = @fs.realpath(candidate) catch { _ => candidate }
        return Some(real)
      }
    }
  }
  None
}

///|
fn absolute_exe_path_from_cwd(
  exe_path : String,
  cwd : String,
  windows : Bool,
) -> String {
  if is_absolute_exe_path(exe_path, windows) {
    return exe_path
  }
  if windows && exe_path.has_prefix("\\") && cwd.length() >= 2 && cwd[1] == ':' {
    // A rooted path such as \bin\moond.exe belongs to the current drive.
    return "\{cwd[:2]}\{exe_path}"
  }
  join_exe_path(cwd, exe_path, windows)
}

///|
async fn resolve_exe_path(exe_path : String) -> String {
  let windows = @sys.platform_name() == "windows"
  let cwd = @env.current_dir().unwrap_or(if windows { "C:\\" } else { "/" })
  if !exe_path_has_separator(exe_path, windows) {
    let mut path_value = @env.get_env_var("PATH").unwrap_or("")
    if windows && path_value.length() == 0 {
      path_value = @env.get_env_var("Path").unwrap_or("")
    }
    let pathext = @env.get_env_var("PATHEXT").unwrap_or("")
    match find_executable_in_path(path_value, exe_path, windows, pathext) {
      Some(real) => return real
      None => ()
    }
    // Keep the startup unit absolute even if PATH no longer contains the file.
    let fallback = join_exe_path(cwd, exe_path, windows)
    return @fs.realpath(fallback) catch { _ => fallback }
  }
  let real = @fs.realpath(exe_path) catch { _ => "" }
  if real.length() > 0 {
    return real
  }
  let absolute = absolute_exe_path_from_cwd(exe_path, cwd, windows)
  @fs.realpath(absolute) catch {
    _ => absolute
  }
}

///|
test "exe path helpers handle Unix slashes and Windows backslashes" {
  assert_true(exe_path_has_separator("bin/moond", false))
  assert_false(exe_path_has_separator("bin\\moond", false))
  assert_true(exe_path_has_separator("bin\\moond", true))
  assert_eq(join_exe_path("/opt/bin", "moond", false), "/opt/bin/moond")
  assert_eq(
    join_exe_path("C:\\Tools", "moond.exe", true),
    "C:\\Tools\\moond.exe",
  )
  assert_true(is_absolute_exe_path("C:\\Tools\\moond.exe", true))
  assert_true(is_absolute_exe_path("\\\\server\\share\\moond.exe", true))
  assert_false(is_absolute_exe_path("bin\\moond.exe", true))
}

///|
test "PATH and PATHEXT splitting preserves empty entries and extensions" {
  assert_eq(split_exe_search_path(":/bin:", ':'), ["", "/bin", ""])
  assert_eq(split_exe_search_path("C:\\A;D:\\B", ';'), ["C:\\A", "D:\\B"])
  assert_eq(windows_executable_extensions(".EXE;.CMD"), [".EXE", ".CMD"])
  assert_eq(windows_executable_extensions(""), [".COM", ".EXE", ".BAT", ".CMD"])
}

///|
async test "find_executable_in_path resolves a bare executable name" {
  let dir = "_build/cli-path-resolve-\{@sys.getpid()}"
  @fs.remove(dir, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let windows = @sys.platform_name() == "windows"
  let filename = if windows { "moond-path-test.exe" } else { "moond-path-test" }
  let path = join_exe_path(dir, filename, windows)
  @fs.write_text(path, "", create_mode=@fs.CreateOrTruncate, permission=0o755)
  let found = find_executable_in_path(
    dir, "moond-path-test", windows, ".EXE;.CMD",
  )
  match found {
    Some(real) => assert_eq(real, @fs.realpath(path))
    None => assert_true(false)
  }
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
async test "PATH search skips executable directories before regular files" {
  let root = "_build/cli-path-directory-\{@sys.getpid()}"
  let first = "\{root}/first"
  let second = "\{root}/second"
  @fs.remove(root, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  @fs.mkdir(first, recursive=true, allow_existing=true)
  @fs.mkdir(second, recursive=true, allow_existing=true)
  let windows = @sys.platform_name() == "windows"
  let filename = if windows {
    "moond-path-directory-test.exe"
  } else {
    "moond-path-directory-test"
  }
  let directory_candidate = join_exe_path(first, filename, windows)
  @fs.mkdir(directory_candidate, recursive=false, allow_existing=true)
  let file_candidate = join_exe_path(second, filename, windows)
  @fs.write_text(
    file_candidate,
    "",
    create_mode=@fs.CreateOrTruncate,
    permission=0o755,
  )
  let separator = if windows { ";" } else { ":" }
  let path_value = "\{first}\{separator}\{second}"
  let found = find_executable_in_path(
    path_value, "moond-path-directory-test", windows, ".EXE;.CMD",
  )
  match found {
    Some(real) => assert_eq(real, @fs.realpath(file_candidate))
    None => assert_true(false)
  }
  @fs.remove(root, recursive=true, allow_missing=true)
}

///|
async fn cmd_startup(exe_path : String, args : ArrayView[String]) -> Int32 {
  let target = if args.length() > 0 {
    args[0]
  } else {
    match @sys.platform_name() {
      "macos" => "launchd"
      _ => "systemd"
    }
  }
  let abs_exe = resolve_exe_path(exe_path)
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
    println("Environment=\"MOOND_HOME=\{home}\"")
    println("Environment=MOOND_PORT=\{port}")
    println("ExecStart=\"\{abs_exe}\" resurrect")
    println("ExecStop=\"\{abs_exe}\" kill")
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
    println("    <string>\{xml_escape(abs_exe)}</string>")
    println("    <string>resurrect</string>")
    println("  </array>")
    println("  <key>EnvironmentVariables</key>")
    println("  <dict>")
    println("    <key>MOOND_HOME</key>")
    println("    <string>\{xml_escape(home)}</string>")
    println("    <key>MOOND_PORT</key>")
    println("    <string>\{port}</string>")
    println("  </dict>")
    println("  <key>RunAtLoad</key>")
    println("  <true/>")
    println("</dict>")
    println("</plist>")
    0
  } else {
    eprintln(
      "error: unsupported startup target '\{target}'. Use 'systemd' or 'launchd'.",
    )
    1
  }
}
