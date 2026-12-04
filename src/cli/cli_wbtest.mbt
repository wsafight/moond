///|
test "basename extracts command name from paths" {
  assert_eq(basename("/usr/local/bin/my-server"), "my-server")
  assert_eq(basename("app.exe"), "app.exe")
  assert_eq(basename("/"), "app")
  assert_eq(basename(""), "app")
}

///|
test "parse_kv parses KEY=VAL pairs including values with equals" {
  assert_eq(parse_kv("PORT=8080"), Some(("PORT", "8080")))
  assert_eq(
    parse_kv("DSN=postgres://u:p@h/db?ssl=1"),
    Some(("DSN", "postgres://u:p@h/db?ssl=1")),
  )
  assert_eq(parse_kv("EMPTY="), Some(("EMPTY", "")))
  assert_eq(parse_kv("NOEQUALS"), None)
  assert_eq(parse_kv("=NOVALKEY"), None)
}

///|
test "pad_right pads shorter strings and preserves longer strings" {
  assert_eq(pad_right("hi", 5), "hi   ")
  assert_eq(pad_right("hello", 5), "hello")
  assert_eq(pad_right("toolong", 4), "toolong")
}

///|
test "format_uptime handles status and duration units" {
  assert_eq(format_uptime(10_000L, 5_000L, "stopped"), "-")
  assert_eq(format_uptime(10_000L, 0L, "online"), "-")
  assert_eq(format_uptime(15_000L, 10_000L, "online"), "5s")
  assert_eq(format_uptime(135_000L, 10_000L, "online"), "2m5s")
  assert_eq(format_uptime(3_661_000L, 1_000L, "online"), "1h1m")
}

///|
test "format_memory formats bytes into KB, MB, GB" {
  assert_eq(format_memory(0L), "-")
  assert_eq(format_memory(-1L), "-")
  assert_eq(format_memory(512L * 1024L), "512KB")
  assert_eq(format_memory(2L * 1024L * 1024L), "2.0MB")
  assert_eq(format_memory(1536L * 1024L), "1.5MB")
  assert_eq(format_memory(2L * 1024L * 1024L * 1024L), "2.0GB")
}

///|
test "format_cpu formats milliseconds and seconds" {
  assert_eq(format_cpu(0L), "-")
  assert_eq(format_cpu(-5L), "-")
  assert_eq(format_cpu(250L), "250ms")
  assert_eq(format_cpu(1500L), "1.5s")
}

///|
test "format_cpu_pct formats tenths of percent" {
  assert_eq(format_cpu_pct(0, "online"), "0.0%")
  assert_eq(format_cpu_pct(125, "online"), "12.5%")
  assert_eq(format_cpu_pct(125, "stopped"), "-")
}

///|
test "xml_escape escapes special XML characters" {
  assert_eq(
    xml_escape("/path/a&b/<c>\"'"),
    "/path/a&amp;b/&lt;c&gt;&quot;&apos;",
  )
  assert_eq(xml_escape("/usr/local/bin/moond"), "/usr/local/bin/moond")
}

///|
test "basename handles trailing and repeated slashes" {
  assert_eq(basename("/usr/bin/"), "bin")
  assert_eq(basename("///double///slashes//tool"), "tool")
  assert_eq(basename("////"), "app")
  assert_eq(basename("plain"), "plain")
}

///|
test "parse_kv rejects empty keys and bare separators" {
  assert_eq(parse_kv("="), None)
  assert_eq(parse_kv("K=V=W"), Some(("K", "V=W")))
  assert_eq(parse_kv("a=="), Some(("a", "=")))
}

///|
test "format_uptime boundary values" {
  // now before start is treated as unknown
  assert_eq(format_uptime(5_000L, 10_000L, "online"), "-")
  // exactly 60 seconds renders minutes
  assert_eq(format_uptime(61_000L, 1_000L, "online"), "1m0s")
  // exactly one hour renders hours
  assert_eq(format_uptime(3_601_000L, 1_000L, "online"), "1h0m")
  // zero elapsed seconds
  assert_eq(format_uptime(10_000L, 10_000L, "online"), "0s")
}

///|
test "format_memory boundary values" {
  assert_eq(format_memory(1023L), "0KB")
  assert_eq(format_memory(1048575L), "1023KB")
  assert_eq(format_memory(1048576L), "1.0MB")
  assert_eq(format_memory(1073741823L), "1023.9MB")
  assert_eq(format_memory(1073741824L), "1.0GB")
}

///|
test "xml_escape keeps empty and plain unicode strings intact" {
  assert_eq(xml_escape(""), "")
  assert_eq(xml_escape("路径/应用"), "路径/应用")
}

///|
test "log_line_matches filters by grep keyword and since timestamp" {
  assert_true(log_line_matches("hello world", "", ""))
  assert_true(log_line_matches("hello world", "world", ""))
  assert_false(log_line_matches("hello world", "moon", ""))
  // since matches plain timestamp prefixes lexicographically
  assert_true(log_line_matches("2024-01-02 10:00:00 msg", "", "2024-01-02"))
  assert_false(log_line_matches("2024-01-01 10:00:00 msg", "", "2024-01-02"))
  // bracketed timestamps are unwrapped before comparison
  assert_true(log_line_matches("[2024-01-02 10:00:00] msg", "", "2024-01-02"))
  assert_false(log_line_matches("[2024-01-01 10:00:00] msg", "", "2024-01-02"))
  // lines shorter than the since prefix never match
  assert_false(log_line_matches("hi", "", "2024-01-02"))
  // grep and since must both pass
  assert_false(
    log_line_matches("2024-01-02 10:00:00 boot", "err", "2024-01-01"),
  )
}

///|
test "colored_label wraps label in ansi codes and cycles palette" {
  assert_eq(colored_label(0, "x"), "\u{1b}[36m[x]\u{1b}[0m")
  assert_eq(colored_label(5, "x"), "\u{1b}[36m[x]\u{1b}[0m")
  assert_eq(colored_label(1, "svc"), "\u{1b}[32m[svc]\u{1b}[0m")
  assert_eq(colored_label(4, "svc"), "\u{1b}[34m[svc]\u{1b}[0m")
}

///|
async test "read_tail_lines reads whole small files and respects limit" {
  let dir = "_build/cli-tailtest-\{@sys.getpid()}"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let path = "\{dir}/small.log"
  let mut body = ""
  for i = 1; i <= 10; i = i + 1 {
    body = "\{body}line\{i}\n"
  }
  @fs.write_text(path, body, create_mode=@fs.CreateOrTruncate)
  let sz = @fs.file_size(path)
  let all = read_tail_lines(path, sz, 50)
  assert_eq(all.length(), 10)
  assert_eq(all[0], "line1")
  assert_eq(all[9], "line10")
  let last3 = read_tail_lines(path, sz, 3)
  assert_eq(last3.length(), 3)
  assert_eq(last3[0], "line8")
  assert_eq(last3[2], "line10")
  // file without trailing newline keeps final partial line
  let partial = "\{dir}/partial.log"
  @fs.write_text(partial, "a\nb\nc", create_mode=@fs.CreateOrTruncate)
  let psz = @fs.file_size(partial)
  let plines = read_tail_lines(partial, psz, 10)
  assert_eq(plines.length(), 3)
  assert_eq(plines[2], "c")
  // degenerate inputs yield no lines
  assert_eq(read_tail_lines(path, 0L, 5).length(), 0)
  assert_eq(read_tail_lines(path, sz, 0).length(), 0)
  assert_eq(read_tail_lines("\{dir}/missing.log", 100L, 5).length(), 0)
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
async test "read_tail_lines expands window to capture lines beyond 64KB" {
  let dir = "_build/cli-tailbig-\{@sys.getpid()}"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let path = "\{dir}/big.log"
  let mut chunk = ""
  for i = 0; i < 100; i = i + 1 {
    chunk = "\{chunk}padding-padding-padding\n"
  }
  let mut body = ""
  for _i = 0; _i < 30; _i = _i + 1 {
    body = "\{body}\{chunk}"
  }
  // ~90KB of padding followed by distinctive tail lines
  body = "\{body}marker-one\nmarker-two\n"
  @fs.write_text(path, body, create_mode=@fs.CreateOrTruncate)
  let sz = @fs.file_size(path)
  let tail = read_tail_lines(path, sz, 2)
  assert_eq(tail.length(), 2)
  assert_eq(tail[0], "marker-one")
  assert_eq(tail[1], "marker-two")
  @fs.remove(dir, recursive=true, allow_missing=true)
}
