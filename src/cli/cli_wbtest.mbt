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
