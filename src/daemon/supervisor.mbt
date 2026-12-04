///|
priv struct ManagedInstance {
  id : Int32
  mut pid : Int32
  mut status : String
  mut restarts : Int32
  mut started_at : Int64
  mut exit_code : Int32
  mut desired_running : Bool
  out_log : String
  err_log : String
  mut task : @async.Task[Unit]?
}

///|
priv struct ManagedApp {
  name : String
  cmd : String
  args : Array[String]
  cwd : String
  env : Map[String, String]
  max_restarts : Int32
  restart_delay_ms : Int32
  min_uptime_ms : Int64
  max_log_bytes : Int64
  watch : Array[String]
  ignore_watch : Array[String]
  watch_delay_ms : Int32
  mut watch_fingerprint : String
  instances : Array[ManagedInstance]
}

///|
priv struct DaemonState {
  home : String
  token : String
  apps : Map[String, ManagedApp]
  mut shutting_down : Bool
  group : @async.TaskGroup
}

///|
fn ManagedInstance::to_info(self : ManagedInstance) -> @protocol.InstanceInfo {
  let (rss_bytes, cpu_ms) = if self.status == "online" && self.pid > 0 {
    (@sys.process_rss_bytes(self.pid), @sys.process_cpu_ms(self.pid))
  } else {
    (0L, 0L)
  }
  {
    id: self.id,
    pid: self.pid,
    status: self.status,
    restarts: self.restarts,
    started_at: self.started_at,
    exit_code: self.exit_code,
    rss_bytes,
    cpu_ms,
    out_log: self.out_log,
    err_log: self.err_log,
  }
}

///|
fn ManagedApp::to_info(self : ManagedApp) -> @protocol.AppInfo {
  {
    name: self.name,
    cmd: self.cmd,
    args: self.args,
    cwd: self.cwd,
    env: self.env,
    max_restarts: self.max_restarts,
    restart_delay_ms: self.restart_delay_ms,
    min_uptime_ms: self.min_uptime_ms,
    max_log_bytes: self.max_log_bytes,
    watch: self.watch,
    ignore_watch: self.ignore_watch,
    watch_delay_ms: self.watch_delay_ms,
    instances: self.instances.map(fn(inst) { inst.to_info() }),
  }
}

///|
fn ManagedApp::to_start_request(self : ManagedApp) -> @protocol.StartRequest {
  {
    name: self.name,
    cmd: self.cmd,
    args: self.args,
    cwd: self.cwd,
    env: self.env,
    instances: self.instances.length(),
    max_restarts: self.max_restarts,
    restart_delay_ms: self.restart_delay_ms,
    min_uptime_ms: self.min_uptime_ms,
    max_log_bytes: self.max_log_bytes,
    watch: self.watch,
    ignore_watch: self.ignore_watch,
    watch_delay_ms: self.watch_delay_ms,
  }
}

///|
fn build_instance_env(
  app : ManagedApp,
  inst : ManagedInstance,
) -> Map[String, String] {
  let merged : Map[String, String] = Map([])
  for k, v in app.env {
    merged[k] = v
  }
  merged["MOOND_APP_NAME"] = app.name
  merged["MOOND_INSTANCE_ID"] = "\{inst.id}"
  merged["MOOND_INSTANCES"] = "\{app.instances.length()}"
  merged
}

///|
async fn rotate_log_if_needed(path : String, max_bytes : Int64) -> Unit {
  if max_bytes <= 0L {
    return
  }
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let size = @fs.file_size(path) catch { _ => 0L }
  if size >= max_bytes {
    @fs.rename(path, "\{path}.1", replace=true) catch {
      _ => ()
    }
  }
}

///|
fn compute_backoff_ms(base_ms : Int32, consecutive_restarts : Int32) -> Int32 {
  let base = if base_ms > 0 { base_ms } else { 500 }
  if consecutive_restarts <= 1 {
    return base
  }
  let shift = if consecutive_restarts > 6 {
    5
  } else {
    consecutive_restarts - 1
  }
  let computed = base << shift
  if computed > 30_000 || computed < base {
    30_000
  } else {
    computed
  }
}

///|
fn DaemonState::spawn_instance_loop(
  self : DaemonState,
  app : ManagedApp,
  inst : ManagedInstance,
) -> Unit {
  inst.desired_running = true
  inst.restarts = 0
  inst.exit_code = 0
  inst.status = "starting"
  let task = self.group.spawn(allow_failure=true, async fn() {
    let mut consecutive_restarts : Int32 = 0
    while inst.desired_running && !self.shutting_down {
      rotate_log_if_needed(inst.out_log, app.max_log_bytes)
      rotate_log_if_needed(inst.err_log, app.max_log_bytes)
      let extra_env = build_instance_env(app, inst)
      let mut exit_code : Int32 = -1
      let mut run_started : Int64 = @async.now()
      let run_result = @async.handle_cancellation(async fn() {
        @async.with_task_group(async fn(sub_group) {
          let proc = @process.spawn(
            sub_group,
            app.cmd,
            app.args,
            extra_env~,
            inherit_env=true,
            cwd=app.cwd,
            stdin=@process.Empty,
            stdout=@process.AppendFile(inst.out_log),
            stderr=@process.AppendFile(inst.err_log),
            cancel_handler=@process.graceful_cancel(timeout=3000),
            accepted_exit_code=fn(_) { true },
          )
          inst.pid = proc.pid
          inst.status = "online"
          run_started = @async.now()
          inst.started_at = run_started
          exit_code = proc.wait()
        }) catch {
          _ => exit_code = -1
        }
      })
      inst.pid = 0
      match run_result {
        None => {
          inst.status = "stopped"
          break
        }
        Some(_) => ()
      }
      inst.exit_code = exit_code
      if !inst.desired_running || self.shutting_down {
        inst.status = "stopped"
        break
      }
      let ran_ms = @async.now() - run_started
      inst.restarts = inst.restarts + 1
      if app.min_uptime_ms > 0L && ran_ms >= app.min_uptime_ms {
        consecutive_restarts = 0
      } else {
        consecutive_restarts = consecutive_restarts + 1
      }
      if app.max_restarts >= 0 && consecutive_restarts > app.max_restarts {
        inst.status = "errored"
        inst.desired_running = false
        break
      }
      inst.status = "restarting"
      let delay = compute_backoff_ms(app.restart_delay_ms, consecutive_restarts)
      @async.sleep(delay)
    }
  })
  inst.task = Some(task)
}

///|
async fn copytruncate_log_if_needed(path : String, max_bytes : Int64) -> Unit {
  if max_bytes <= 0L {
    return
  }
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let size = @fs.file_size(path) catch { _ => 0L }
  if size >= max_bytes {
    let data = @fs.read_binary(path) catch { _ => return }
    @fs.write_binary("\{path}.1", data, create_mode=@fs.CreateOrTruncate) catch {
      _ => return
    }
    @fs.write_binary(path, b"", create_mode=@fs.CreateOrTruncate) catch {
      _ => ()
    }
  }
}

///|
fn DaemonState::start_log_rotation_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(1500)
      if self.shutting_down {
        break
      }
      for _, app in self.apps {
        if app.max_log_bytes <= 0L {
          continue
        }
        for inst in app.instances {
          if inst.status == "online" {
            copytruncate_log_if_needed(inst.out_log, app.max_log_bytes)
            copytruncate_log_if_needed(inst.err_log, app.max_log_bytes)
          }
        }
      }
    }
  })
}

///|
async fn DaemonState::stop_instance(inst : ManagedInstance) -> Unit nocancel {
  inst.desired_running = false
  if inst.pid > 0 {
    ignore(@sys.kill_group(inst.pid, @sys.SIGTERM))
  }
  match inst.task {
    Some(task) => {
      task.cancel()
      @async.protect_from_cancel(async fn() {
        ignore(task.wait() catch { _ => () })
      }) catch {
        _ => ()
      }
      inst.task = None
    }
    None => ()
  }
  inst.pid = 0
  inst.status = "stopped"
}

///|
async fn DaemonState::start_app(
  self : DaemonState,
  req : @protocol.StartRequest,
) -> (Bool, String) {
  if req.name.length() == 0 {
    return (false, "app name cannot be empty")
  }
  if req.cmd.length() == 0 {
    return (false, "command cannot be empty")
  }
  match self.apps.get(req.name) {
    Some(_) =>
      return (
        false,
        "app '\{req.name}' already exists; use restart or delete first",
      )
    None => ()
  }
  let count = if req.instances > 0 { req.instances } else { 1 }
  let instances : Array[ManagedInstance] = []
  for i = 0; i < count; i = i + 1 {
    let inst : ManagedInstance = {
      id: i,
      pid: 0,
      status: "stopped",
      restarts: 0,
      started_at: 0L,
      exit_code: 0,
      desired_running: false,
      out_log: @protocol.out_log_path(self.home, req.name, i),
      err_log: @protocol.err_log_path(self.home, req.name, i),
      task: None,
    }
    instances.push(inst)
  }
  let app : ManagedApp = {
    name: req.name,
    cmd: req.cmd,
    args: req.args,
    cwd: req.cwd,
    env: req.env,
    max_restarts: req.max_restarts,
    restart_delay_ms: req.restart_delay_ms,
    min_uptime_ms: req.min_uptime_ms,
    max_log_bytes: req.max_log_bytes,
    watch: req.watch,
    ignore_watch: req.ignore_watch,
    watch_delay_ms: if req.watch_delay_ms > 0 {
      req.watch_delay_ms
    } else {
      @protocol.DEFAULT_WATCH_DELAY_MS
    },
    watch_fingerprint: "",
    instances,
  }
  if app.watch.length() > 0 {
    app.watch_fingerprint = compute_watch_fingerprint(
      app.cwd,
      app.watch,
      app.ignore_watch,
    )
  }
  self.apps[req.name] = app
  for inst in app.instances {
    self.spawn_instance_loop(app, inst)
  }
  @async.sleep(80)
  (true, "started '\{req.name}' (\{count} instance(s))")
}

///|
async fn DaemonState::stop_app(
  self : DaemonState,
  name : String,
) -> (Bool, String) {
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      (true, "stopped '\{name}'")
    }
  }
}

///|
async fn DaemonState::restart_app(
  self : DaemonState,
  name : String,
) -> (Bool, String) {
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      for inst in app.instances {
        self.spawn_instance_loop(app, inst)
      }
      @async.sleep(80)
      (true, "restarted '\{name}'")
    }
  }
}

///|
async fn DaemonState::reload_app(
  self : DaemonState,
  name : String,
  wait_ms : Int32,
) -> (Bool, String) {
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      let step_wait = if wait_ms > 0 { wait_ms } else { 300 }
      for i = 0; i < app.instances.length(); i = i + 1 {
        let inst = app.instances[i]
        DaemonState::stop_instance(inst)
        self.spawn_instance_loop(app, inst)
        if i + 1 < app.instances.length() {
          @async.sleep(step_wait)
        } else {
          @async.sleep(80)
        }
      }
      (
        true,
        "reloaded '\{name}' (\{app.instances.length()} instance(s) rolling)",
      )
    }
  }
}

///|
async fn DaemonState::scale_app(
  self : DaemonState,
  name : String,
  target : Int32,
) -> (Bool, String) {
  if target <= 0 {
    return (false, "instances must be >= 1")
  }
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      let current = app.instances.length()
      if target == current {
        return (true, "app '\{name}' already has \{current} instance(s)")
      }
      if target > current {
        for i = current; i < target; i = i + 1 {
          let inst : ManagedInstance = {
            id: i,
            pid: 0,
            status: "stopped",
            restarts: 0,
            started_at: 0L,
            exit_code: 0,
            desired_running: false,
            out_log: @protocol.out_log_path(self.home, app.name, i),
            err_log: @protocol.err_log_path(self.home, app.name, i),
            task: None,
          }
          app.instances.push(inst)
          self.spawn_instance_loop(app, inst)
        }
        @async.sleep(80)
        (true, "scaled '\{name}' from \{current} to \{target} instance(s)")
      } else {
        while app.instances.length() > target {
          match app.instances.pop() {
            Some(inst) => DaemonState::stop_instance(inst)
            None => break
          }
        }
        (true, "scaled '\{name}' from \{current} to \{target} instance(s)")
      }
    }
  }
}

///|
async fn DaemonState::delete_app(
  self : DaemonState,
  name : String,
) -> (Bool, String) {
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      self.apps.remove(name)
      (true, "deleted '\{name}'")
    }
  }
}

///|
async fn DaemonState::flush_logs(
  self : DaemonState,
  name : String,
) -> (Bool, String) {
  if name.length() > 0 {
    match self.apps.get(name) {
      None => return (false, "app '\{name}' not found")
      Some(app) => {
        for inst in app.instances {
          @fs.write_text(inst.out_log, "", create_mode=@fs.CreateOrTruncate) catch {
            _ => ()
          }
          @fs.write_text(inst.err_log, "", create_mode=@fs.CreateOrTruncate) catch {
            _ => ()
          }
        }
        return (true, "flushed logs for '\{name}'")
      }
    }
  }
  let mut count = 0
  for _, app in self.apps {
    for inst in app.instances {
      @fs.write_text(inst.out_log, "", create_mode=@fs.CreateOrTruncate) catch {
        _ => ()
      }
      @fs.write_text(inst.err_log, "", create_mode=@fs.CreateOrTruncate) catch {
        _ => ()
      }
    }
    count = count + 1
  }
  (true, "flushed logs for \{count} app(s)")
}

///|
async fn DaemonState::save_state(self : DaemonState) -> (Bool, String) {
  let saved_apps : Array[@protocol.StartRequest] = []
  for _, app in self.apps {
    saved_apps.push(app.to_start_request())
  }
  let saved : @protocol.SavedState = { apps: saved_apps, }
  let path = @protocol.state_file(self.home)
  let text = @json.ToJson::to_json(saved).stringify()
  let res : Result[Unit, Error] = Ok(
    @fs.write_text(path, text, create_mode=@fs.CreateOrTruncate),
  ) catch {
    e => Err(e)
  }
  match res {
    Ok(_) => (true, "saved \{saved_apps.length()} app(s) to \{path}")
    Err(e) => (false, "failed to save state: \{e}")
  }
}

///|
async fn DaemonState::resurrect_state(self : DaemonState) -> (Bool, String) {
  let path = @protocol.state_file(self.home)
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return (false, "no saved state found at \{path}")
  }
  let parsed : Result[@protocol.SavedState, Error] = try {
    let text = @fs.read_text(path)
    let json = @json.parse(text)
    Ok(@json.from_json(json))
  } catch {
    e => Err(e)
  }
  match parsed {
    Err(e) => (false, "failed to parse saved state: \{e}")
    Ok(saved) => {
      let mut started = 0
      let mut skipped = 0
      for req in saved.apps {
        match self.apps.get(req.name) {
          Some(_) => skipped = skipped + 1
          None => {
            let (ok, _) = self.start_app(req)
            if ok {
              started = started + 1
            }
          }
        }
      }
      (true, "resurrected \{started} app(s) (\{skipped} already running)")
    }
  }
}

///|
async fn DaemonState::stop_all(self : DaemonState) -> Unit nocancel {
  self.shutting_down = true
  for _, app in self.apps {
    for inst in app.instances {
      DaemonState::stop_instance(inst)
    }
  }
}

///|
fn DaemonState::list_apps(self : DaemonState) -> Array[@protocol.AppInfo] {
  let result : Array[@protocol.AppInfo] = []
  for _, app in self.apps {
    result.push(app.to_info())
  }
  result
}

///|
fn resolve_watch_path(cwd : String, target : String) -> String {
  if target.has_prefix("/") {
    target
  } else if cwd.has_suffix("/") {
    "\{cwd}\{target}"
  } else {
    "\{cwd}/\{target}"
  }
}

///|
fn is_ignored_watch_entry(
  name : String,
  full_path : String,
  ignores : Array[String],
) -> Bool {
  if name == ".git" || name == "node_modules" || name == ".mooncakes" {
    return true
  }
  for pat in ignores {
    if pat.length() > 0 && (name == pat || full_path.contains(pat)) {
      return true
    }
  }
  false
}

///|
async fn scan_watch_path(
  path : String,
  ignores : Array[String],
  depth : Int32,
  buf : StringBuilder,
) -> Unit {
  if depth > 6 {
    return
  }
  let kind = @fs.kind(path) catch { _ => return }
  match kind {
    @fs.Regular => {
      let size = @fs.file_size(path) catch { _ => 0L }
      let ts = @fs.mtime(path) catch { _ => return }
      buf.write_string("\{path}:\{size}:\{ts.msec()}:\{ts.subsec_nanos()};")
    }
    @fs.Directory => {
      let entries = @fs.readdir(path, include_hidden=false, sort=true) catch {
        _ => return
      }
      for entry in entries {
        let child = if path.has_suffix("/") {
          "\{path}\{entry}"
        } else {
          "\{path}/\{entry}"
        }
        if !is_ignored_watch_entry(entry, child, ignores) {
          scan_watch_path(child, ignores, depth + 1, buf)
        }
      }
    }
    _ => ()
  }
}

///|
async fn compute_watch_fingerprint(
  cwd : String,
  targets : Array[String],
  ignores : Array[String],
) -> String {
  let buf = StringBuilder()
  for target in targets {
    let resolved = resolve_watch_path(cwd, target)
    scan_watch_path(resolved, ignores, 0, buf)
  }
  buf.to_string()
}

///|
fn DaemonState::start_watch_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(300)
      if self.shutting_down {
        break
      }
      let to_reload : Array[(String, Int32)] = []
      for _, app in self.apps {
        if app.watch.length() == 0 {
          continue
        }
        let mut has_running = false
        for inst in app.instances {
          if inst.desired_running && inst.status == "online" {
            has_running = true
            break
          }
        }
        if !has_running {
          continue
        }
        let fp = compute_watch_fingerprint(app.cwd, app.watch, app.ignore_watch)
        if app.watch_fingerprint.length() == 0 {
          app.watch_fingerprint = fp
        } else if fp != app.watch_fingerprint {
          app.watch_fingerprint = fp
          to_reload.push((app.name, app.watch_delay_ms))
        }
      }
      for pair in to_reload {
        let (name, delay_ms) = pair
        if delay_ms > 0 {
          @async.sleep(delay_ms)
        }
        if self.shutting_down {
          break
        }
        match self.apps.get(name) {
          Some(app) => {
            // Re-snapshot after debounce delay so writes finishing during delay don't double-trigger
            app.watch_fingerprint = compute_watch_fingerprint(
              app.cwd,
              app.watch,
              app.ignore_watch,
            )
            ignore(self.reload_app(name, 200))
          }
          None => ()
        }
      }
    }
  })
}
