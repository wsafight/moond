///|
async fn DaemonState::start_app(
  self : DaemonState,
  req : @protocol.StartRequest,
) -> (Bool, String) {
  self.start_app_with_saved_instances(req, None)
}

///|
async fn DaemonState::start_app_with_saved_instances(
  self : DaemonState,
  req : @protocol.StartRequest,
  saved_instances : Array[@protocol.SavedInstance]?,
) -> (Bool, String) {
  match @protocol.validate_app_name(req.name) {
    Some(err) => return (false, err)
    None => ()
  }
  if req.cmd.length() == 0 {
    return (false, "command cannot be empty")
  }
  match @protocol.validate_start_request(req) {
    Some(err) => return (false, err)
    None => ()
  }
  match self.apps.get(req.name) {
    Some(_) =>
      return (
        false,
        "app '\{req.name}' already exists; use restart, apply, or delete first",
      )
    None => ()
  }
  let count = req.instances
  let instances : Array[ManagedInstance] = []
  let mut any_desired = false
  for i = 0; i < count; i = i + 1 {
    let saved = match saved_instances {
      Some(states) => if i < states.length() { Some(states[i]) } else { None }
      None => None
    }
    let should_start = match saved {
      Some(state) => state.desired_running
      None => true
    }
    if should_start {
      any_desired = true
    }
    let (out_log, err_log) = resolve_instance_logs(
      self.home,
      req.name,
      i,
      req.merge_logs,
    )
    let inst : ManagedInstance = {
      id: i,
      pid: 0,
      process_group_id: 0,
      status: "stopped",
      restarts: 0,
      started_at: 0L,
      exit_code: 0,
      desired_running: should_start,
      kill_timeout_ms: if req.kill_timeout_ms > 0 {
        req.kill_timeout_ms
      } else {
        @protocol.DEFAULT_KILL_TIMEOUT_MS
      },
      last_cpu_ms: 0L,
      last_cpu_sample_ms: 0L,
      cpu_tenths: 0,
      health_status: "none",
      draining: false,
      active_conns: 0,
      ready: false,
      out_log,
      err_log,
      task: None,
    }
    instances.push(inst)
  }
  let app : ManagedApp = {
    name: req.name,
    removed: false,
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
    log_compress: req.log_compress,
    proxy_port: req.proxy_port,
    proxy_base_port: req.proxy_base_port,
    proxy_max_conns: req.proxy_max_conns,
    proxy_idle_ms: if req.proxy_idle_ms > 0 {
      req.proxy_idle_ms
    } else {
      @protocol.DEFAULT_PROXY_IDLE_MS
    },
    drain_timeout_ms: if req.drain_timeout_ms > 0 {
      req.drain_timeout_ms
    } else {
      @protocol.DEFAULT_DRAIN_TIMEOUT_MS
    },
    wait_ready: req.wait_ready,
    webhook_url: req.webhook_url,
    alert_cmd: req.alert_cmd,
    proxy_rr: 0,
    proxy_active_conns: 0,
    proxy_server: None,
    proxy_task: None,
    op_lock: @async.Semaphore(1),
    instances,
  }
  // Register before the first possible suspension point (proxy bind). The
  // operation lock makes concurrent start/delete/apply calls wait instead of
  // constructing a second app under the same name.
  app.op_lock.acquire()
  defer app.op_lock.release()
  match self.apps.get(req.name) {
    Some(_) => return (false, "app '\{req.name}' already exists")
    None => ()
  }
  self.apps[req.name] = app
  if app.proxy_port > 0 && any_desired {
    let (proxy_ok, proxy_err) = self.start_app_proxy(app)
    if !proxy_ok {
      app.removed = true
      self.apps.remove(req.name)
      app.stop_proxy()
      return (false, proxy_err)
    }
  }
  if app.watch.length() > 0 {
    app.watch_fingerprint = compute_watch_fingerprint(
      app.cwd,
      app.watch,
      app.ignore_watch,
    )
  }
  for i = 0; i < app.instances.length(); i = i + 1 {
    let inst = app.instances[i]
    if inst.desired_running {
      self.spawn_instance_loop(app, inst)
    } else {
      let saved_status = match saved_instances {
        Some(states) =>
          if i < states.length() {
            states[i].status
          } else {
            "stopped"
          }
        None => "stopped"
      }
      inst.status = if saved_status == "errored" {
        "errored"
      } else {
        "stopped"
      }
    }
  }
  @async.sleep(80)
  (true, "started '\{req.name}' (\{count} instance(s))")
}

///|
fn apply_request_fields(app : ManagedApp, req : @protocol.StartRequest) -> Unit {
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
  app.last_cron_key = 0L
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
  app.health_failures = 0
  app.last_health_check_ms = 0L
  app.log_retain = if req.log_retain > 0 {
    req.log_retain
  } else {
    @protocol.DEFAULT_LOG_RETAIN
  }
  app.merge_logs = req.merge_logs
  app.log_time = req.log_time
  app.log_compress = req.log_compress
  app.proxy_port = req.proxy_port
  app.proxy_base_port = req.proxy_base_port
  app.proxy_max_conns = req.proxy_max_conns
  app.proxy_idle_ms = if req.proxy_idle_ms > 0 {
    req.proxy_idle_ms
  } else {
    @protocol.DEFAULT_PROXY_IDLE_MS
  }
  app.drain_timeout_ms = if req.drain_timeout_ms > 0 {
    req.drain_timeout_ms
  } else {
    @protocol.DEFAULT_DRAIN_TIMEOUT_MS
  }
  app.wait_ready = req.wait_ready
  app.webhook_url = req.webhook_url
  app.alert_cmd = req.alert_cmd
}

///|
async fn DaemonState::apply_app(
  self : DaemonState,
  req : @protocol.StartRequest,
  wait_ms : Int32,
) -> (Bool, String) {
  if req.cmd.length() == 0 {
    return (false, "command cannot be empty")
  }
  match @protocol.validate_start_request(req) {
    Some(err) => return (false, err)
    None => ()
  }
  match self.apps.get(req.name) {
    None => self.start_app(req)
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        return (false, "app '\{req.name}' not found")
      }
      let previous = app.to_start_request()
      let old_proxy_port = app.proxy_port
      apply_request_fields(app, req)
      if old_proxy_port != app.proxy_port {
        app.stop_proxy()
      }
      let proxy_missing = match app.proxy_server {
        Some(_) => false
        None => true
      }
      if app.proxy_port > 0 && proxy_missing {
        let (proxy_ok, proxy_err) = self.start_app_proxy(app)
        if !proxy_ok {
          app.stop_proxy()
          apply_request_fields(app, previous)
          let (rollback_ok, rollback_err) = if previous.proxy_port > 0 {
            self.start_app_proxy(app)
          } else {
            (true, "")
          }
          if rollback_ok {
            return (false, "\{proxy_err}; previous app configuration restored")
          }
          return (
            false,
            "\{proxy_err}; configuration rollback failed to restore proxy: \{rollback_err}",
          )
        }
      }
      for inst in app.instances {
        inst.kill_timeout_ms = app.kill_timeout_ms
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
      } else {
        app.watch_fingerprint = 0UL
      }
      let target = req.instances
      // Adjust instance count before rolling reload
      if target < app.instances.length() {
        let removed : Array[ManagedInstance] = []
        while app.instances.length() > target {
          let inst = app.instances[app.instances.length() - 1]
          drain_instance_if_needed(app, inst)
          ignore(app.instances.pop())
          removed.push(inst)
        }
        DaemonState::stop_instances_concurrent(removed)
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
            process_group_id: 0,
            status: "stopped",
            restarts: 0,
            started_at: 0L,
            exit_code: 0,
            desired_running: false,
            kill_timeout_ms: app.kill_timeout_ms,
            last_cpu_ms: 0L,
            last_cpu_sample_ms: 0L,
            cpu_tenths: 0,
            health_status: "none",
            draining: false,
            active_conns: 0,
            ready: false,
            out_log,
            err_log,
            task: None,
          }
          inst.kill_timeout_ms = app.kill_timeout_ms
          app.instances.push(inst)
        }
      }
      let step_wait = if wait_ms > 0 { wait_ms } else { 300 }
      let (ok, reload_msg) = self.reload_app_unlocked(app, None, step_wait)
      if ok {
        (true, "updated & reloaded '\{req.name}' (\{target} instance(s))")
      } else {
        (
          false,
          "applied configuration to '\{req.name}', but reload failed: \{reload_msg}",
        )
      }
    }
  }
}
