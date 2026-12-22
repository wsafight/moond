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
/// Terminate every descendant in a worker's Unix process group / Windows
/// process tree. The ID is retained after the direct child exits, so this also
/// covers a supervisor that is currently sleeping between restart attempts.
async fn terminate_worker_group(
  group_id : Int32,
  timeout_ms : Int32,
) -> Unit nocancel {
  if group_id <= 0 || !@sys.process_group_alive(group_id) {
    return
  }
  ignore(@sys.kill_group(group_id, @sys.SIGTERM))
  let timeout = if timeout_ms > 0 {
    timeout_ms
  } else {
    @protocol.DEFAULT_KILL_TIMEOUT_MS
  }
  let deadline = @async.now() + timeout.to_int64()
  @async.protect_from_cancel(async fn() {
    while @sys.process_group_alive(group_id) && @async.now() < deadline {
      @async.sleep(50)
    }
  }) catch {
    _ => ()
  }
  if @sys.process_group_alive(group_id) {
    ignore(@sys.kill_group(group_id, @sys.SIGKILL))
  }
}

///|
/// Wait briefly after SIGKILL and after the direct child has been reaped.
/// A group can remain visible as a zombie until that final wait, so checking
/// only immediately after kill can report success while descendants are still
/// exiting. Returns false if the bounded settle wait expired.
async fn settle_worker_group(
  group_id : Int32,
  timeout_ms : Int32,
) -> Bool nocancel {
  if group_id <= 0 || !@sys.process_group_alive(group_id) {
    return true
  }
  let settle_ms = if timeout_ms > 0 && timeout_ms < 1000 {
    timeout_ms
  } else {
    1000
  }
  let deadline = @async.now() + settle_ms.to_int64()
  @async.protect_from_cancel(async fn() {
    while @sys.process_group_alive(group_id) && @async.now() < deadline {
      @async.sleep(20)
    }
  }) catch {
    _ => ()
  }
  if @sys.process_group_alive(group_id) {
    ignore(@sys.kill_group(group_id, @sys.SIGKILL))
    false
  } else {
    true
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
      inst.kill_timeout_ms = kill_timeout
      if inst.process_group_id > 0 {
        let old_group_id = inst.process_group_id
        terminate_worker_group(old_group_id, kill_timeout)
        if !settle_worker_group(old_group_id, kill_timeout) {
          // Never overwrite the only ID that can still clean up an old group.
          inst.status = "errored"
          inst.desired_running = false
          self.fire_alert(
            app,
            inst.id,
            "crash_errored",
            "previous process group \{old_group_id} did not exit; restart aborted",
          )
          break
        }
        inst.process_group_id = 0
      }
      let mut spawn_cmd = app.cmd
      let mut spawn_args = app.args
      if self.worker_launcher.length() > 0 && @sys.platform_name() != "windows" {
        spawn_cmd = self.worker_launcher
        spawn_args = ["__exec", app.cmd]
        for arg in app.args {
          spawn_args.push(arg)
        }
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
              spawn_cmd,
              spawn_args,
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
            inst.process_group_id = proc.pid
            inst.status = "online"
            run_started = @async.now()
            inst.started_at = run_started
            inst.last_cpu_ms = 0L
            inst.last_cpu_sample_ms = run_started
            exit_code = proc.wait()
          } else {
            let proc = @process.spawn(
              sub_group,
              spawn_cmd,
              spawn_args,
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
            inst.process_group_id = proc.pid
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
/// Remove the instance from new proxy rotations before sending signals. The
/// status remains online until process cleanup finishes, so draining is the
/// gate that immediately stops new traffic while existing connections settle.
fn begin_instance_stop(inst : ManagedInstance) -> Unit {
  inst.desired_running = false
  inst.draining = true
  inst.ready = false
}

///|
async fn DaemonState::stop_instance(inst : ManagedInstance) -> Unit nocancel {
  begin_instance_stop(inst)
  let direct_pid = inst.pid
  let group_id = if inst.process_group_id > 0 {
    inst.process_group_id
  } else {
    direct_pid
  }
  let timeout = if inst.kill_timeout_ms > 0 {
    inst.kill_timeout_ms
  } else {
    @protocol.DEFAULT_KILL_TIMEOUT_MS
  }
  terminate_worker_group(group_id, timeout)
  ignore(settle_worker_group(group_id, timeout))
  match inst.task {
    Some(task) => {
      let task_done = try {
        match task.try_wait() {
          Some(_) => true
          None => false
        }
      } catch {
        _ => true
      }
      if !task_done {
        task.cancel()
      }
      @async.protect_from_cancel(async fn() {
        ignore(task.wait() catch { _ => () })
      }) catch {
        _ => ()
      }
      inst.task = None
    }
    None => ()
  }
  // Closing the small spawn/cancellation race: if the task started another
  // child after the initial snapshot, clean up that group as well.
  let final_group_id = inst.process_group_id
  if final_group_id > 0 && final_group_id != group_id {
    terminate_worker_group(final_group_id, timeout)
    ignore(settle_worker_group(final_group_id, timeout))
  }
  let tracked_group_id = if final_group_id > 0 {
    final_group_id
  } else {
    group_id
  }
  if !@sys.process_group_alive(tracked_group_id) {
    inst.process_group_id = 0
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
