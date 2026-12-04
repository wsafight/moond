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
  inst.last_cpu_ms = 0L
  inst.last_cpu_sample_ms = 0L
  inst.cpu_tenths = 0
  inst.draining = false
  inst.ready = false
  inst.health_status = if app.health_url.length() > 0 ||
    app.health_tcp.length() > 0 ||
    app.wait_ready {
    "starting"
  } else {
    "none"
  }
  inst.status = "starting"
  let task = self.group.spawn(allow_failure=true, async fn() {
    let mut consecutive_restarts : Int32 = 0
    while inst.desired_running && !self.shutting_down {
      if app.merge_logs {
        self.copytruncate_log_if_needed(
          inst.out_log,
          app.max_log_bytes,
          app.log_retain,
          app.log_compress,
        )
        self.copytruncate_log_if_needed(
          inst.err_log,
          app.max_log_bytes,
          app.log_retain,
          app.log_compress,
        )
      } else {
        self.rotate_log_if_needed(
          inst.out_log,
          app.max_log_bytes,
          app.log_retain,
          app.log_compress,
        )
        self.rotate_log_if_needed(
          inst.err_log,
          app.max_log_bytes,
          app.log_retain,
          app.log_compress,
        )
      }
      let extra_env = build_instance_env(app, inst)
      if self.port > 0 {
        extra_env["MOOND_READY_URL"] = "\{@protocol.daemon_base_url(self.port)}/apps/ready"
        extra_env["MOOND_READY_TOKEN"] = self.token
      }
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
        self.fire_alert(
          app,
          inst.id,
          "crash_errored",
          "exceeded max_restarts (\{app.max_restarts}), last exit_code=\{exit_code}",
        )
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
  inst.draining = false
  inst.ready = false
  inst.status = "stopped"
}

///|
/// Stop multiple instances concurrently so graceful timeouts do not stack linearly.
async fn DaemonState::stop_instances_concurrent(
  instances : Array[ManagedInstance],
) -> Unit nocancel {
  if instances.length() == 0 {
    return
  }
  if instances.length() == 1 {
    DaemonState::stop_instance(instances[0])
    return
  }
  @async.protect_from_cancel(async fn() {
    @async.with_task_group(fn(g) {
      for inst in instances {
        g.spawn_bg(allow_failure=true, async fn() {
          DaemonState::stop_instance(inst)
        })
      }
    })
  }) catch {
    _ => ()
  }
}
