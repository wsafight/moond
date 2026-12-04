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
    watch_fingerprint: 0UL,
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
