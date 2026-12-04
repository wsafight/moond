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
