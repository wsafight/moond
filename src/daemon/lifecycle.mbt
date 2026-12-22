///|
async fn DaemonState::stop_app(
  self : DaemonState,
  target : String,
) -> (Bool, String) {
  if target == "all" {
    let names : Array[String] = []
    for name, _ in self.apps {
      names.push(name)
    }
    let mut stopped = 0
    let failures : Array[String] = []
    for name in names {
      let (ok, msg) = self.stop_app(name)
      if ok {
        stopped = stopped + 1
      } else {
        failures.push(msg)
      }
    }
    if failures.length() > 0 {
      return (
        false,
        "stopped \{stopped} of \{names.length()} app(s); \{failures.join("; ")}",
      )
    } else {
      return (true, "stopped all (\{stopped} app(s))")
    }
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        return (false, "app '\{name}' not found")
      }
      match inst_id {
        Some(id) =>
          if id >= 0 && id < app.instances.length() {
            DaemonState::stop_instance(app.instances[id])
            (true, "stopped '\{name}:\{id}'")
          } else {
            (false, "instance id \{id} out of range for '\{name}'")
          }
        None => {
          app.stop_proxy()
          DaemonState::stop_instances_concurrent(app.instances)
          (true, "stopped '\{name}'")
        }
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
    let names : Array[String] = []
    for name, _ in self.apps {
      names.push(name)
    }
    let mut restarted = 0
    let failures : Array[String] = []
    for name in names {
      let (ok, msg) = self.restart_app(name)
      if ok {
        restarted = restarted + 1
      } else {
        failures.push(msg)
      }
    }
    if failures.length() > 0 {
      return (
        false,
        "restarted \{restarted} of \{names.length()} app(s); \{failures.join("; ")}",
      )
    } else {
      return (true, "restarted all (\{restarted} app(s))")
    }
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        return (false, "app '\{name}' not found")
      }
      match inst_id {
        Some(id) =>
          if id >= 0 && id < app.instances.length() {
            // A whole-app stop intentionally closes the listener. Restarting
            // one instance brings it back before that instance is interrupted.
            if app.proxy_port > 0 {
              let (proxy_ok, proxy_err) = self.start_app_proxy(app)
              if !proxy_ok {
                return (
                  false,
                  "restart aborted before stopping worker; proxy is unavailable: \{proxy_err}",
                )
              }
            }
            let inst = app.instances[id]
            DaemonState::stop_instance(inst)
            self.spawn_instance_loop(app, inst)
            @async.sleep(80)
            (true, "restarted '\{name}:\{id}'")
          } else {
            (false, "instance id \{id} out of range for '\{name}'")
          }
        None => {
          // Rebuild the listener before stopping workers. If the bind fails,
          // the existing processes are left untouched and the error states
          // explicitly that only the proxy listener is unavailable.
          app.stop_proxy()
          if app.proxy_port > 0 {
            let (proxy_ok, proxy_err) = self.start_app_proxy(app)
            if !proxy_ok {
              return (
                false,
                "restart aborted before stopping workers; proxy is unavailable: \{proxy_err}",
              )
            }
          }
          DaemonState::stop_instances_concurrent(app.instances)
          for inst in app.instances {
            self.spawn_instance_loop(app, inst)
          }
          @async.sleep(80)
          (true, "restarted '\{name}'")
        }
      }
    }
  }
}

///|
async fn drain_instance_if_needed(
  app : ManagedApp,
  inst : ManagedInstance,
) -> Unit {
  if app.proxy_port <= 0 {
    return
  }
  // Remove the instance from new proxy rotation before waiting for existing
  // connections, even when its current connection count appears to be zero.
  inst.draining = true
  if inst.active_conns <= 0 {
    return
  }
  let timeout_ms = if app.drain_timeout_ms > 0 {
    app.drain_timeout_ms
  } else {
    @protocol.DEFAULT_DRAIN_TIMEOUT_MS
  }
  let mut waited : Int32 = 0
  while inst.active_conns > 0 && waited < timeout_ms {
    @async.sleep(50)
    waited = waited + 50
  }
}

///|
async fn wait_for_instance_ready(
  app : ManagedApp,
  inst : ManagedInstance,
  step_wait : Int32,
) -> (Bool, String) {
  if app.wait_ready {
    let deadline = @async.now() +
      (if step_wait > 1000 { step_wait } else { 5000 }).to_int64()
    while @async.now() < deadline {
      if inst.ready {
        return (true, "")
      }
      if inst.status == "errored" {
        return (false, "instance \{inst.id} entered errored state")
      }
      @async.sleep(50)
    }
    return (
      false,
      "instance \{inst.id} did not report ready within the timeout (status=\{inst.status})",
    )
  }
  wait_for_readiness(app, inst, step_wait)
}

///|
fn DaemonState::mark_instance_ready(
  self : DaemonState,
  name : String,
  id : Int32,
) -> (Bool, String) {
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) =>
      if id >= 0 && id < app.instances.length() {
        let inst = app.instances[id]
        inst.ready = true
        if inst.health_status == "starting" || inst.health_status == "none" {
          inst.health_status = "healthy"
        }
        (true, "marked '\{name}:\{id}' ready")
      } else {
        (false, "instance id \{id} out of range for '\{name}'")
      }
  }
}

///|
async fn DaemonState::reload_app_unlocked(
  self : DaemonState,
  app : ManagedApp,
  inst_id : Int32?,
  step_wait : Int32,
) -> (Bool, String) {
  match inst_id {
    Some(id) =>
      if id >= 0 && id < app.instances.length() {
        if app.proxy_port > 0 {
          let (proxy_ok, proxy_err) = self.start_app_proxy(app)
          if !proxy_ok {
            return (
              false,
              "reload aborted before stopping workers; proxy is unavailable: \{proxy_err}",
            )
          }
        }
        let inst = app.instances[id]
        drain_instance_if_needed(app, inst)
        DaemonState::stop_instance(inst)
        self.spawn_instance_loop(app, inst)
        let (ready, readiness_err) = wait_for_instance_ready(
          app, inst, step_wait,
        )
        if ready {
          (true, "reloaded '\{app.name}:\{id}'")
        } else {
          (false, "reload of '\{app.name}:\{id}' failed: \{readiness_err}")
        }
      } else {
        (false, "instance id \{id} out of range for '\{app.name}'")
      }
    None => {
      if app.proxy_port > 0 {
        let (proxy_ok, proxy_err) = self.start_app_proxy(app)
        if !proxy_ok {
          return (
            false,
            "reload aborted before stopping workers; proxy is unavailable: \{proxy_err}",
          )
        }
      }
      let total = app.instances.length()
      for i = 0; i < total; i = i + 1 {
        let inst = app.instances[i]
        drain_instance_if_needed(app, inst)
        DaemonState::stop_instance(inst)
        self.spawn_instance_loop(app, inst)
        let wait = if i + 1 < total ||
          app.wait_ready ||
          app.health_url.length() > 0 ||
          app.health_tcp.length() > 0 {
          step_wait
        } else {
          80
        }
        let (ready, readiness_err) = wait_for_instance_ready(app, inst, wait)
        if !ready {
          return (
            false,
            "rolling reload '\{app.name}' stopped at \{i + 1}/\{total}: \{readiness_err}",
          )
        }
      }
      (true, "reloaded '\{app.name}' (\{total} instance(s) rolling)")
    }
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
    let mut reloaded = 0
    let failures : Array[String] = []
    for name in names {
      let (ok, msg) = self.reload_app(name, step_wait)
      if ok {
        reloaded = reloaded + 1
      } else {
        failures.push(msg)
      }
    }
    if failures.length() > 0 {
      return (
        false,
        "reloaded \{reloaded} of \{names.length()} app(s); \{failures.join("; ")}",
      )
    } else {
      return (true, "reloaded all (\{reloaded} app(s))")
    }
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        (false, "app '\{name}' not found")
      } else {
        self.reload_app_unlocked(app, inst_id, step_wait)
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
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        return (false, "app '\{name}' not found")
      }
      let current = app.instances.length()
      if target == current {
        return (true, "app '\{name}' already has \{current} instance(s)")
      }
      if target > current {
        if app.proxy_port > 0 {
          let (proxy_ok, proxy_err) = self.start_app_proxy(app)
          if !proxy_ok {
            return (
              false,
              "scale aborted before adding instances; proxy is unavailable: \{proxy_err}",
            )
          }
        }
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
          app.instances.push(inst)
          self.spawn_instance_loop(app, inst)
        }
        @async.sleep(80)
        (true, "scaled '\{name}' from \{current} to \{target} instance(s)")
      } else {
        let removed : Array[ManagedInstance] = []
        while app.instances.length() > target {
          let inst = app.instances[app.instances.length() - 1]
          drain_instance_if_needed(app, inst)
          ignore(app.instances.pop())
          removed.push(inst)
        }
        DaemonState::stop_instances_concurrent(removed)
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
    let mut deleted = 0
    let failures : Array[String] = []
    for name in names {
      let (ok, msg) = self.delete_app(name)
      if ok {
        deleted = deleted + 1
      } else {
        failures.push(msg)
      }
    }
    if failures.length() > 0 {
      return (
        false,
        "deleted \{deleted} of \{names.length()} app(s); \{failures.join("; ")}",
      )
    } else {
      return (true, "deleted all (\{deleted} app(s))")
    }
  }
  match self.apps.get(target) {
    None => (false, "app '\{target}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      if app.removed {
        return (false, "app '\{target}' not found")
      }
      // Any operation that already captured this app waits on op_lock and
      // must not resurrect it after it has been removed from self.apps.
      app.removed = true
      app.stop_proxy()
      DaemonState::stop_instances_concurrent(app.instances)
      self.apps.remove(target)
      (true, "deleted '\{target}'")
    }
  }
}
