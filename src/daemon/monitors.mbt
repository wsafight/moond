///|
async fn check_health_once(health_url : String, health_tcp : String) -> Bool {
  let timeout_ms = @protocol.DEFAULT_HEALTH_TIMEOUT_MS
  if health_url.length() > 0 {
    let ok = @async.with_timeout(timeout_ms, async fn() {
      let (hdr, _) = @http.get(health_url)
      hdr.code >= 200 && hdr.code < 400
    }) catch {
      _ => false
    }
    return ok
  }
  if health_tcp.length() > 0 {
    let ok = @async.with_timeout(timeout_ms, async fn() {
      let addr = @socket.Addr::parse(health_tcp)
      let conn = @socket.Tcp::connect(addr)
      conn.close()
      true
    }) catch {
      _ => false
    }
    return ok
  }
  true
}

///|
fn DaemonState::start_metrics_and_guard_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    let mut sample_cursor : Int32 = 0
    while !self.shutting_down {
      @async.sleep(1500)
      if self.shutting_down {
        break
      }
      let now = @async.now()
      let online_list : Array[(ManagedApp, ManagedInstance)] = []
      for _, app in self.apps {
        for inst in app.instances {
          if inst.status == "online" && inst.pid > 0 {
            online_list.push((app, inst))
          }
        }
      }
      let total = online_list.length()
      if total == 0 {
        continue
      }
      // Tiered sampling: when > 16 instances are online, sample a slice of 16 per tick
      // while always checking memory guards on apps with max_memory_bytes set.
      let batch = if total > 16 { 16 } else { total }
      let to_restart : Array[(ManagedApp, ManagedInstance)] = []
      for step = 0; step < total; step = step + 1 {
        let idx = (sample_cursor + step) % total
        let (app, inst) = online_list[idx]
        if step < batch {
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
        }
        if app.max_memory_bytes > 0L {
          let rss = @sys.process_rss_bytes(inst.pid)
          if rss > app.max_memory_bytes {
            to_restart.push((app, inst))
          }
        }
      }
      sample_cursor = (sample_cursor + batch) % total
      for pair in to_restart {
        let (app, inst) = pair
        self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
          if self.shutting_down {
            return
          }
          app.op_lock.acquire()
          defer app.op_lock.release()
          if app.removed {
            return
          }
          if inst.desired_running &&
            inst.status == "online" &&
            !self.shutting_down {
            let prev_restarts = inst.restarts
            self.fire_alert(
              app,
              inst.id,
              "memory_restart",
              "exceeded max_memory_bytes (\{app.max_memory_bytes})",
            )
            DaemonState::stop_instance(inst)
            self.spawn_instance_loop(app, inst)
            inst.restarts = prev_restarts + 1
          }
        })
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
        let ok = check_health_for_app(app)
        if ok {
          app.health_failures = 0
        } else {
          app.health_failures = app.health_failures + 1
          let retries = if app.health_retries > 0 {
            app.health_retries
          } else {
            @protocol.DEFAULT_HEALTH_RETRIES
          }
          if app.health_failures >= retries {
            app.health_failures = 0
            self.fire_alert(
              app,
              0,
              "health_unhealthy",
              "health check failed \{retries} consecutive times",
            )
            to_reload.push(app.name)
          }
        }
      }
      for name in to_reload {
        if !self.shutting_down {
          self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
            if !self.shutting_down {
              ignore(self.reload_app(name, 300))
            }
          })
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
      let now_local = @sys.local_time()
      let year = now_local.year.to_int64()
      let month = now_local.month
      let dom = now_local.day
      let hour = now_local.hour
      let minute = now_local.minute
      let dow = now_local.dow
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
          self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
            if !self.shutting_down {
              ignore(self.reload_app(name, 300))
            }
          })
        }
      }
    }
  })
}

///|
fn expand_instance_health_target(
  target : String,
  app : ManagedApp,
  inst : ManagedInstance,
) -> String {
  let port = worker_proxy_port(app, inst.id).to_string()
  target
  .split("{worker_port}")
  .join(port)
  .split("{port}")
  .join(port)
  .split("{instance}")
  .join(inst.id.to_string())
  .split("{id}")
  .join(inst.id.to_string())
}

///|
fn health_target_uses_instance_port(app : ManagedApp) -> Bool {
  app.health_url.contains("{port}") ||
  app.health_url.contains("{worker_port}") ||
  app.health_tcp.contains("{port}") ||
  app.health_tcp.contains("{worker_port}")
}

///|
fn health_target_has_instance_placeholders(app : ManagedApp) -> Bool {
  health_target_uses_instance_port(app) ||
  app.health_url.contains("{instance}") ||
  app.health_url.contains("{id}") ||
  app.health_tcp.contains("{instance}") ||
  app.health_tcp.contains("{id}")
}

///|
async fn check_health_for_app(app : ManagedApp) -> Bool {
  if !health_target_has_instance_placeholders(app) {
    let ok = check_health_once(app.health_url, app.health_tcp)
    for inst in app.instances {
      if inst.status == "online" {
        inst.health_status = if ok { "healthy" } else { "unhealthy" }
      }
    }
    return ok
  }
  let mut all_ok = true
  for inst in app.instances {
    if inst.status != "online" {
      continue
    }
    let url = expand_instance_health_target(app.health_url, app, inst)
    let tcp = expand_instance_health_target(app.health_tcp, app, inst)
    let ok = check_health_once(url, tcp)
    inst.health_status = if ok { "healthy" } else { "unhealthy" }
    if !ok {
      all_ok = false
    }
  }
  all_ok
}

///|
async fn wait_for_readiness(
  app : ManagedApp,
  inst : ManagedInstance,
  step_wait : Int32,
) -> (Bool, String) {
  if app.health_url.length() == 0 && app.health_tcp.length() == 0 {
    @async.sleep(step_wait)
    if inst.status == "errored" {
      return (false, "instance \{inst.id} entered errored state")
    }
    return (true, "")
  }
  if health_target_uses_instance_port(app) && app.proxy_port <= 0 {
    return (
      false, "instance health target uses {port} placeholder but proxy_port is disabled",
    )
  }
  let health_url = expand_instance_health_target(app.health_url, app, inst)
  let health_tcp = expand_instance_health_target(app.health_tcp, app, inst)
  let deadline = @async.now() +
    (if step_wait > 5000 { step_wait } else { 5000 }).to_int64()
  while @async.now() < deadline {
    if inst.status == "errored" {
      return (false, "instance \{inst.id} entered errored state")
    }
    if check_health_once(health_url, health_tcp) {
      if health_target_uses_instance_port(app) {
        inst.ready = true
        inst.health_status = "healthy"
      }
      return (true, "")
    }
    @async.sleep(150)
  }
  (
    false,
    "instance \{inst.id} did not become healthy within the timeout (status=\{inst.status})",
  )
}
