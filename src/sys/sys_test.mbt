///|
test "getpid returns positive pid and current process is alive" {
  let pid = @sys.getpid()
  assert_true(pid > 0)
  assert_true(@sys.is_alive(pid))
}

///|
test "is_alive returns false for invalid or non-existent pids" {
  assert_false(@sys.is_alive(0))
  assert_false(@sys.is_alive(-1))
  assert_false(@sys.is_alive(-9999))
  assert_false(@sys.is_alive(2_000_000_000))
}

///|
test "process_rss_bytes returns positive memory for self and 0 for invalid pid" {
  let pid = @sys.getpid()
  let rss = @sys.process_rss_bytes(pid)
  assert_true(rss > 0L)
  assert_eq(@sys.process_rss_bytes(0), 0L)
  assert_eq(@sys.process_rss_bytes(-1), 0L)
}

///|
test "process_cpu_ms returns non-negative for self and 0 for invalid pid" {
  let pid = @sys.getpid()
  let cpu = @sys.process_cpu_ms(pid)
  assert_true(cpu >= 0L)
  assert_eq(@sys.process_cpu_ms(0), 0L)
  assert_eq(@sys.process_cpu_ms(-1), 0L)
}

///|
test "platform_name returns recognized os name" {
  let name = @sys.platform_name()
  assert_true(
    name == "macos" || name == "linux" || name == "windows" || name == "unix",
  )
}

///|
test "local_time_part, local_time, and local_timestamp return valid local time" {
  let year = @sys.local_time_part(0)
  let month = @sys.local_time_part(1)
  let day = @sys.local_time_part(2)
  assert_true(year >= 2020)
  assert_true(month >= 1 && month <= 12)
  assert_true(day >= 1 && day <= 31)
  let t = @sys.local_time()
  assert_true(t.year >= 2020)
  assert_true(t.month >= 1 && t.month <= 12)
  assert_true(t.day >= 1 && t.day <= 31)
  assert_true(t.hour >= 0 && t.hour <= 23)
  assert_true(t.minute >= 0 && t.minute <= 59)
  assert_true(t.second >= 0 && t.second <= 59)
  assert_true(t.dow >= 0 && t.dow <= 6)
  let ts = @sys.local_timestamp()
  assert_eq(ts.length(), 19)
}

///|
test "watch_poll handles empty paths and monitors current directory" {
  assert_eq(@sys.watch_poll([]), -1)
  let rc = @sys.watch_poll(["."])
  assert_true(rc == 1 || rc == 0 || rc == -1)
}

///|
test "local_timestamp renders strict YYYY-MM-DD HH:MM:SS layout" {
  let ts = @sys.local_timestamp()
  assert_eq(ts.length(), 19)
  assert_eq(ts[4].to_int(), '-'.to_int())
  assert_eq(ts[7].to_int(), '-'.to_int())
  assert_eq(ts[10].to_int(), ' '.to_int())
  assert_eq(ts[13].to_int(), ':'.to_int())
  assert_eq(ts[16].to_int(), ':'.to_int())
  let digits = [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18]
  for i in digits {
    let ch = ts[i].to_int()
    assert_true(ch >= '0'.to_int() && ch <= '9'.to_int())
  }
}

///|
test "local_time atomic snapshot agrees with per-part queries" {
  let t = @sys.local_time()
  assert_eq(t.year, @sys.local_time_part(0))
  assert_eq(t.month, @sys.local_time_part(1))
  assert_eq(t.day, @sys.local_time_part(2))
  // Minute-level parts agree unless the minute ticks over mid-test,
  // so allow a one-minute drift window.
  let part_minute = @sys.local_time_part(4)
  let drift = t.minute - part_minute
  assert_true(drift >= -1 && drift <= 1)
}

///|
test "kill returns error for non-existent pid and signal constants are stable" {
  assert_eq(@sys.kill(2_000_000_000, 0), -1)
  assert_eq(@sys.SIGTERM, 15)
  assert_eq(@sys.SIGKILL, 9)
  assert_eq(@sys.SIGHUP, 1)
  // kill_group on a dead pid must fail rather than crash
  assert_eq(@sys.kill_group(2_000_000_000, 15), -1)
}

///|
test "process metrics are consistent across repeated queries" {
  let pid = @sys.getpid()
  let rss1 = @sys.process_rss_bytes(pid)
  let rss2 = @sys.process_rss_bytes(pid)
  assert_true(rss1 > 0L && rss2 > 0L)
  // RSS is quantized to pages, so two quick samples should be close
  let diff = if rss1 > rss2 { rss1 - rss2 } else { rss2 - rss1 }
  assert_true(diff < 64L * 1024L * 1024L)
  let cpu1 = @sys.process_cpu_ms(pid)
  let cpu2 = @sys.process_cpu_ms(pid)
  // CPU time is monotonic non-decreasing
  assert_true(cpu2 >= cpu1)
}
