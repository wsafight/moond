///|
const FNV_OFFSET_BASIS : UInt64 = 14695981039346656037UL

///|
const FNV_PRIME : UInt64 = 1099511628211UL

///|
fn fnv1a_update_u64(hash : UInt64, v : UInt64) -> UInt64 {
  let mut h = hash
  for shift = 0; shift < 64; shift = shift + 8 {
    let b = (v >> shift) & 0xffUL
    h = (h ^ b) * FNV_PRIME
  }
  h
}

///|
fn fnv1a_update_str(hash : UInt64, s : String) -> UInt64 {
  let mut h = hash
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s[i].to_uint64()
    h = (h ^ (ch & 0xffUL)) * FNV_PRIME
    h = (h ^ ((ch >> 8) & 0xffUL)) * FNV_PRIME
  }
  (h ^ 0xffUL) * FNV_PRIME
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
  hash : Ref[UInt64],
) -> Unit {
  if depth > 6 {
    return
  }
  let kind = @fs.kind(path) catch { _ => return }
  match kind {
    @fs.Regular => {
      let size = @fs.file_size(path) catch { _ => 0L }
      let ts = @fs.mtime(path) catch { _ => return }
      let mut h = fnv1a_update_str(hash.val, path)
      h = fnv1a_update_u64(h, size.reinterpret_as_uint64())
      h = fnv1a_update_u64(h, ts.msec().reinterpret_as_uint64())
      h = fnv1a_update_u64(
        h,
        ts.subsec_nanos().to_int64().reinterpret_as_uint64(),
      )
      hash.val = h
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
          scan_watch_path(child, ignores, depth + 1, hash)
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
) -> UInt64 {
  let hash : Ref[UInt64] = { val: FNV_OFFSET_BASIS, }
  for target in targets {
    let resolved = resolve_watch_path(cwd, target)
    scan_watch_path(resolved, ignores, 0, hash)
  }
  if hash.val == 0UL {
    1UL
  } else {
    hash.val
  }
}

///|
fn DaemonState::start_watch_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    let mut idle_ticks : Int32 = 0
    while !self.shutting_down {
      @async.sleep(@protocol.DEFAULT_WATCH_INTERVAL_MS)
      if self.shutting_down {
        break
      }
      // Collect active watch roots and poll OS-native kqueue/inotify events first
      let watch_roots : Array[String] = []
      for _, app in self.apps {
        if app.watch.length() == 0 {
          continue
        }
        for target in app.watch {
          watch_roots.push(resolve_watch_path(app.cwd, target))
        }
      }
      if watch_roots.length() == 0 {
        idle_ticks = 0
        continue
      }
      let native_ev = @sys.watch_poll(watch_roots)
      // If OS-native watcher is active and reported idle, skip directory traversal (periodic 10s reconciliation)
      if native_ev == 0 {
        idle_ticks = idle_ticks + 1
        if idle_ticks < 20 {
          continue
        }
      }
      idle_ticks = 0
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
        if app.watch_fingerprint == 0UL {
          app.watch_fingerprint = fp
        } else if fp != app.watch_fingerprint {
          app.watch_fingerprint = fp
          to_reload.push((app.name, app.watch_delay_ms))
        }
      }
      for pair in to_reload {
        let (name, delay_ms) = pair
        self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
          if delay_ms > 0 {
            @async.sleep(delay_ms)
          }
          if self.shutting_down {
            return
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
        })
      }
    }
  })
}
