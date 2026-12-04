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
/// Stream-copy `src_path` to `dst_path` in fixed 64KB chunks to avoid loading large logs into RAM.
async fn stream_copy_file(src_path : String, dst_path : String) -> Bool {
  let src = @fs.open(src_path, mode=@fs.ReadOnly) catch { _ => return false }
  defer src.close()
  let dst = @fs.open(
    dst_path,
    mode=@fs.WriteOnly,
    create_mode=@fs.CreateOrTruncate,
  ) catch {
    _ => return false
  }
  defer dst.close()
  while true {
    let chunk_opt = src.read() catch { _ => return false }
    match chunk_opt {
      None => break
      Some(chunk) =>
        if chunk.length() > 0 {
          dst.write(chunk) catch {
            _ => return false
          }
        }
    }
  }
  true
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
    shift_rotated_archives(path, retain)
    if stream_copy_file(path, "\{path}.1") {
      @fs.write_binary(path, b"", create_mode=@fs.CreateOrTruncate) catch {
        _ => ()
      }
    }
  }
}

///|
/// Keep the append log file descriptor open across lines to avoid per-line open/close syscalls.
async fn pipe_with_timestamps(
  reader : @process.ReadFromProcess,
  log_path : String,
) -> Unit {
  defer reader.close()
  let file_opt : Ref[@fs.File?] = {
    val: Some(
      @fs.open(
        log_path,
        mode=@fs.WriteOnly,
        append=true,
        create_mode=@fs.OpenOrCreate,
      ),
    ) catch {
      _ => None
    },
  }
  defer (match file_opt.val {
    Some(f) => f.close()
    None => ()
  })
  while true {
    let chunk_opt = reader.read_until(b"\n") catch { _ => None }
    match chunk_opt {
      None => {
        let rest = reader.read_all() catch { _ => b"" }
        if rest.length() > 0 {
          let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(rest)}\n"
          match file_opt.val {
            Some(f) => f.write(@utf8.encode(line)) catch { _ => () }
            None => ()
          }
        }
        break
      }
      Some(bytes) => {
        let line = "[\{@sys.local_timestamp()}] \{@utf8.decode_lossy(bytes)}\n"
        match file_opt.val {
          Some(f) =>
            f.write(@utf8.encode(line)) catch {
              _ => {
                f.close()
                file_opt.val = Some(
                  @fs.open(
                    log_path,
                    mode=@fs.WriteOnly,
                    append=true,
                    create_mode=@fs.OpenOrCreate,
                  ),
                ) catch {
                  _ => None
                }
                match file_opt.val {
                  Some(nf) => nf.write(@utf8.encode(line)) catch { _ => () }
                  None => ()
                }
              }
            }
          None => ()
        }
      }
    }
  }
}

///|
fn DaemonState::start_log_rotation_loop(self : DaemonState) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    while !self.shutting_down {
      @async.sleep(3000)
      if self.shutting_down {
        break
      }
      for _, app in self.apps {
        if app.max_log_bytes <= 0L {
          continue
        }
        if app.merge_logs {
          let mut has_online = false
          for inst in app.instances {
            if inst.status == "online" {
              has_online = true
              break
            }
          }
          if has_online && app.instances.length() > 0 {
            copytruncate_log_if_needed(
              app.instances[0].out_log,
              app.max_log_bytes,
              app.log_retain,
            )
            copytruncate_log_if_needed(
              app.instances[0].err_log,
              app.max_log_bytes,
              app.log_retain,
            )
          }
        } else {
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
    }
  })
}
