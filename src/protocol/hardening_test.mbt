///|
fn hardening_base_request() -> @protocol.StartRequest raise {
  @protocol.parse_config_json(
    "[{\"name\":\"api\",\"cmd\":\"/bin/true\"}]", "/srv/config",
  )[0]
}

///|
fn config_with_raw_value(field : String, value : String) -> String {
  "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"" +
  field +
  "\":" +
  value +
  "}]}"
}

///|
fn config_parse_error(field : String, value : String) -> String {
  try {
    ignore(
      @protocol.parse_config_json(config_with_raw_value(field, value), "."),
    )
    ""
  } catch {
    error => "\{error}"
  }
}

///|
test "command basenames use platform-specific separators" {
  assert_eq(
    @protocol.command_basename_for("/usr/local/bin/worker", windows=false),
    "worker",
  )
  assert_eq(@protocol.command_basename_for("app.exe", windows=false), "app.exe")
  assert_eq(
    @protocol.command_basename_for("C:\\Tools\\worker.exe", windows=true),
    "worker.exe",
  )
  assert_eq(
    @protocol.command_basename_for("C:worker.exe", windows=true),
    "worker.exe",
  )
  assert_eq(
    @protocol.command_basename_for("\\\\server\\share\\worker", windows=true),
    "worker",
  )
  assert_eq(@protocol.command_basename_for("C:\\", windows=true), "app")
  assert_eq(@protocol.command_basename_for("/usr/bin/", windows=false), "bin")
  assert_eq(
    @protocol.command_basename_for("dir\\worker.exe", windows=false),
    "dir\\worker.exe",
  )
}

///|
test "unix path helpers treat backslash as a filename character" {
  assert_false(@protocol.is_absolute_path_for("\\srv\\config", windows=false))
  assert_false(@protocol.is_absolute_path_for("C:\\srv", windows=false))
  assert_false(@protocol.is_absolute_path_for("C:/srv", windows=false))
  assert_eq(
    @protocol.normalize_path_for("dir\\..\\file", windows=false),
    "dir\\..\\file",
  )
  assert_eq(
    @protocol.resolve_cwd_for("/srv/configs", "..\\worker", windows=false),
    "/srv/configs/..\\worker",
  )
  assert_eq(
    @protocol.config_dirname_for("configs\\moond.json", windows=false),
    ".",
  )
}

///|
test "windows path helpers normalize slash styles and preserve UNC roots" {
  assert_true(@protocol.is_absolute_path_for("C:\\srv", windows=true))
  assert_true(@protocol.is_absolute_path_for("C:/srv", windows=true))
  assert_true(@protocol.is_absolute_path_for("\\\\server\\share", windows=true))
  assert_true(@protocol.is_absolute_path_for("//server/share", windows=true))
  assert_eq(
    @protocol.normalize_path_for("C:/srv/configs/../worker/./src", windows=true),
    "C:\\srv\\worker\\src",
  )
  assert_eq(
    @protocol.normalize_path_for(
      "\\\\server\\share\\folder\\..\\app",
      windows=true,
    ),
    "\\\\server\\share\\app",
  )
  assert_eq(
    @protocol.normalize_path_for("//server/share/folder/../app", windows=true),
    "\\\\server\\share\\app",
  )
  assert_eq(
    @protocol.normalize_path_for("\\\\server\\share\\..\\outside", windows=true),
    "\\\\server\\share\\outside",
  )
  assert_eq(
    @protocol.config_dirname_for("\\\\server\\share\\moond.json", windows=true),
    "\\\\server\\share",
  )
  assert_eq(
    @protocol.config_dirname_for("C:/srv/configs/moond.json", windows=true),
    "C:\\srv\\configs",
  )
  assert_eq(
    @protocol.resolve_cwd_for("C:\\srv\\configs", ".", windows=true),
    "C:\\srv\\configs",
  )
}

///|
test "cwd resolution is lexical and works for nonexistent paths" {
  assert_eq(
    @protocol.resolve_cwd_for("/srv/configs", "../worker/./src", windows=false),
    "/srv/worker/src",
  )
  assert_eq(
    @protocol.resolve_cwd_for("/srv/configs", "", windows=false),
    "/srv/configs",
  )
  assert_eq(
    @protocol.resolve_cwd_for("/srv/configs", "/opt/../app", windows=false),
    "/opt/../app",
  )
  assert_eq(@protocol.normalize_path_for("a/../../b", windows=false), "../b")
  assert_eq(
    @protocol.config_dirname_for("/srv/configs/moond.json", windows=false),
    "/srv/configs",
  )
  assert_eq(@protocol.config_dirname_for("moond.json", windows=false), ".")
}

///|
#cfg(platform="windows")
fn config_cwd_fixture() -> (String, String, String) {
  ("C:\\srv\\configs", "C:\\srv\\worker\\src", "C:\\srv\\configs")
}

///|
#cfg(not(platform="windows"))
fn config_cwd_fixture() -> (String, String, String) {
  ("/srv/configs", "/srv/worker/src", "/srv/configs")
}

///|
test "parse_config_json resolves relative cwd against config base" {
  let (base, expected_relative, expected_omitted) = config_cwd_fixture()
  let cfg = "[{\"name\":\"rel\",\"cmd\":\"/bin/true\",\"cwd\":\"../worker/./src\"},{\"name\":\"abs\",\"cmd\":\"/bin/true\",\"cwd\":\"/opt/../app\"},{\"name\":\"omitted\",\"cmd\":\"/bin/true\"}]"
  let reqs = @protocol.parse_config_json(cfg, base)
  assert_eq(reqs[0].cwd, expected_relative)
  assert_eq(reqs[1].cwd, "/opt/../app")
  assert_eq(reqs[2].cwd, expected_omitted)
}

///|
test "parse_config_json rejects duplicate inferred names" {
  let cfg = "[{\"cmd\":\"./worker.exe\"},{\"cmd\":\"worker.exe\"}]"
  let mut failed = false
  let mut message = ""
  ignore(@protocol.parse_config_json(cfg, ".")) catch {
    e => {
      failed = true
      message = "\{e}"
    }
  }
  assert_true(failed)
  assert_true(message.contains("duplicate app name"))
  assert_true(message.contains("worker.exe"))
}

///|
test "parse_config_json reports invalid field types and memory strings" {
  let bad_cases = [
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"instances\":\"2\"}]}",
      "instances",
    ),
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"max_restarts\":1.5}]}",
      "max_restarts",
    ),
    ("{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"cwd\":42}]}", "cwd"),
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"watch\":[1]}]}", "watch",
    ),
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"merge_logs\":\"yes\"}]}",
      "merge_logs",
    ),
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"max_memory_restart\":\"lots\"}]}",
      "max_memory_restart",
    ),
    (
      "{\"apps\":[{\"name\":\"a\",\"cmd\":\"/bin/true\",\"max_memory_restart\":\"9223372036854775807G\"}]}",
      "max_memory_restart",
    ),
  ]
  for pair in bad_cases {
    let mut failed = false
    let mut message = ""
    ignore(@protocol.parse_config_json(pair.0, ".")) catch {
      e => {
        failed = true
        message = "\{e}"
      }
    }
    assert_true(failed)
    assert_true(message.contains(pair.1))
  }
}

///|
test "int64 config numbers preserve exact values and reject overflow" {
  let req = @protocol.parse_config_json(
      config_with_raw_value("max_log_bytes", "9007199254740993"),
      ".",
    )[0]
  assert_eq(req.max_log_bytes, 9007199254740993L)
  let decimal = @protocol.parse_config_json(
      config_with_raw_value("max_log_bytes", "9007199254740993.0"),
      ".",
    )[0]
  assert_eq(decimal.max_log_bytes, 9007199254740993L)
  let exponent = @protocol.parse_config_json(
      config_with_raw_value("max_log_bytes", "9.007199254740993e15"),
      ".",
    )[0]
  assert_eq(exponent.max_log_bytes, 9007199254740993L)
  let maximum = @protocol.parse_config_json(
      config_with_raw_value("max_log_bytes", "9223372036854775807"),
      ".",
    )[0]
  assert_eq(maximum.max_log_bytes, 9223372036854775807L)

  for
    value in [
      "9223372036854775808", "9.223372036854775808e18", "-9223372036854775809", "1.5",
    ] {
    let error = config_parse_error("max_log_bytes", value)
    assert_true(error.contains("max_log_bytes"))
    assert_true(error.contains("integer"))
  }
  let huge_exponent = config_parse_error(
    "max_log_bytes", "1e999999999999999999999",
  )
  assert_true(huge_exponent.length() > 0)

  // Int64 minimum is decoded exactly; request validation then rejects its sign.
  let minimum_error = config_parse_error(
    "min_uptime_ms", "-9223372036854775808",
  )
  assert_true(minimum_error.contains("min_uptime_ms must be >= 0"))
  let below_minimum = config_parse_error(
    "min_uptime_ms", "-9223372036854775809",
  )
  assert_true(below_minimum.contains("must be an integer"))
}

///|
test "int32 config numbers reject fractional and out-of-range values" {
  let maximum = @protocol.parse_config_json(
      config_with_raw_value("max_restarts", "2147483647"),
      ".",
    )[0]
  assert_eq(maximum.max_restarts, 2147483647)
  for value in ["2147483648", "-2147483649", "1.0001"] {
    let error = config_parse_error("max_restarts", value)
    assert_true(error.contains("max_restarts"))
  }
  let integral_decimal = @protocol.parse_config_json(
      config_with_raw_value("max_restarts", "1.5e1"),
      ".",
    )[0]
  assert_eq(integral_decimal.max_restarts, 15)
}

///|
test "zero memory strings and explicit restart precedence align" {
  let cfg =
    #|{"apps":[
    #|  {"name":"zero-number","cmd":"/bin/true","max_memory_restart":0,"max_memory_bytes":1024},
    #|  {"name":"zero-bytes","cmd":"/bin/true","max_memory_restart":"0B","max_memory_bytes":2048},
    #|  {"name":"zero-k","cmd":"/bin/true","max_memory_restart":"0K","max_memory_bytes":4096},
    #|  {"name":"nonzero","cmd":"/bin/true","max_memory_restart":"1M","max_memory_bytes":4096},
    #|  {"name":"absent","cmd":"/bin/true","max_memory_bytes":"1G"}
    #|]}
  let reqs = @protocol.parse_config_json(cfg, ".")
  assert_eq(reqs[0].max_memory_bytes, 0L)
  assert_eq(reqs[1].max_memory_bytes, 0L)
  assert_eq(reqs[2].max_memory_bytes, 0L)
  assert_eq(reqs[3].max_memory_bytes, 1024L * 1024L)
  assert_eq(reqs[4].max_memory_bytes, 1024L * 1024L * 1024L)

  assert_eq(@protocol.parse_memory_bytes("0"), Some(0L))
  assert_eq(@protocol.parse_memory_bytes("0B"), Some(0L))
  assert_eq(@protocol.parse_memory_bytes("0MB"), Some(0L))
  assert_eq(@protocol.parse_memory_bytes("-0"), None)
  let overflow = config_parse_error(
    "max_memory_bytes", "\"9223372036854775807K\"",
  )
  assert_true(overflow.contains("max_memory_bytes"))
  let numeric_overflow = config_parse_error(
    "max_memory_bytes", "9223372036854775808",
  )
  assert_true(numeric_overflow.contains("byte count integer"))
}

///|
test "validate_start_request accepts lower boundaries and valid proxy ranges" {
  let base = hardening_base_request()
  let valid = {
    ..base,
    max_restarts: 0,
    restart_delay_ms: 0,
    min_uptime_ms: 0L,
    max_log_bytes: 0L,
    watch_delay_ms: 0,
    kill_timeout_ms: 0,
    max_memory_bytes: 0L,
    health_interval_ms: 100,
    health_retries: 1,
    log_retain: 1,
    proxy_port: 0,
    proxy_base_port: 0,
    proxy_max_conns: 0,
    proxy_idle_ms: 0,
    drain_timeout_ms: 0,
  }
  assert_eq(@protocol.validate_start_request(valid), None)
  assert_eq(
    @protocol.validate_start_request({
      ..valid,
      instances: 2,
      proxy_port: 8080,
      proxy_base_port: 18080,
    }),
    None,
  )
  assert_eq(
    @protocol.validate_start_request({
      ..valid,
      proxy_port: 65535,
      proxy_base_port: 100,
    }),
    None,
  )
  assert_eq(
    @protocol.validate_start_request({ ..valid, proxy_base_port: 65535, }),
    None,
  )
}

///|
test "validate_start_request rejects numeric ranges and proxy overflow" {
  let base = hardening_base_request()
  let invalid = [
    { ..base, instances: 0, },
    { ..base, max_restarts: -1, },
    { ..base, restart_delay_ms: -1, },
    { ..base, min_uptime_ms: -1L, },
    { ..base, max_log_bytes: -1L, },
    { ..base, watch_delay_ms: -1, },
    { ..base, kill_timeout_ms: -1, },
    { ..base, max_memory_bytes: -1L, },
    { ..base, health_interval_ms: 99, },
    { ..base, health_retries: 0, },
    { ..base, log_retain: 0, },
    { ..base, proxy_port: -1, },
    { ..base, proxy_port: 65536, },
    { ..base, proxy_base_port: -1, },
    { ..base, proxy_base_port: 65536, },
    { ..base, proxy_max_conns: -1, },
    { ..base, proxy_idle_ms: -1, },
    { ..base, drain_timeout_ms: -1, },
    { ..base, proxy_port: 65535, },
    { ..base, instances: 60000, proxy_port: 8080, },
    { ..base, instances: 2, proxy_port: 8080, proxy_base_port: 65535, },
  ]
  for req in invalid {
    assert_true(@protocol.validate_start_request(req) is Some(_))
  }
}

///|
test "validate_cron accepts supported syntax and empty expressions" {
  assert_eq(@protocol.validate_cron(""), None)
  assert_eq(@protocol.validate_cron("   "), None)
  assert_eq(@protocol.validate_cron("* * * * *"), None)
  assert_eq(@protocol.validate_cron("*/15 0-12 1,4,15 1-12 0-7"), None)
  assert_eq(@protocol.validate_cron("0 0 1 1 7"), None)
  assert_eq(@protocol.validate_cron("10-20/3 * * * *"), None)
  assert_eq(@protocol.validate_cron("0,30 9-17 * * 1-5"), None)
}

///|
test "validate_cron rejects malformed and out-of-bound fields" {
  let invalid = [
    "* * *", "* * * * * *", "*/0 * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *",
    "* * 32 * *", "* * * 0 *", "* * * 13 *", "* * * * 8", "5-1 * * * *", "1/2 * * * *",
    "1-5/ * * * *", "1-5/0 * * * *", "a * * * *", "1,,2 * * * *", "* * * * 1-2-3",
    "0x1 * * * *", "-1 * * * *",
  ]
  for expr in invalid {
    assert_true(@protocol.validate_cron(expr) is Some(_))
    assert_false(@protocol.cron_matches(expr, 0, 0, 1, 1, 0))
  }
}

///|
test "cron wildcard steps start at each field lower bound" {
  assert_true(@protocol.cron_matches("*/2 * * * *", 0, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("*/2 * * * *", 1, 0, 1, 1, 0))
  assert_true(@protocol.cron_matches("*/2 * * * *", 2, 0, 1, 1, 0))
  assert_true(@protocol.cron_matches("0 0 */2 * *", 0, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("0 0 */2 * *", 0, 0, 2, 1, 0))
  assert_true(@protocol.cron_matches("0 0 */2 * *", 0, 0, 3, 1, 0))
  assert_true(@protocol.cron_matches("0 0 1 */2 *", 0, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("0 0 1 */2 *", 0, 0, 1, 2, 0))
  assert_true(@protocol.cron_matches("0 0 1 */2 *", 0, 0, 1, 3, 0))
  assert_true(@protocol.cron_matches("0 0 * * */2", 0, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("0 0 * * */2", 0, 0, 1, 1, 1))
  assert_true(@protocol.cron_matches("10-20/3 * * * *", 13, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("10-20/3 * * * *", 11, 0, 1, 1, 0))
}

///|
test "saved state accepts legacy files without instance states" {
  let legacy : @protocol.SavedState = @json.from_json(
    @json.parse("{\"apps\":[]}"),
  )
  assert_eq(legacy.apps.length(), 0)
  match legacy.instance_states {
    None => ()
    Some(_) => assert_true(false)
  }
  let current : @protocol.SavedState = @json.from_json(
    @json.parse(
      "{\"apps\":[],\"instance_states\":{\"api\":[{\"desired_running\":false,\"status\":\"errored\"}]}}",
    ),
  )
  match current.instance_states {
    Some(states) =>
      match states.get("api") {
        Some(instances) => {
          assert_eq(instances.length(), 1)
          assert_false(instances[0].desired_running)
          assert_eq(instances[0].status, "errored")
        }
        None => assert_true(false)
      }
    None => assert_true(false)
  }
}

///|
test "cron day-of-month and day-of-week use OR when both restricted" {
  let expr = "0 0 13 * 5"
  assert_true(@protocol.cron_matches(expr, 0, 0, 13, 6, 3))
  assert_true(@protocol.cron_matches(expr, 0, 0, 12, 6, 5))
  assert_false(@protocol.cron_matches(expr, 0, 0, 12, 6, 3))
  assert_false(@protocol.cron_matches(expr, 1, 0, 13, 6, 3))
  // A wildcard DOM keeps the usual AND behavior with a restricted DOW.
  assert_true(@protocol.cron_matches("0 0 * * 5", 0, 0, 12, 6, 5))
  assert_false(@protocol.cron_matches("0 0 * * 5", 0, 0, 13, 6, 3))
  // Both 0 and 7 denote Sunday.
  assert_true(@protocol.cron_matches("0 0 * * 0", 0, 0, 12, 6, 7))
  assert_true(@protocol.cron_matches("0 0 * * 7", 0, 0, 12, 6, 0))
  // This is syntactically restricted even though its step accepts every day.
  assert_true(@protocol.cron_matches("0 0 */1 * 5", 0, 0, 12, 6, 3))
}
