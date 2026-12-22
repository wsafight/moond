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
let state_save_sequence : Ref[Int64] = { val: 0L, }

///|
/// Give every save its own temporary inode. Concurrent writers can therefore
/// never truncate one another's JSON or remove another writer's temp file in
/// their error path; rename remains the atomic commit step.
fn next_state_tmp_path(state_path : String) -> String {
  state_save_sequence.val = state_save_sequence.val + 1L
  "\{state_path}.\{@sys.getpid()}.\{state_save_sequence.val}.tmp"
}

///|
async fn DaemonState::save_state(self : DaemonState) -> (Bool, String) {
  let saved_apps : Array[@protocol.StartRequest] = []
  let instance_states : Map[String, Array[@protocol.SavedInstance]] = Map([])
  for _, app in self.apps {
    saved_apps.push(app.to_start_request())
    instance_states[app.name] = app.instances.map(fn(inst) {
      { desired_running: inst.desired_running, status: inst.status, }
    })
  }
  let saved : @protocol.SavedState = {
    apps: saved_apps,
    instance_states: Some(instance_states),
  }
  let path = @protocol.state_file(self.home)
  let tmp_path = next_state_tmp_path(path)
  let text = @json.ToJson::to_json(saved).stringify()
  let res : Result[Unit, Error] = try {
    @fs.write_text(
      tmp_path,
      text,
      create_mode=@fs.CreateOrTruncate,
      permission=0o600,
    )
    @fs.rename(tmp_path, path, replace=true)
    @fs.chmod(path, 0o600) catch {
      _ => ()
    }
    Ok(())
  } catch {
    e => {
      @fs.remove(tmp_path, allow_missing=true) catch {
        _ => ()
      }
      Err(e)
    }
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
      let failures : Array[String] = []
      for req in saved.apps {
        match self.apps.get(req.name) {
          Some(_) => skipped = skipped + 1
          None => {
            let saved_instances = match saved.instance_states {
              Some(states) => states.get(req.name)
              None => None
            }
            let (ok, msg) = self.start_app_with_saved_instances(
              req, saved_instances,
            )
            if ok {
              started = started + 1
            } else {
              failures.push("\{req.name}: \{msg}")
            }
          }
        }
      }
      if failures.length() > 0 {
        let joined = failures.join("; ")
        (
          false,
          "resurrected \{started} app(s) (\{skipped} already running, \{failures.length()} failed: \{joined})",
        )
      } else {
        (true, "resurrected \{started} app(s) (\{skipped} already running)")
      }
    }
  }
}

///|
async fn DaemonState::stop_all(self : DaemonState) -> Unit nocancel {
  self.shutting_down = true
  let all_insts : Array[ManagedInstance] = []
  for _, app in self.apps {
    app.stop_proxy()
    for inst in app.instances {
      all_insts.push(inst)
    }
  }
  DaemonState::stop_instances_concurrent(all_insts)
}

///|
fn DaemonState::list_apps(self : DaemonState) -> Array[@protocol.AppInfo] {
  let result : Array[@protocol.AppInfo] = []
  for _, app in self.apps {
    result.push(app.to_info())
  }
  result
}
