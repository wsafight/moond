///|
/// Read the last `limit` lines of a log file using an expanding tail window
/// (starting at 64KB) so large log files are never loaded whole into RAM.
async fn read_tail_lines(
  path : String,
  file_sz : Int64,
  limit : Int32,
) -> Array[String] {
  if file_sz <= 0L || limit <= 0 {
    return []
  }
  let mut window : Int64 = 65_536L
  let max_window : Int64 = 1_048_576L
  while true {
    let offset = if file_sz > window { file_sz - window } else { 0L }
    let raw : Bytes = try {
      let file = @fs.open(path, mode=@fs.ReadOnly)
      defer file.close()
      file.at(offset).read_all()
    } catch {
      _ => return []
    }
    let text = @utf8.decode_lossy(raw)
    let all_lines : Array[String] = []
    for part in text.split("\n") {
      all_lines.push(part.to_owned())
    }
    // Strip trailing empty line caused by final '\n'
    if all_lines.length() > 0 && all_lines[all_lines.length() - 1].length() == 0 {
      ignore(all_lines.pop())
    }
    // If we started mid-file, drop the first partial line unless we already hit max_window
    let start_idx = if offset > 0L && all_lines.length() > 0 { 1 } else { 0 }
    let available = all_lines.length() - start_idx
    if available >= limit || offset == 0L || window >= max_window {
      let from = if available > limit {
        all_lines.length() - limit
      } else {
        start_idx
      }
      let out : Array[String] = []
      for j = from; j < all_lines.length(); j = j + 1 {
        out.push(all_lines[j])
      }
      return out
    }
    window = window * 2L
  }
  []
}

///|
fn log_line_matches(
  line : String,
  grep : String,
  since : String,
) -> Bool {
  if grep.length() > 0 && !line.contains(grep) {
    return false
  }
  if since.length() > 0 {
    // Expect lines prefixed with "YYYY-MM-DD HH:MM:SS" or "[YYYY-MM-DD HH:MM:SS]"
    let trimmed = if line.has_prefix("[") {
      line[1:].to_owned()
    } else {
      line
    }
    if trimmed.length() < since.length() {
      return false
    }
    let prefix = trimmed[:since.length()].to_owned()
    if prefix < since {
      return false
    }
  }
  true
}

///|
fn colored_label(idx : Int32, label : String) -> String {
  let colors = ["\u{1b}[36m", "\u{1b}[32m", "\u{1b}[33m", "\u{1b}[35m", "\u{1b}[34m"]
  let c = colors[idx % colors.length()]
  "\{c}[\{label}]\u{1b}[0m"
}

///|
async fn print_log_tail(
  label : String,
  path : String,
  lines_limit : Int32,
  grep : String,
  since : String,
  labels : Array[String],
  paths : Array[String],
  offsets : Array[Int64],
  pending : Array[String],
) -> Unit {
  labels.push(label)
  paths.push(path)
  let file_sz = @fs.file_size(path) catch { _ => 0L }
  offsets.push(file_sz)
  pending.push("")
  let lines = read_tail_lines(path, file_sz, lines_limit)
  println("==> \{path} <==")
  for line in lines {
    if log_line_matches(line, grep, since) {
      println(line)
    }
  }
}

///|
async fn cmd_logs(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    eprintln(
      "error: missing app name. Usage: moond logs <name|name:id|all> [-n <lines>] [--err] [-f] [--grep <kw>] [--since <ts>]",
    )
    return 1
  }
  let (name, inst_id) = @protocol.parse_target(args[0])
  let mut lines_limit : Int32 = 50
  let mut use_err = false
  let mut follow = false
  let mut grep = ""
  let mut since = ""
  let mut i = 1
  while i < args.length() {
    let arg = args[i]
    if arg == "-n" && i + 1 < args.length() {
      let parsed = @string.parse_int(args[i + 1]) catch {
        _ => {
          eprintln("[moond] error: invalid -n value '\{args[i + 1]}'")
          return 1
        }
      }
      if parsed < 0 {
        eprintln("[moond] error: -n must be >= 0")
        return 1
      }
      lines_limit = parsed
      i = i + 2
    } else if arg == "--err" {
      use_err = true
      i = i + 1
    } else if arg == "-f" || arg == "--follow" {
      follow = true
      i = i + 1
    } else if (arg == "--grep" || arg == "-g") && i + 1 < args.length() {
      grep = args[i + 1]
      i = i + 2
    } else if arg == "--since" && i + 1 < args.length() {
      since = args[i + 1]
      i = i + 2
    } else {
      i = i + 1
    }
  }
  let home = @protocol.moond_home()
  let labels : Array[String] = []
  let paths : Array[String] = []
  let offsets : Array[Int64] = []
  let pending : Array[String] = []
  if name == "all" && inst_id is None {
    let dir = @protocol.logs_dir(home)
    let suffix = if use_err { ".err.log" } else { ".out.log" }
    let entries = @fs.readdir(dir, include_hidden=false, sort=true) catch {
      _ => []
    }
    for entry in entries {
      if entry.has_suffix(suffix) {
        let label = entry[:entry.length() - suffix.length()].to_owned()
        let full = "\{dir}/\{entry}"
        print_log_tail(
          label,
          full,
          lines_limit,
          grep,
          since,
          labels,
          paths,
          offsets,
          pending,
        )
      }
    }
  } else {
    match inst_id {
      Some(id) => {
        let path = if use_err {
          @protocol.err_log_path(home, name, id)
        } else {
          @protocol.out_log_path(home, name, id)
        }
        if @fs.exists(path) {
          print_log_tail(
            "\{name}:\{id}",
            path,
            lines_limit,
            grep,
            since,
            labels,
            paths,
            offsets,
            pending,
          )
        }
      }
      None => {
        let merged_path = if use_err {
          @protocol.merged_err_log_path(home, name)
        } else {
          @protocol.merged_out_log_path(home, name)
        }
        if @fs.exists(merged_path) {
          print_log_tail(
            name,
            merged_path,
            lines_limit,
            grep,
            since,
            labels,
            paths,
            offsets,
            pending,
          )
        }
        let mut idx : Int32 = 0
        while true {
          let path = if use_err {
            @protocol.err_log_path(home, name, idx)
          } else {
            @protocol.out_log_path(home, name, idx)
          }
          if @fs.exists(path) {
            print_log_tail(
              "\{name}:\{idx}",
              path,
              lines_limit,
              grep,
              since,
              labels,
              paths,
              offsets,
              pending,
            )
            idx = idx + 1
          } else {
            break
          }
        }
      }
    }
  }
  if paths.length() == 0 {
    eprintln("[moond] no log files found for '\{args[0]}'")
    return 1
  }
  if !follow {
    return 0
  }
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  ignore(
    @async.handle_cancellation(async fn() {
      while true {
        @async.sleep(200)
        for p_idx = 0; p_idx < paths.length(); p_idx = p_idx + 1 {
          let path = paths[p_idx]
          let size = @fs.file_size(path) catch { _ => continue }
          let prev_offset = offsets[p_idx]
          let read_from = if size < prev_offset {
            pending[p_idx] = ""
            0L
          } else {
            prev_offset
          }
          if size <= read_from {
            offsets[p_idx] = size
            continue
          }
          let chunk_opt : Bytes? = try {
            let file = @fs.open(path, mode=@fs.ReadOnly)
            defer file.close()
            file.at(read_from).read()
          } catch {
            _ => None
          }
          match chunk_opt {
            Some(bytes) if bytes.length() > 0 => {
              offsets[p_idx] = read_from + bytes.length().to_int64()
              let combined = pending[p_idx] + @utf8.decode_lossy(bytes)
              let parts : Array[String] = []
              for part in combined.split("\n") {
                parts.push(part.to_owned())
              }
              if parts.length() > 0 {
                // Keep trailing incomplete line buffered until '\n' arrives
                pending[p_idx] = parts[parts.length() - 1]
                for j = 0; j < parts.length() - 1; j = j + 1 {
                  let s = parts[j]
                  if !log_line_matches(s, grep, since) {
                    continue
                  }
                  if paths.length() > 1 {
                    println("\{colored_label(p_idx, labels[p_idx])} \{s}")
                  } else {
                    println(s)
                  }
                }
              }
            }
            _ => ()
          }
        }
      }
    }),
  )
  0
}
