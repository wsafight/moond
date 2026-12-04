///|
async fn shift_rotated_archives(path : String, retain : Int32) -> Unit {
  let keep = if retain > 0 { retain } else { 1 }
  let mut idx = keep - 1
  while idx >= 1 {
    let src = "\{path}.\{idx}"
    let dst = "\{path}.\{idx + 1}"
    let exists = @fs.exists(src) catch { _ => false }
    if exists {
      @fs.rename(src, dst, replace=true) catch {
        _ => ()
      }
    }
    idx = idx - 1
  }
}

///|
async fn rotate_log_if_needed(
  path : String,
  max_bytes : Int64,
  retain : Int32,
) -> Unit {
  if max_bytes <= 0L {
    return
  }
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let size = @fs.file_size(path) catch { _ => 0L }
  if size >= max_bytes {
    shift_rotated_archives(path, retain)
    @fs.rename(path, "\{path}.1", replace=true) catch {
      _ => ()
    }
  }
}

///|
async fn copytruncate_log_if_needed(
  path : String,
  max_bytes : Int64,
  retain : Int32,
) -> Unit {
  if max_bytes <= 0L {
    return
  }
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return
  }
  let size = @fs.file_size(path) catch { _ => 0L }
  if size >= max_bytes {
    let data = @fs.read_binary(path) catch { _ => return }
    shift_rotated_archives(path, retain)
    @fs.write_binary("\{path}.1", data, create_mode=@fs.CreateOrTruncate) catch {
      _ => return
    }
    @fs.write_binary(path, b"", create_mode=@fs.CreateOrTruncate) catch {
      _ => ()
    }
  }
}

///|
async fn pipe_with_timestamps(
  reader : @process.ReadFromProcess,
  log_path : String,
) -> Unit {
  defer reader.close()
  while true {
    let chunk_opt = reader.read_until(b"\n") catch { _ => None }
    match chunk_opt {
      None => {
        let rest = reader.read_all() catch { _ => b"" }
        if rest.length() > 0 {
          let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(rest)}\n"
          let f = @fs.open(
            log_path,
            mode=@fs.WriteOnly,
            append=true,
            create_mode=@fs.OpenOrCreate,
          ) catch {
            _ => return
          }
          defer f.close()
          f.write(@utf8.encode(line)) catch {
            _ => ()
          }
        }
        break
      }
      Some(bytes) => {
        let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(bytes)}\n"
        let f = @fs.open(
          log_path,
          mode=@fs.WriteOnly,
          append=true,
          create_mode=@fs.OpenOrCreate,
        ) catch {
          _ => continue
        }
        defer f.close()
        f.write(@utf8.encode(line)) catch {
          _ => ()
        }
      }
    }
  }
}

///|
fn DaemonState::start_log_rotation_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(1500)
      if self.shutting_down {
        break
      }
      for _, app in self.apps {
        if app.max_log_bytes <= 0L {
          continue
        }
        for inst in app.instances {
          if inst.status == "online" {
            copytruncate_log_if_needed(
              inst.out_log,
              app.max_log_bytes,
              app.log_retain,
            )
            copytruncate_log_if_needed(
              inst.err_log,
              app.max_log_bytes,
              app.log_retain,
            )
          }
        }
      }
    }
  })
}
