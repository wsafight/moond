///|
/// Archival generations are named `<main-log>.<N>` and `<main-log>.<N>.gz`.
/// Both suffixes are managed independently so switching `log_compress` cannot
/// strand the archives created by the previous setting.
fn parse_archive_generation(
  base_name : String,
  entry_name : String,
) -> (Int64, Bool)? {
  let prefix = "\{base_name}."
  if !entry_name.has_prefix(prefix) {
    return None
  }
  let rest = entry_name[prefix.length():].to_owned()
  let mut digits = rest
  let mut compressed = false
  if rest.has_suffix(".gz") {
    compressed = true
    digits = rest[:rest.length() - 3].to_owned()
  }
  if digits.length() == 0 {
    return None
  }
  let mut generation = 0L
  for i = 0; i < digits.length(); i = i + 1 {
    let ch = digits[i].to_int()
    if ch < '0'.to_int() || ch > '9'.to_int() {
      return None
    }
    generation = generation * 10L + (ch - '0'.to_int()).to_int64()
    // Any value this large is necessarily outside a sane retention limit.
    // Saturating also avoids overflow on maliciously long directory names.
    if generation > 1_000_000_000L {
      return Some((1_000_000_001L, compressed))
    }
  }
  Some((generation, compressed))
}

///|
fn split_log_path(path : String) -> (String, String) {
  let slash = path.rev_find("/")
  let backslash = path.rev_find("\\")
  let mut separator = -1
  match slash {
    Some(i) => separator = i
    None => ()
  }
  match backslash {
    Some(i) if i > separator => separator = i
    _ => ()
  }
  if separator < 0 {
    (".", path)
  } else {
    let dir = if separator == 0 {
      path[:1].to_owned()
    } else {
      path[:separator].to_owned()
    }
    (dir, path[separator + 1:].to_owned())
  }
}

///|
/// gzip runs in the background. While any archive belonging to this log is
/// being compressed, skip the whole rotation so its input and output cannot be
/// renamed or removed underneath the compressor.
let compression_inflight : Map[String, Unit] = Map([])

///|
/// Merged logs are shared by every instance supervisor. Claim the active log
/// before the first await so only one caller shifts archives and copies or
/// renames the file. This is separate from compression_inflight, which covers
/// the background gzip phase after the active log has been rotated.
let rotation_inflight : Map[String, Unit] = Map([])

///|
fn begin_log_rotation(path : String) -> Bool {
  if rotation_inflight.get(path) is Some(_) {
    false
  } else {
    rotation_inflight[path] = ()
    true
  }
}

///|
fn log_compression_busy(path : String) -> Bool {
  let prefix = "\{path}."
  for archive_path, _ in compression_inflight {
    if archive_path.has_prefix(prefix) {
      return true
    }
  }
  false
}

///|
async fn shift_rotated_archives(
  path : String,
  retain : Int32,
  compress : Bool,
) -> Unit {
  // Retention is deliberately independent of the currently selected suffix.
  ignore(compress)
  if log_compression_busy(path) {
    return
  }
  let keep = if retain > 0 { retain.to_int64() } else { 1L }
  let (dir, base_name) = split_log_path(path)
  let entries = @fs.readdir(dir, include_hidden=false, sort=true) catch {
    _ => []
  }
  let archives : Array[(String, Int64, Bool)] = []
  for entry in entries {
    match parse_archive_generation(base_name, entry) {
      Some((generation, compressed)) =>
        archives.push((entry, generation, compressed))
      None => ()
    }
  }
  // The current `keep`-th generation falls out once the main log becomes the
  // new `.1`. This also prevents stale archives from surviving when there are
  // gaps in the sequence.
  for (entry, generation, _) in archives {
    if generation < 1L || generation >= keep {
      @fs.remove("\{dir}/\{entry}", allow_missing=true) catch {
        _ => ()
      }
    }
  }
  // Move older generations first so a vacated destination is never needed by
  // a later rename. Compressed and uncompressed namespaces are shifted in the
  // same pass and may coexist at the same generation.
  archives.sort_by(fn(a, b) {
    let (_, generation_a, _) = a
    let (_, generation_b, _) = b
    if generation_a > generation_b {
      -1
    } else if generation_a < generation_b {
      1
    } else {
      0
    }
  })
  for (_, generation, compressed) in archives {
    if generation < 1L || generation >= keep {
      continue
    }
    let suffix = if compressed { ".gz" } else { "" }
    let src = "\{path}.\{generation}\{suffix}"
    let dst = "\{path}.\{generation + 1L}\{suffix}"
    @fs.rename(src, dst, replace=true) catch {
      _ => ()
    }
  }
}

///|
fn DaemonState::compress_archive_async(
  self : DaemonState,
  archive_path : String,
) -> Unit {
  compression_inflight[archive_path] = ()
  self.group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
    defer compression_inflight.remove(archive_path)
    ignore(@process.run("gzip", ["-f", archive_path], inherit_env=true)) catch {
      _ => ()
    }
  })
}

///|
async fn DaemonState::rotate_log_if_needed(
  self : DaemonState,
  path : String,
  max_bytes : Int64,
  retain : Int32,
  compress : Bool,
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
    if log_compression_busy(path) || !begin_log_rotation(path) {
      return
    }
    defer rotation_inflight.remove(path)
    shift_rotated_archives(path, retain, compress)
    let first = "\{path}.1"
    @fs.rename(path, first, replace=true) catch {
      _ => return
    }
    if compress {
      self.compress_archive_async(first)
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
async fn DaemonState::copytruncate_log_if_needed(
  self : DaemonState,
  path : String,
  max_bytes : Int64,
  retain : Int32,
  compress : Bool,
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
    if log_compression_busy(path) || !begin_log_rotation(path) {
      return
    }
    defer rotation_inflight.remove(path)
    shift_rotated_archives(path, retain, compress)
    let first = "\{path}.1"
    if stream_copy_file(path, first) {
      @fs.write_binary(path, b"", create_mode=@fs.CreateOrTruncate) catch {
        _ => ()
      }
      if compress {
        self.compress_archive_async(first)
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
            self.copytruncate_log_if_needed(
              app.instances[0].out_log,
              app.max_log_bytes,
              app.log_retain,
              app.log_compress,
            )
            self.copytruncate_log_if_needed(
              app.instances[0].err_log,
              app.max_log_bytes,
              app.log_retain,
              app.log_compress,
            )
          }
        } else {
          for inst in app.instances {
            if inst.status == "online" {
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
            }
          }
        }
      }
    }
  })
}
