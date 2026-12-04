///|
priv struct ManagedInstance {
  id : Int32
  mut pid : Int32
  mut status : String
  mut restarts : Int32
  mut started_at : Int64
  mut exit_code : Int32
  mut desired_running : Bool
  mut last_cpu_ms : Int64
  mut last_cpu_sample_ms : Int64
  mut cpu_tenths : Int32
  mut health_status : String
  mut out_log : String
  mut err_log : String
  mut task : @async.Task[Unit]?
}

///|
priv struct ManagedApp {
  name : String
  mut cmd : String
  mut args : Array[String]
  mut cwd : String
  mut env : Map[String, String]
  mut max_restarts : Int32
  mut restart_delay_ms : Int32
  mut min_uptime_ms : Int64
  mut max_log_bytes : Int64
  mut watch : Array[String]
  mut ignore_watch : Array[String]
  mut watch_delay_ms : Int32
  mut watch_fingerprint : String
  mut kill_timeout_ms : Int32
  mut max_memory_bytes : Int64
  mut cron_restart : String
  mut last_cron_key : Int64
  mut health_url : String
  mut health_tcp : String
  mut health_interval_ms : Int32
  mut health_retries : Int32
  mut health_failures : Int32
  mut last_health_check_ms : Int64
  mut log_retain : Int32
  mut merge_logs : Bool
  mut log_time : Bool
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
    cpu_tenths: if self.status == "online" {
      self.cpu_tenths
    } else {
      0
    },
    health_status: self.health_status,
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
    kill_timeout_ms: self.kill_timeout_ms,
    max_memory_bytes: self.max_memory_bytes,
    cron_restart: self.cron_restart,
    health_url: self.health_url,
    health_tcp: self.health_tcp,
    health_interval_ms: self.health_interval_ms,
    health_retries: self.health_retries,
    log_retain: self.log_retain,
    merge_logs: self.merge_logs,
    log_time: self.log_time,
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
    kill_timeout_ms: self.kill_timeout_ms,
    max_memory_bytes: self.max_memory_bytes,
    cron_restart: self.cron_restart,
    health_url: self.health_url,
    health_tcp: self.health_tcp,
    health_interval_ms: self.health_interval_ms,
    health_retries: self.health_retries,
    log_retain: self.log_retain,
    merge_logs: self.merge_logs,
    log_time: self.log_time,
  }
}

///|
fn resolve_instance_logs(
  home : String,
  name : String,
  idx : Int32,
  merge_logs : Bool,
) -> (String, String) {
  if merge_logs {
    (
      @protocol.merged_out_log_path(home, name),
      @protocol.merged_err_log_path(home, name),
    )
  } else {
    (
      @protocol.out_log_path(home, name, idx),
      @protocol.err_log_path(home, name, idx),
    )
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
async fn shift_rotated_archives(path : String, retain : Int32) -> Unit {
  let keep = if retain > 0 { retain } else { 1 }
  let mut idx = keep - 1
  while idx >= 1 {
    let src = "\{path}.\{idx}"
    let dst = "\{path}.\{idx + 1}"
    let exists = @fs.exists(src) catch { _ => false }
    if exists {
      @fs.rename(src, dst, replace=true) catch {
        _ => ()
      }
    }
    idx = idx - 1
  }
}

///|
async fn rotate_log_if_needed(
  path : String,
  max_bytes : Int64,
  retain : Int32,
) -> Unit {
  if max_bytes <= 0L {
    return
  }
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let size = @fs.file_size(path) catch { _ => 0L }
  if size >= max_bytes {
    shift_rotated_archives(path, retain)
    @fs.rename(path, "\{path}.1", replace=true) catch {
      _ => ()
    }
  }
}

///|
async fn copytruncate_log_if_needed(
  path : String,
  max_bytes : Int64,
  retain : Int32,
) -> Unit {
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
    shift_rotated_archives(path, retain)
    @fs.write_binary("\{path}.1", data, create_mode=@fs.CreateOrTruncate) catch {
      _ => return
    }
    @fs.write_binary(path, b"", create_mode=@fs.CreateOrTruncate) catch {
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
async fn pipe_with_timestamps(
  reader : @process.ReadFromProcess,
  log_path : String,
) -> Unit {
  defer reader.close()
  while true {
    let chunk_opt = reader.read_until(b"\n") catch { _ => None }
    match chunk_opt {
      None => {
        let rest = reader.read_all() catch { _ => b"" }
        if rest.length() > 0 {
          let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(rest)}\n"
          let f = @fs.open(
            log_path,
            mode=@fs.WriteOnly,
            append=true,
            create_mode=@fs.OpenOrCreate,
          ) catch {
            _ => return
          }
          defer f.close()
          f.write(@utf8.encode(line)) catch {
            _ => ()
          }
        }
        break
      }
      Some(bytes) => {
        let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(bytes)}\n"
        let f = @fs.open(
          log_path,
          mode=@fs.WriteOnly,
          append=true,
          create_mode=@fs.OpenOrCreate,
        ) catch {
          _ => continue
        }
        defer f.close()
        f.write(@utf8.encode(line)) catch {
          _ => ()
        }
      }
    }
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
  inst.last_cpu_ms = 0L
  inst.last_cpu_sample_ms = 0L
  inst.cpu_tenths = 0
  inst.health_status = if app.health_url.length() > 0 ||
    app.health_tcp.length() > 0 {
    "starting"
  } else {
    "none"
  }
  inst.status = "starting"
  let task = self.group.spawn(allow_failure=true, async fn() {
    let mut consecutive_restarts : Int32 = 0
    while inst.desired_running && !self.shutting_down {
      rotate_log_if_needed(inst.out_log, app.max_log_bytes, app.log_retain)
      rotate_log_if_needed(inst.err_log, app.max_log_bytes, app.log_retain)
      let extra_env = build_instance_env(app, inst)
      let mut exit_code : Int32 = -1
      let mut run_started : Int64 = @async.now()
      let kill_timeout = if app.kill_timeout_ms > 0 {
        app.kill_timeout_ms
      } else {
        @protocol.DEFAULT_KILL_TIMEOUT_MS
      }
      let run_result = @async.handle_cancellation(async fn() {
        @async.with_task_group(async fn(sub_group) {
          if app.log_time {
            let (out_reader, out_pipe) = @process.read_from_process()
            let (err_reader, err_pipe) = @process.read_from_process()
            sub_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
              pipe_with_timestamps(out_reader, inst.out_log)
            })
            sub_group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
              pipe_with_timestamps(err_reader, inst.err_log)
            })
            let proc = @process.spawn(
              sub_group,
              app.cmd,
              app.args,
              extra_env~,
              inherit_env=true,
              cwd=app.cwd,
              stdin=@process.Empty,
              stdout=@process.Shared(out_pipe),
              stderr=@process.Shared(err_pipe),
              cancel_handler=@process.graceful_cancel(timeout=kill_timeout),
              accepted_exit_code=fn(_) { true },
            )
            inst.pid = proc.pid
            inst.status = "online"
            run_started = @async.now()
            inst.started_at = run_started
            inst.last_cpu_ms = 0L
            inst.last_cpu_sample_ms = run_started
            exit_code = proc.wait()
          } else {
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
              cancel_handler=@process.graceful_cancel(timeout=kill_timeout),
              accepted_exit_code=fn(_) { true },
            )
            inst.pid = proc.pid
            inst.status = "online"
            run_started = @async.now()
            inst.started_at = run_started
            inst.last_cpu_ms = 0L
            inst.last_cpu_sample_ms = run_started
            exit_code = proc.wait()
          }
        }) catch {
          _ => exit_code = -1
        }
      })
      inst.pid = 0
      inst.cpu_tenths = 0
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
            copytruncate_log_if_needed(
              inst.out_log,
              app.max_log_bytes,
              app.log_retain,
            )
            copytruncate_log_if_needed(
              inst.err_log,
              app.max_log_bytes,
              app.log_retain,
            )
          }
        }
      }
    }
  })
}

///|
async fn check_health_once(health_url : String, health_tcp : String) -> Bool {
  if health_url.length() > 0 {
    let ok = try {
      let (hdr, _) = @http.get(health_url)
      hdr.code >= 200 && hdr.code < 400
    } catch {
      _ => false
    }
    return ok
  }
  if health_tcp.length() > 0 {
    let ok = try {
      let addr = @socket.Addr::parse(health_tcp)
      let conn = @socket.Tcp::connect(addr)
      conn.close()
      true
    } catch {
      _ => false
    }
    return ok
  }
  true
}

///|
fn DaemonState::start_metrics_and_guard_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(1500)
      if self.shutting_down {
        break
      }
      let now = @async.now()
      let to_restart : Array[(ManagedApp, ManagedInstance)] = []
      for _, app in self.apps {
        for inst in app.instances {
          if inst.status == "online" && inst.pid > 0 {
            let cur_cpu = @sys.process_cpu_ms(inst.pid)
            if inst.last_cpu_sample_ms > 0L && now > inst.last_cpu_sample_ms {
              let wall = now - inst.last_cpu_sample_ms
              let dcpu = cur_cpu - inst.last_cpu_ms
              if dcpu >= 0L && wall > 0L {
                inst.cpu_tenths = (dcpu * 1000L / wall).to_int()
              } else {
                inst.cpu_tenths = 0
              }
            }
            inst.last_cpu_ms = cur_cpu
            inst.last_cpu_sample_ms = now
            if app.max_memory_bytes > 0L {
              let rss = @sys.process_rss_bytes(inst.pid)
              if rss > app.max_memory_bytes {
                to_restart.push((app, inst))
              }
            }
          }
        }
      }
      for pair in to_restart {
        let (app, inst) = pair
        if inst.desired_running && !self.shutting_down {
          let prev_restarts = inst.restarts
          DaemonState::stop_instance(inst)
          self.spawn_instance_loop(app, inst)
          inst.restarts = prev_restarts + 1
        }
      }
    }
  })
}

///|
fn DaemonState::start_health_check_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(1000)
      if self.shutting_down {
        break
      }
      let now = @async.now()
      let to_reload : Array[String] = []
      for _, app in self.apps {
        if app.health_url.length() == 0 && app.health_tcp.length() == 0 {
          continue
        }
        let interval = if app.health_interval_ms > 0 {
          app.health_interval_ms.to_int64()
        } else {
          @protocol.DEFAULT_HEALTH_INTERVAL_MS.to_int64()
        }
        if app.last_health_check_ms > 0L &&
          now - app.last_health_check_ms < interval {
          continue
        }
        let mut has_online = false
        for inst in app.instances {
          if inst.status == "online" {
            has_online = true
            break
          }
        }
        if !has_online {
          continue
        }
        app.last_health_check_ms = now
        let ok = check_health_once(app.health_url, app.health_tcp)
        if ok {
          app.health_failures = 0
          for inst in app.instances {
            if inst.status == "online" {
              inst.health_status = "healthy"
            }
          }
        } else {
          app.health_failures = app.health_failures + 1
          for inst in app.instances {
            if inst.status == "online" {
              inst.health_status = "unhealthy"
            }
          }
          let retries = if app.health_retries > 0 {
            app.health_retries
          } else {
            @protocol.DEFAULT_HEALTH_RETRIES
          }
          if app.health_failures >= retries {
            app.health_failures = 0
            to_reload.push(app.name)
          }
        }
      }
      for name in to_reload {
        if !self.shutting_down {
          ignore(self.reload_app(name, 300))
        }
      }
    }
  })
}

///|
fn DaemonState::start_cron_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(15_000)
      if self.shutting_down {
        break
      }
      let year = @sys.local_time_part(0).to_int64()
      let month = @sys.local_time_part(1)
      let dom = @sys.local_time_part(2)
      let hour = @sys.local_time_part(3)
      let minute = @sys.local_time_part(4)
      let dow = @sys.local_time_part(6)
      let minute_key = (
          ((year * 100L + month.to_int64()) * 100L + dom.to_int64()) * 100L +
          hour.to_int64()
        ) *
        100L +
        minute.to_int64()
      let to_reload : Array[String] = []
      for _, app in self.apps {
        if app.cron_restart.length() == 0 || app.last_cron_key == minute_key {
          continue
        }
        let mut has_online = false
        for inst in app.instances {
          if inst.status == "online" {
            has_online = true
            break
          }
        }
        if !has_online {
          continue
        }
        if @protocol.cron_matches(
            app.cron_restart,
            minute,
            hour,
            dom,
            month,
            dow,
          ) {
          app.last_cron_key = minute_key
          to_reload.push(app.name)
        }
      }
      for name in to_reload {
        if !self.shutting_down {
          ignore(self.reload_app(name, 300))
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
  inst.cpu_tenths = 0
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
  if req.name == "all" {
    return (false, "app name 'all' is reserved")
  }
  if req.cmd.length() == 0 {
    return (false, "command cannot be empty")
  }
  match self.apps.get(req.name) {
    Some(_) =>
      return (
        false,
        "app '\{req.name}' already exists; use restart, apply, or delete first",
      )
    None => ()
  }
  let count = if req.instances > 0 { req.instances } else { 1 }
  let instances : Array[ManagedInstance] = []
  for i = 0; i < count; i = i + 1 {
    let (out_log, err_log) = resolve_instance_logs(
      self.home,
      req.name,
      i,
      req.merge_logs,
    )
    let inst : ManagedInstance = {
      id: i,
      pid: 0,
      status: "stopped",
      restarts: 0,
      started_at: 0L,
      exit_code: 0,
      desired_running: false,
      last_cpu_ms: 0L,
      last_cpu_sample_ms: 0L,
      cpu_tenths: 0,
      health_status: "none",
      out_log,
      err_log,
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
    kill_timeout_ms: if req.kill_timeout_ms > 0 {
      req.kill_timeout_ms
    } else {
      @protocol.DEFAULT_KILL_TIMEOUT_MS
    },
    max_memory_bytes: req.max_memory_bytes,
    cron_restart: req.cron_restart,
    last_cron_key: 0L,
    health_url: req.health_url,
    health_tcp: req.health_tcp,
    health_interval_ms: if req.health_interval_ms > 0 {
      req.health_interval_ms
    } else {
      @protocol.DEFAULT_HEALTH_INTERVAL_MS
    },
    health_retries: if req.health_retries > 0 {
      req.health_retries
    } else {
      @protocol.DEFAULT_HEALTH_RETRIES
    },
    health_failures: 0,
    last_health_check_ms: 0L,
    log_retain: if req.log_retain > 0 {
      req.log_retain
    } else {
      @protocol.DEFAULT_LOG_RETAIN
    },
    merge_logs: req.merge_logs,
    log_time: req.log_time,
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
async fn DaemonState::apply_app(
  self : DaemonState,
  req : @protocol.StartRequest,
  wait_ms : Int32,
) -> (Bool, String) {
  match self.apps.get(req.name) {
    None => self.start_app(req)
    Some(app) => {
      app.cmd = req.cmd
      app.args = req.args
      app.cwd = req.cwd
      app.env = req.env
      app.max_restarts = req.max_restarts
      app.restart_delay_ms = req.restart_delay_ms
      app.min_uptime_ms = req.min_uptime_ms
      app.max_log_bytes = req.max_log_bytes
      app.watch = req.watch
      app.ignore_watch = req.ignore_watch
      app.watch_delay_ms = if req.watch_delay_ms > 0 {
        req.watch_delay_ms
      } else {
        @protocol.DEFAULT_WATCH_DELAY_MS
      }
      app.kill_timeout_ms = if req.kill_timeout_ms > 0 {
        req.kill_timeout_ms
      } else {
        @protocol.DEFAULT_KILL_TIMEOUT_MS
      }
      app.max_memory_bytes = req.max_memory_bytes
      app.cron_restart = req.cron_restart
      app.health_url = req.health_url
      app.health_tcp = req.health_tcp
      app.health_interval_ms = if req.health_interval_ms > 0 {
        req.health_interval_ms
      } else {
        @protocol.DEFAULT_HEALTH_INTERVAL_MS
      }
      app.health_retries = if req.health_retries > 0 {
        req.health_retries
      } else {
        @protocol.DEFAULT_HEALTH_RETRIES
      }
      app.log_retain = if req.log_retain > 0 {
        req.log_retain
      } else {
        @protocol.DEFAULT_LOG_RETAIN
      }
      app.merge_logs = req.merge_logs
      app.log_time = req.log_time
      for inst in app.instances {
        let (out_log, err_log) = resolve_instance_logs(
          self.home,
          app.name,
          inst.id,
          app.merge_logs,
        )
        inst.out_log = out_log
        inst.err_log = err_log
      }
      if app.watch.length() > 0 {
        app.watch_fingerprint = compute_watch_fingerprint(
          app.cwd,
          app.watch,
          app.ignore_watch,
        )
      }
      let target = if req.instances > 0 { req.instances } else { 1 }
      // Adjust instance count before rolling reload
      if target < app.instances.length() {
        while app.instances.length() > target {
          match app.instances.pop() {
            Some(inst) => DaemonState::stop_instance(inst)
            None => break
          }
        }
      } else if target > app.instances.length() {
        let current = app.instances.length()
        for i = current; i < target; i = i + 1 {
          let (out_log, err_log) = resolve_instance_logs(
            self.home,
            app.name,
            i,
            app.merge_logs,
          )
          let inst : ManagedInstance = {
            id: i,
            pid: 0,
            status: "stopped",
            restarts: 0,
            started_at: 0L,
            exit_code: 0,
            desired_running: false,
            last_cpu_ms: 0L,
            last_cpu_sample_ms: 0L,
            cpu_tenths: 0,
            health_status: "none",
            out_log,
            err_log,
            task: None,
          }
          app.instances.push(inst)
        }
      }
      let (ok, _) = self.reload_app(req.name, wait_ms)
      if ok {
        (true, "updated & reloaded '\{req.name}' (\{target} instance(s))")
      } else {
        (false, "failed to reload '\{req.name}'")
      }
    }
  }
}

///|
async fn DaemonState::stop_app(
  self : DaemonState,
  target : String,
) -> (Bool, String) {
  if target == "all" {
    let mut count = 0
    for _, app in self.apps {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      count = count + 1
    }
    return (true, "stopped all (\{count} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) =>
      match inst_id {
        Some(id) =>
          if id >= 0 && id < app.instances.length() {
            DaemonState::stop_instance(app.instances[id])
            (true, "stopped '\{name}:\{id}'")
          } else {
            (false, "instance id \{id} out of range for '\{name}'")
          }
        None => {
          for inst in app.instances {
            DaemonState::stop_instance(inst)
          }
          (true, "stopped '\{name}'")
        }
      }
  }
}

///|
async fn DaemonState::restart_app(
  self : DaemonState,
  target : String,
) -> (Bool, String) {
  if target == "all" {
    let mut count = 0
    for _, app in self.apps {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      for inst in app.instances {
        self.spawn_instance_loop(app, inst)
      }
      count = count + 1
    }
    @async.sleep(80)
    return (true, "restarted all (\{count} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) =>
      match inst_id {
        Some(id) =>
          if id >= 0 && id < app.instances.length() {
            let inst = app.instances[id]
            DaemonState::stop_instance(inst)
            self.spawn_instance_loop(app, inst)
            @async.sleep(80)
            (true, "restarted '\{name}:\{id}'")
          } else {
            (false, "instance id \{id} out of range for '\{name}'")
          }
        None => {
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
}

///|
async fn wait_for_readiness(app : ManagedApp, step_wait : Int32) -> Unit {
  if app.health_url.length() == 0 && app.health_tcp.length() == 0 {
    @async.sleep(step_wait)
    return
  }
  let deadline = @async.now() +
    (if step_wait > 5000 { step_wait } else { 5000 }).to_int64()
  while @async.now() < deadline {
    if check_health_once(app.health_url, app.health_tcp) {
      return
    }
    @async.sleep(150)
  }
}

///|
async fn DaemonState::reload_app(
  self : DaemonState,
  target : String,
  wait_ms : Int32,
) -> (Bool, String) {
  let step_wait = if wait_ms > 0 { wait_ms } else { 300 }
  if target == "all" {
    let names : Array[String] = []
    for name, _ in self.apps {
      names.push(name)
    }
    for name in names {
      ignore(self.reload_app(name, step_wait))
    }
    return (true, "reloaded all (\{names.length()} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) =>
      match inst_id {
        Some(id) =>
          if id >= 0 && id < app.instances.length() {
            let inst = app.instances[id]
            DaemonState::stop_instance(inst)
            self.spawn_instance_loop(app, inst)
            wait_for_readiness(app, step_wait)
            (true, "reloaded '\{name}:\{id}'")
          } else {
            (false, "instance id \{id} out of range for '\{name}'")
          }
        None => {
          for i = 0; i < app.instances.length(); i = i + 1 {
            let inst = app.instances[i]
            DaemonState::stop_instance(inst)
            self.spawn_instance_loop(app, inst)
            if i + 1 < app.instances.length() {
              wait_for_readiness(app, step_wait)
            } else if app.health_url.length() > 0 || app.health_tcp.length() > 0 {
              wait_for_readiness(app, step_wait)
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
          let (out_log, err_log) = resolve_instance_logs(
            self.home,
            app.name,
            i,
            app.merge_logs,
          )
          let inst : ManagedInstance = {
            id: i,
            pid: 0,
            status: "stopped",
            restarts: 0,
            started_at: 0L,
            exit_code: 0,
            desired_running: false,
            last_cpu_ms: 0L,
            last_cpu_sample_ms: 0L,
            cpu_tenths: 0,
            health_status: "none",
            out_log,
            err_log,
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
  target : String,
) -> (Bool, String) {
  if target == "all" {
    let names : Array[String] = []
    for name, _ in self.apps {
      names.push(name)
    }
    for name in names {
      match self.apps.get(name) {
        Some(app) => {
          for inst in app.instances {
            DaemonState::stop_instance(inst)
          }
          self.apps.remove(name)
        }
        None => ()
      }
    }
    return (true, "deleted all (\{names.length()} app(s))")
  }
  match self.apps.get(target) {
    None => (false, "app '\{target}' not found")
    Some(app) => {
      for inst in app.instances {
        DaemonState::stop_instance(inst)
      }
      self.apps.remove(target)
      (true, "deleted '\{target}'")
    }
  }
}

///|
async fn DaemonState::flush_logs(
  self : DaemonState,
  name : String,
) -> (Bool, String) {
  if name.length() > 0 && name != "all" {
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
