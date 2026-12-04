///|
async fn DaemonState::stop_app(
  self : DaemonState,
  target : String,
) -> (Bool, String) {
  if target == "all" {
    let all_insts : Array[ManagedInstance] = []
    let mut count = 0
    for _, app in self.apps {
      app.stop_proxy()
      for inst in app.instances {
        all_insts.push(inst)
      }
      count = count + 1
    }
    DaemonState::stop_instances_concurrent(all_insts)
    return (true, "stopped all (\{count} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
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
    let all_insts : Array[ManagedInstance] = []
    let mut count = 0
    for _, app in self.apps {
      app.stop_proxy()
      for inst in app.instances {
        all_insts.push(inst)
      }
      count = count + 1
    }
    DaemonState::stop_instances_concurrent(all_insts)
    for _, app in self.apps {
      ignore(self.start_app_proxy(app))
      for inst in app.instances {
        self.spawn_instance_loop(app, inst)
      }
    }
    @async.sleep(80)
    return (true, "restarted all (\{count} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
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
          ignore(self.start_app_proxy(app))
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
  if app.proxy_port <= 0 || inst.active_conns <= 0 {
    return
  }
  inst.draining = true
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
) -> Unit {
  if app.wait_ready {
    let deadline = if step_wait > 1000 { step_wait } else { 5000 }
    let mut waited : Int32 = 0
    while !inst.ready && waited < deadline {
      @async.sleep(50)
      waited = waited + 50
    }
    return
  }
  wait_for_readiness(app, step_wait)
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
        let inst = app.instances[id]
        drain_instance_if_needed(app, inst)
        DaemonState::stop_instance(inst)
        self.spawn_instance_loop(app, inst)
        wait_for_instance_ready(app, inst, step_wait)
        (true, "reloaded '\{app.name}:\{id}'")
      } else {
        (false, "instance id \{id} out of range for '\{app.name}'")
      }
    None => {
      for i = 0; i < app.instances.length(); i = i + 1 {
        let inst = app.instances[i]
        drain_instance_if_needed(app, inst)
        DaemonState::stop_instance(inst)
        self.spawn_instance_loop(app, inst)
        if i + 1 < app.instances.length() {
          wait_for_instance_ready(app, inst, step_wait)
        } else if app.wait_ready ||
          app.health_url.length() > 0 ||
          app.health_tcp.length() > 0 {
          wait_for_instance_ready(app, inst, step_wait)
        } else {
          @async.sleep(80)
        }
      }
      (
        true,
        "reloaded '\{app.name}' (\{app.instances.length()} instance(s) rolling)",
      )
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
    for name in names {
      ignore(self.reload_app(name, step_wait))
    }
    return (true, "reloaded all (\{names.length()} app(s))")
  }
  let (name, inst_id) = @protocol.parse_target(target)
  match self.apps.get(name) {
    None => (false, "app '\{name}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      self.reload_app_unlocked(app, inst_id, step_wait)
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
          match app.instances.pop() {
            Some(inst) => removed.push(inst)
            None => break
          }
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
    let all_insts : Array[ManagedInstance] = []
    for name, app in self.apps {
      app.stop_proxy()
      names.push(name)
      for inst in app.instances {
        all_insts.push(inst)
      }
    }
    DaemonState::stop_instances_concurrent(all_insts)
    for name in names {
      self.apps.remove(name)
    }
    return (true, "deleted all (\{names.length()} app(s))")
  }
  match self.apps.get(target) {
    None => (false, "app '\{target}' not found")
    Some(app) => {
      app.op_lock.acquire()
      defer app.op_lock.release()
      app.stop_proxy()
      DaemonState::stop_instances_concurrent(app.instances)
      self.apps.remove(target)
      (true, "deleted '\{target}'")
    }
  }
}
