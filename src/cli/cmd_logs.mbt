///|
async fn cmd_logs(args : ArrayView[String]) -> Int32 {
  if args.length() < 1 {
    println(
      "error: missing app name. Usage: moond logs <name> [-n <lines>] [--err] [-f]",
    )
    return 1
  }
  let name = args[0]
  let mut lines_limit : Int32 = 50
  let mut use_err = false
  let mut follow = false
  let mut i = 1
  while i < args.length() {
    let arg = args[i]
    if arg == "-n" && i + 1 < args.length() {
      lines_limit = @string.parse_int(args[i + 1]) catch { _ => 50 }
      i = i + 2
    } else if arg == "--err" {
      use_err = true
      i = i + 1
    } else if arg == "-f" || arg == "--follow" {
      follow = true
      i = i + 1
    } else {
      i = i + 1
    }
  }
  let home = @protocol.moond_home()
  let paths : Array[String] = []
  let offsets : Array[Int64] = []
  let merged_path = if use_err {
    @protocol.merged_err_log_path(home, name)
  } else {
    @protocol.merged_out_log_path(home, name)
  }
  if @fs.exists(merged_path) {
    paths.push(merged_path)
    let file_sz = @fs.file_size(merged_path) catch { _ => 0L }
    offsets.push(file_sz)
    let lines = @fs.read_lines(merged_path)
    let start = if lines.length() > lines_limit {
      lines.length() - lines_limit
    } else {
      0
    }
    println("==> \{merged_path} <==")
    for j = start; j < lines.length(); j = j + 1 {
      println(lines[j])
    }
  }
  let mut idx : Int32 = 0
  while idx < 64 {
    let path = if use_err {
      @protocol.err_log_path(home, name, idx)
    } else {
      @protocol.out_log_path(home, name, idx)
    }
    if @fs.exists(path) {
      paths.push(path)
      let file_sz = @fs.file_size(path) catch { _ => 0L }
      offsets.push(file_sz)
      let lines = @fs.read_lines(path)
      let start = if lines.length() > lines_limit {
        lines.length() - lines_limit
      } else {
        0
      }
      println("==> \{path} <==")
      for j = start; j < lines.length(); j = j + 1 {
        println(lines[j])
      }
      idx = idx + 1
    } else {
      break
    }
  }
  if paths.length() == 0 {
    println("[moond] no log files found for '\{name}'")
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
          let read_from = if size < prev_offset { 0L } else { prev_offset }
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
              let text = @utf8.decode_lossy(bytes)
              for line in text.split("\n") {
                let s = line.to_owned()
                if s.length() > 0 {
                  if paths.length() > 1 {
                    println("[\{name}-\{p_idx}] \{s}")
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
