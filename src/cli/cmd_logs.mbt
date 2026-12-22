///|
/// Read the last `limit` lines by scanning backwards in bounded 64KB chunks.
/// Lines split across chunk boundaries are assembled as bytes before UTF-8
/// decoding, and the whole file is never loaded into memory.
async fn read_tail_lines(
  path : String,
  file_sz : Int64,
  limit : Int32,
) -> Array[String] {
  if file_sz <= 0L || limit <= 0 {
    return []
  }
  let file = @fs.open(path, mode=@fs.ReadOnly) catch { _ => return [] }
  defer file.close()
  let reversed : Array[String] = []
  let mut pending : Bytes = b""
  let mut end_offset = file_sz
  let mut at_eof = true
  let mut reached_start = false
  let mut done = false
  while end_offset > 0L && !done {
    let chunk_size = if end_offset >= 65_536L { 65_536L } else { end_offset }
    let start_offset = end_offset - chunk_size
    let chunk : Bytes = file.at(start_offset).read_exactly(chunk_size.to_int()) catch {
        // The file may have been rotated/truncated concurrently. Keep the
        // lines already collected from the newer portion.
        _ => break
      }
    let mut search_end = chunk.length()
    while !done {
      let newline = chunk[:search_end].rev_find(b"\n")
      match newline {
        None => break
        Some(nl) => {
          let mut line_bytes = chunk[nl + 1:search_end].to_owned()
          if pending.length() > 0 {
            line_bytes = line_bytes + pending
          }
          // `pending` belonged to the line ending at this newline. Once that
          // line is assembled, do not append the same suffix to older lines.
          pending = b""
          // A final newline terminates the last real line; it does not introduce
          // an extra empty line in tail output.
          let skip_trailing_empty = at_eof && nl == chunk.length() - 1
          search_end = nl
          at_eof = false
          if !skip_trailing_empty {
            reversed.push(@utf8.decode_lossy(line_bytes))
            if reversed.length() >= limit {
              done = true
            }
          }
        }
      }
    }
    if done {
      break
    }
    let prefix = chunk[:search_end].to_owned()
    pending = if pending.length() > 0 { prefix + pending } else { prefix }
    end_offset = start_offset
    if end_offset == 0L {
      reached_start = true
    }
    at_eof = false
  }
  if !done && reached_start {
    // The remaining prefix is the first line, including a legitimately empty
    // first line when the file starts with '\n'.
    reversed.push(@utf8.decode_lossy(pending))
  }
  let out : Array[String] = []
  for i = reversed.length() - 1; i >= 0; i = i - 1 {
    out.push(reversed[i])
  }
  out
}

///|
/// Stream the file line-by-line and retain only the last `limit` matching
/// lines. Unlike applying grep/since to a small raw tail window, this scans the
/// complete log so matches older than `-n` raw lines are not missed.
async fn read_filtered_lines(
  path : String,
  limit : Int32,
  grep : String,
  since : String,
) -> Array[String] {
  if limit <= 0 {
    return []
  }
  let file = @fs.open(path, mode=@fs.ReadOnly) catch { _ => return [] }
  defer file.close()
  let ring : Array[String] = []
  let mut ring_pos = 0
  while true {
    let line_opt : Bytes? = file.read_until(b"\n") catch { _ => None }
    match line_opt {
      None => break
      Some(raw_line) => {
        let line = @utf8.decode_lossy(raw_line)
        if log_line_matches(line, grep, since) {
          if ring.length() < limit {
            ring.push(line)
          } else {
            ring[ring_pos] = line
            ring_pos = (ring_pos + 1) % limit
          }
        }
      }
    }
  }
  if ring.length() == limit && ring_pos > 0 {
    let ordered : Array[String] = []
    for i = 0; i < limit; i = i + 1 {
      ordered.push(ring[(ring_pos + i) % limit])
    }
    return ordered
  }
  ring
}

///|
/// Split complete newline-terminated lines while retaining the trailing bytes.
/// Keeping the remainder as bytes avoids decoding a multibyte UTF-8 character
/// separately when a read ends in the middle of that character.
fn drain_complete_log_lines(
  pending : Bytes,
  chunk : Bytes,
) -> (Array[String], Bytes) {
  let data = pending + chunk
  let lines : Array[String] = []
  let mut start = 0
  while true {
    match data[start:].find(b"\n") {
      Some(relative) => {
        let newline = start + relative
        lines.push(@utf8.decode_lossy(data[start:newline].to_owned()))
        start = newline + 1
      }
      None => break
    }
  }
  (lines, data[start:].to_owned())
}

///|
fn log_line_matches(line : String, grep : String, since : String) -> Bool {
  if grep.length() > 0 && !line.contains(grep) {
    return false
  }
  if since.length() > 0 {
    // Expect lines prefixed with "YYYY-MM-DD HH:MM:SS" or "[YYYY-MM-DD HH:MM:SS]"
    let trimmed = if line.has_prefix("[") { line[1:].to_owned() } else { line }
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
  let colors = [
    "\u{1b}[36m", "\u{1b}[32m", "\u{1b}[33m", "\u{1b}[35m", "\u{1b}[34m",
  ]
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
  pending : Array[Bytes],
) -> Unit {
  labels.push(label)
  paths.push(path)
  let file_sz = @fs.file_size(path) catch { _ => 0L }
  offsets.push(file_sz)
  pending.push(b"")
  let has_filter = grep.length() > 0 || since.length() > 0
  let lines = if has_filter {
    read_filtered_lines(path, lines_limit, grep, since)
  } else {
    read_tail_lines(path, file_sz, lines_limit)
  }
  println("==> \{path} <==")
  for line in lines {
    println(line)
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
  let mut options_done = false
  let mut i = 1
  while i < args.length() {
    let arg = args[i]
    if !options_done && arg == "--" {
      options_done = true
      i = i + 1
    } else if !options_done && arg == "-n" {
      let raw = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '-n' requires a line count")
          return 1
        }
      }
      let parsed = @string.parse_int(raw) catch {
        _ => {
          eprintln("[moond] error: invalid -n value '\{raw}'")
          return 1
        }
      }
      if parsed < 0 {
        eprintln("[moond] error: -n must be >= 0")
        return 1
      }
      lines_limit = parsed
      i = i + 2
    } else if !options_done && arg == "--err" {
      use_err = true
      i = i + 1
    } else if !options_done && (arg == "-f" || arg == "--follow") {
      follow = true
      i = i + 1
    } else if !options_done && (arg == "--grep" || arg == "-g") {
      grep = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '\{arg}' requires a keyword")
          return 1
        }
      }
      i = i + 2
    } else if !options_done && arg == "--since" {
      since = match required_option_value(args, i) {
        Some(value) => value
        None => {
          eprintln("[moond] error: option '--since' requires a timestamp")
          return 1
        }
      }
      i = i + 2
    } else if !options_done && arg.has_prefix("-") && arg != "-" {
      eprintln("[moond] error: unknown option '\{arg}'")
      return 1
    } else {
      eprintln("[moond] error: unexpected argument '\{arg}'")
      return 1
    }
  }
  let home = @protocol.moond_home()
  let labels : Array[String] = []
  let paths : Array[String] = []
  let offsets : Array[Int64] = []
  let pending : Array[Bytes] = []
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
          label, full, lines_limit, grep, since, labels, paths, offsets, pending,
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
            name, merged_path, lines_limit, grep, since, labels, paths, offsets,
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
            pending[p_idx] = b""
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
              let (parts, remainder) = drain_complete_log_lines(
                pending[p_idx],
                bytes,
              )
              // Keep trailing incomplete bytes buffered until '\n' arrives.
              pending[p_idx] = remainder
              for s in parts {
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
            _ => ()
          }
        }
      }
    }),
  )
  0
}
