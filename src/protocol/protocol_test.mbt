///|
test "path helpers build expected paths" {
  let home = "/tmp/moond-test"
  assert_eq(@protocol.logs_dir(home), "/tmp/moond-test/logs")
  assert_eq(@protocol.daemon_pid_file(home), "/tmp/moond-test/daemon.pid")
  assert_eq(@protocol.daemon_log_file(home), "/tmp/moond-test/daemon.log")
  assert_eq(@protocol.daemon_token_file(home), "/tmp/moond-test/token")
  assert_eq(@protocol.state_file(home), "/tmp/moond-test/state.json")
  assert_eq(
    @protocol.out_log_path(home, "api", 0),
    "/tmp/moond-test/logs/api-0.out.log",
  )
  assert_eq(
    @protocol.err_log_path(home, "api", 2),
    "/tmp/moond-test/logs/api-2.err.log",
  )
  assert_eq(@protocol.daemon_base_url(19876), "http://127.0.0.1:19876")
}

///|
test "generate_token produces unique 48-char hex tokens" {
  let t1 = @protocol.generate_token()
  let t2 = @protocol.generate_token()
  assert_eq(t1.length(), 48)
  assert_eq(t2.length(), 48)
  assert_not_eq(t1, t2)
}

///|
test "request structs round-trip through JSON parsers" {
  let env : Map[String, String] = Map([])
  env["PORT"] = "8080"
  let start_req : @protocol.StartRequest = {
    name: "api",
    cmd: "/usr/bin/env",
    args: ["-v"],
    cwd: "/srv/api",
    env,
    instances: 3,
    max_restarts: 10,
    restart_delay_ms: 500,
    min_uptime_ms: 5000L,
    max_log_bytes: 1024L,
    watch: ["src"],
    ignore_watch: ["logs"],
    watch_delay_ms: 250,
    kill_timeout_ms: 5000,
    max_memory_bytes: 536_870_912L,
    cron_restart: "0 4 * * *",
    health_url: "http://127.0.0.1:8080/health",
    health_tcp: "",
    health_interval_ms: 3000,
    health_retries: 2,
    log_retain: 5,
    merge_logs: true,
    log_time: true,
    log_compress: true,
    proxy_port: 8080,
    proxy_base_port: 18080,
    proxy_max_conns: 100,
    proxy_idle_ms: 30_000,
    drain_timeout_ms: 4000,
    wait_ready: true,
    webhook_url: "http://127.0.0.1:9000/hook",
    alert_cmd: "echo alert",
  }
  let start_bytes = @utf8.encode(@json.ToJson::to_json(start_req).stringify())
  let decoded_start = @protocol.parse_start_request(start_bytes)
  assert_eq(decoded_start.name, "api")
  assert_eq(decoded_start.cmd, "/usr/bin/env")
  assert_eq(decoded_start.args.length(), 1)
  assert_eq(decoded_start.args[0], "-v")
  assert_eq(decoded_start.cwd, "/srv/api")
  assert_eq(decoded_start.env.get("PORT"), Some("8080"))
  assert_eq(decoded_start.instances, 3)
  assert_eq(decoded_start.max_restarts, 10)
  assert_eq(decoded_start.restart_delay_ms, 500)
  assert_eq(decoded_start.min_uptime_ms, 5000L)
  assert_eq(decoded_start.max_log_bytes, 1024L)
  assert_eq(decoded_start.watch.length(), 1)
  assert_eq(decoded_start.watch[0], "src")
  assert_eq(decoded_start.ignore_watch.length(), 1)
  assert_eq(decoded_start.watch_delay_ms, 250)

  let name_req : @protocol.NameRequest = { name: "worker", }
  let decoded_name = @protocol.parse_name_request(
    @utf8.encode(@json.ToJson::to_json(name_req).stringify()),
  )
  assert_eq(decoded_name.name, "worker")

  let flush_req : @protocol.FlushRequest = { name: "", }
  let decoded_flush = @protocol.parse_flush_request(
    @utf8.encode(@json.ToJson::to_json(flush_req).stringify()),
  )
  assert_eq(decoded_flush.name, "")

  let scale_req : @protocol.ScaleRequest = { name: "api", instances: 4, }
  let decoded_scale = @protocol.parse_scale_request(
    @utf8.encode(@json.ToJson::to_json(scale_req).stringify()),
  )
  assert_eq(decoded_scale.name, "api")
  assert_eq(decoded_scale.instances, 4)

  let reload_req : @protocol.ReloadRequest = { name: "api", wait_ms: 750, }
  let decoded_reload = @protocol.parse_reload_request(
    @utf8.encode(@json.ToJson::to_json(reload_req).stringify()),
  )
  assert_eq(decoded_reload.name, "api")
  assert_eq(decoded_reload.wait_ms, 750)
}

///|
test "parse_config_json parses object with apps and applies defaults" {
  let cfg =
    #|{
    #|  "apps": [
    #|    {
    #|      "name": "web",
    #|      "cmd": "./web.exe",
    #|      "args": ["--port", "3000"],
    #|      "cwd": "/app/web",
    #|      "env": { "NODE_ENV": "prod", "DEBUG": "0" },
    #|      "instances": 2,
    #|      "max_restarts": 8,
    #|      "restart_delay_ms": 250,
    #|      "min_uptime_ms": 4000,
    #|      "max_log_bytes": 2048
    #|    },
    #|    {
    #|      "cmd": "./worker.exe"
    #|    }
    #|  ]
    #|}
  let reqs = @protocol.parse_config_json(cfg, "/default/dir")
  assert_eq(reqs.length(), 2)

  let web = reqs[0]
  assert_eq(web.name, "web")
  assert_eq(web.cmd, "./web.exe")
  assert_eq(web.args.length(), 2)
  assert_eq(web.cwd, "/app/web")
  assert_eq(web.env.get("NODE_ENV"), Some("prod"))
  assert_eq(web.env.get("DEBUG"), Some("0"))
  assert_eq(web.instances, 2)
  assert_eq(web.max_restarts, 8)
  assert_eq(web.restart_delay_ms, 250)
  assert_eq(web.min_uptime_ms, 4000L)
  assert_eq(web.max_log_bytes, 2048L)

  let worker = reqs[1]
  assert_eq(worker.name, "worker.exe")
  assert_eq(worker.cwd, "/default/dir")
  assert_eq(worker.instances, 1)
  assert_eq(worker.max_restarts, @protocol.DEFAULT_MAX_RESTARTS)
  assert_eq(worker.restart_delay_ms, @protocol.DEFAULT_RESTART_DELAY_MS)
  assert_eq(worker.min_uptime_ms, @protocol.DEFAULT_MIN_UPTIME_MS)
  assert_eq(worker.max_log_bytes, @protocol.DEFAULT_MAX_LOG_BYTES)
}

///|
test "parse_config_json accepts top-level array" {
  let cfg =
    #|[{"name": "solo", "cmd": "/bin/true", "instances": 1}]
  let reqs = @protocol.parse_config_json(cfg, ".")
  assert_eq(reqs.length(), 1)
  assert_eq(reqs[0].name, "solo")
}

///|
test "parse_config_json rejects malformed or incomplete configs" {
  let bad_cases = [
    "{}", "{\"apps\": \"not-an-array\"}", "{\"apps\": [{\"name\": \"nocmd\"}]}",
    "{\"apps\": [123]}", "not valid json", "42",
  ]
  for raw in bad_cases {
    let failed = try {
      ignore(@protocol.parse_config_json(raw, "."))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
}

///|
test "parse_config_json allows empty apps array and rejects non-string env/args" {
  let empty_reqs = @protocol.parse_config_json("{\"apps\": []}", ".")
  assert_eq(empty_reqs.length(), 0)

  let bad_cases = [
    (
      "{\"apps\":[{\"name\":\"mixed\",\"cmd\":\"/bin/echo\",\"args\":[\"ok\",123]}]}",
      "args",
    ),
    (
      "{\"apps\":[{\"name\":\"mixed\",\"cmd\":\"/bin/echo\",\"env\":{\"STR\":\"yes\",\"NUM\":42}}]}",
      "env.NUM",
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
test "request parsers fail on malformed json" {
  let bad = @utf8.encode("{not-json")
  let failed_start = try {
    ignore(@protocol.parse_start_request(bad))
    false
  } catch {
    _ => true
  }
  assert_true(failed_start)

  let failed_scale = try {
    ignore(@protocol.parse_scale_request(@utf8.encode("{\"name\":\"a\"}")))
    false
  } catch {
    _ => true
  }
  assert_true(failed_scale)
}

///|
test "parse_config_json supports watch forms and env_profile overrides" {
  let cfg =
    #|{
    #|  "apps": [
    #|    {
    #|      "name": "a",
    #|      "cmd": "./a.exe",
    #|      "cwd": "/srv/a",
    #|      "env": { "MODE": "dev", "COMMON": "1" },
    #|      "env_production": { "MODE": "prod", "EXTRA": "yes" },
    #|      "watch": true,
    #|      "ignore_watch": ["tmp"],
    #|      "watch_delay_ms": 200
    #|    },
    #|    {
    #|      "name": "b",
    #|      "cmd": "./b.exe",
    #|      "watch": ["src", "config.json"]
    #|    }
    #|  ]
    #|}
  let reqs = @protocol.parse_config_json(cfg, ".", env_profile="production")
  assert_eq(reqs.length(), 2)
  assert_eq(reqs[0].env.get("MODE"), Some("prod"))
  assert_eq(reqs[0].env.get("COMMON"), Some("1"))
  assert_eq(reqs[0].env.get("EXTRA"), Some("yes"))
  assert_eq(reqs[0].watch.length(), 1)
  assert_eq(reqs[0].watch[0], "/srv/a")
  assert_eq(reqs[0].ignore_watch.length(), 1)
  assert_eq(reqs[0].watch_delay_ms, 200)
  assert_eq(reqs[1].watch.length(), 2)
  assert_eq(reqs[1].watch[0], "src")
  assert_eq(reqs[1].watch[1], "config.json")
}

///|
test "parse_memory_bytes handles K/M/G suffixes and invalid values" {
  assert_eq(@protocol.parse_memory_bytes("1024"), Some(1024L))
  assert_eq(@protocol.parse_memory_bytes("512K"), Some(512L * 1024L))
  assert_eq(@protocol.parse_memory_bytes("256kb"), Some(256L * 1024L))
  assert_eq(@protocol.parse_memory_bytes("128M"), Some(128L * 1024L * 1024L))
  assert_eq(@protocol.parse_memory_bytes("64MB"), Some(64L * 1024L * 1024L))
  assert_eq(
    @protocol.parse_memory_bytes("2G"),
    Some(2L * 1024L * 1024L * 1024L),
  )
  assert_eq(@protocol.parse_memory_bytes("0M"), Some(0L))
  assert_eq(@protocol.parse_memory_bytes("-5M"), None)
  assert_eq(@protocol.parse_memory_bytes("abc"), None)
}

///|
test "parse_target splits optional instance id" {
  assert_eq(@protocol.parse_target("api"), ("api", None))
  assert_eq(@protocol.parse_target("all"), ("all", None))
  assert_eq(@protocol.parse_target("api:0"), ("api", Some(0)))
  assert_eq(@protocol.parse_target("my:svc:2"), ("my:svc", Some(2)))
  assert_eq(@protocol.parse_target("api:bad"), ("api:bad", None))
}

///|
test "cron_matches evaluates 5-field expressions accurately" {
  assert_true(@protocol.cron_matches("* * * * *", 17, 9, 4, 12, 5))
  assert_true(@protocol.cron_matches("*/15 0-12 1,4,15 * 5", 30, 9, 4, 12, 5))
  assert_false(@protocol.cron_matches("*/15 0-12 1,4,15 * 5", 31, 9, 4, 12, 5))
  // Sunday matches both 0 and 7
  assert_true(@protocol.cron_matches("0 3 * * 7", 0, 3, 1, 1, 0))
  assert_true(@protocol.cron_matches("0 3 * * 0", 0, 3, 1, 1, 0))
  // Malformed expressions return false
  assert_false(@protocol.cron_matches("* * *", 0, 0, 1, 1, 0))
}

///|
test "validate_app_name rejects empty, reserved, and path traversal names" {
  assert_eq(@protocol.validate_app_name("my-app_1.0"), None)
  assert_eq(@protocol.validate_app_name("api"), None)
  assert_true(@protocol.validate_app_name("") is Some(_))
  assert_true(@protocol.validate_app_name("all") is Some(_))
  assert_true(@protocol.validate_app_name(".") is Some(_))
  assert_true(@protocol.validate_app_name("..") is Some(_))
  assert_true(@protocol.validate_app_name("../escape") is Some(_))
  assert_true(@protocol.validate_app_name("a/b") is Some(_))
  assert_true(@protocol.validate_app_name("api:0") is Some(_))
}

///|
test "constant_time_eq compares strings accurately" {
  assert_true(@protocol.constant_time_eq("Bearer abc123", "Bearer abc123"))
  assert_false(@protocol.constant_time_eq("Bearer abc123", "Bearer abc124"))
  assert_false(@protocol.constant_time_eq("Bearer abc", "Bearer abc123"))
  assert_true(@protocol.constant_time_eq("", ""))
}

///|
test "parse_start_request rejects json missing required fields" {
  let incomplete = @utf8.encode("{\"name\":\"api\"}")
  let failed = try {
    ignore(@protocol.parse_start_request(incomplete))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  // Valid minimal serialization of a full struct parses fine
  let req = @protocol.parse_config_json("[{\"cmd\":\"/bin/true\"}]", ".")[0]
  let encoded = @utf8.encode(@json.ToJson::to_json(req).stringify())
  let decoded = @protocol.parse_start_request(encoded)
  assert_eq(decoded.cmd, "/bin/true")
}

///|
test "parse_memory_bytes handles whitespace, B suffix, and malformed input" {
  assert_eq(@protocol.parse_memory_bytes(" 512M "), Some(512L * 1024L * 1024L))
  assert_eq(@protocol.parse_memory_bytes("512 M"), Some(512L * 1024L * 1024L))
  assert_eq(@protocol.parse_memory_bytes("1024B"), Some(1024L))
  assert_eq(@protocol.parse_memory_bytes("100b"), Some(100L))
  assert_eq(
    @protocol.parse_memory_bytes("3g"),
    Some(3L * 1024L * 1024L * 1024L),
  )
  assert_eq(@protocol.parse_memory_bytes("1k"), Some(1024L))
  assert_eq(@protocol.parse_memory_bytes(""), None)
  assert_eq(@protocol.parse_memory_bytes("   "), None)
  assert_eq(@protocol.parse_memory_bytes("M"), None)
  assert_eq(@protocol.parse_memory_bytes("1.5G"), None)
  assert_eq(@protocol.parse_memory_bytes("10MBextra"), None)
  assert_eq(@protocol.parse_memory_bytes("-1"), None)
  assert_eq(@protocol.parse_memory_bytes("0"), Some(0L))
  assert_eq(@protocol.parse_memory_bytes("0B"), Some(0L))
}

///|
test "parse_target rejects empty id, empty name, and negative id" {
  assert_eq(@protocol.parse_target("api:"), ("api:", None))
  assert_eq(@protocol.parse_target(":0"), (":0", None))
  assert_eq(@protocol.parse_target("api:-1"), ("api:-1", None))
  assert_eq(@protocol.parse_target("api:007"), ("api", Some(7)))
  assert_eq(@protocol.parse_target(""), ("", None))
  assert_eq(@protocol.parse_target("api:1x"), ("api:1x", None))
}

///|
test "cron_matches handles lists, stepped ranges, and malformed fields" {
  assert_true(@protocol.cron_matches("0,30 9-17 * * 1-5", 30, 10, 15, 6, 3))
  assert_false(@protocol.cron_matches("0,30 9-17 * * 1-5", 15, 10, 15, 6, 3))
  assert_false(@protocol.cron_matches("0,30 9-17 * * 1-5", 30, 8, 15, 6, 3))
  // Step within an explicit range
  assert_true(@protocol.cron_matches("0-30/10 * * * *", 20, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("0-30/10 * * * *", 25, 0, 1, 1, 0))
  // Zero or negative step never matches
  assert_false(@protocol.cron_matches("*/0 * * * *", 0, 0, 1, 1, 0))
  // Extra whitespace between fields is tolerated
  assert_true(@protocol.cron_matches("  *   *  * * *  ", 5, 5, 5, 5, 5))
  // Wrong field counts are rejected
  assert_false(@protocol.cron_matches("* * * * * *", 0, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("", 0, 0, 1, 1, 0))
  // Non-numeric exact values never match
  assert_false(@protocol.cron_matches("a * * * *", 0, 0, 1, 1, 0))
  // Exact single-value fields
  assert_true(@protocol.cron_matches("5 * * * *", 5, 0, 1, 1, 0))
  assert_false(@protocol.cron_matches("5 * * * *", 6, 0, 1, 1, 0))
  // dow=5 does not match Sunday fallback
  assert_false(@protocol.cron_matches("0 3 * * 5", 0, 3, 1, 1, 0))
}

///|
test "validate_app_name accepts boundary charset and rejects unicode/space" {
  assert_eq(@protocol.validate_app_name("a"), None)
  assert_eq(@protocol.validate_app_name("A-Z_a-z.0-9"), None)
  assert_true(@protocol.validate_app_name("my app") is Some(_))
  assert_true(@protocol.validate_app_name("应用") is Some(_))
  assert_true(@protocol.validate_app_name("tab\tname") is Some(_))
  assert_true(@protocol.validate_app_name("new\nline") is Some(_))
}

///|
test "generate_token produces hex-only lowercase characters" {
  let t = @protocol.generate_token()
  assert_eq(t.length(), 48)
  for i = 0; i < t.length(); i = i + 1 {
    let ch = t[i].to_int()
    let is_hex = (ch >= '0'.to_int() && ch <= '9'.to_int()) ||
      (ch >= 'a'.to_int() && ch <= 'f'.to_int())
    assert_true(is_hex)
  }
}

///|
test "socket and merged log path helpers build expected paths" {
  assert_eq(@protocol.socket_file("/h"), "/h/moond.sock")
  assert_eq(@protocol.merged_out_log_path("/h", "api"), "/h/logs/api.out.log")
  assert_eq(@protocol.merged_err_log_path("/h", "api"), "/h/logs/api.err.log")
}

///|
test "parse_ready_request round-trips and rejects missing fields" {
  let req : @protocol.ReadyRequest = { name: "api", id: 2, }
  let decoded = @protocol.parse_ready_request(
    @utf8.encode(@json.ToJson::to_json(req).stringify()),
  )
  assert_eq(decoded.name, "api")
  assert_eq(decoded.id, 2)
  let failed = try {
    ignore(@protocol.parse_ready_request(@utf8.encode("{\"name\":\"a\"}")))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "parse_config_json parses memory strings, numbers, and fallback keys" {
  let cfg =
    #|{
    #|  "apps": [
    #|    { "name": "strmem", "cmd": "/bin/true", "max_memory_restart": "512M" },
    #|    { "name": "nummem", "cmd": "/bin/true", "max_memory_restart": 268435456 },
    #|    { "name": "fallback", "cmd": "/bin/true", "max_memory_bytes": "1G" },
    #|    { "name": "zero", "cmd": "/bin/true", "max_memory_restart": 0, "max_memory_bytes": 1024 }
    #|  ]
    #|}
  let reqs = @protocol.parse_config_json(cfg, ".")
  assert_eq(reqs[0].max_memory_bytes, 512L * 1024L * 1024L)
  assert_eq(reqs[1].max_memory_bytes, 268435456L)
  assert_eq(reqs[2].max_memory_bytes, 1024L * 1024L * 1024L)
  // Explicit zero max_memory_restart disables max_memory_bytes.
  assert_eq(reqs[3].max_memory_bytes, 0L)
}

///|
test "parse_config_json parses proxy, health, log, and alert fields" {
  let cfg =
    #|{
    #|  "apps": [
    #|    {
    #|      "name": "full",
    #|      "cmd": "/bin/true",
    #|      "cron_restart": "0 4 * * *",
    #|      "health_url": "http://127.0.0.1/health",
    #|      "health_tcp": "127.0.0.1:9000",
    #|      "health_interval_ms": 2000,
    #|      "health_retries": 5,
    #|      "log_retain": 7,
    #|      "merge_logs": true,
    #|      "time": true,
    #|      "log_compress": true,
    #|      "proxy_port": 8080,
    #|      "proxy_base_port": 18080,
    #|      "proxy_max_conns": 512,
    #|      "proxy_idle_ms": 30000,
    #|      "drain_timeout_ms": 8000,
    #|      "wait_ready": true,
    #|      "webhook_url": "http://hook",
    #|      "alert_cmd": "echo hi",
    #|      "kill_timeout_ms": 4500
    #|    }
    #|  ]
    #|}
  let req = @protocol.parse_config_json(cfg, ".")[0]
  assert_eq(req.cron_restart, "0 4 * * *")
  assert_eq(req.health_url, "http://127.0.0.1/health")
  assert_eq(req.health_tcp, "127.0.0.1:9000")
  assert_eq(req.health_interval_ms, 2000)
  assert_eq(req.health_retries, 5)
  assert_eq(req.log_retain, 7)
  assert_true(req.merge_logs)
  assert_true(req.log_time)
  assert_true(req.log_compress)
  assert_eq(req.proxy_port, 8080)
  assert_eq(req.proxy_base_port, 18080)
  assert_eq(req.proxy_max_conns, 512)
  assert_eq(req.proxy_idle_ms, 30000)
  assert_eq(req.drain_timeout_ms, 8000)
  assert_true(req.wait_ready)
  assert_eq(req.webhook_url, "http://hook")
  assert_eq(req.alert_cmd, "echo hi")
  assert_eq(req.kill_timeout_ms, 4500)
}

///|
test "parse_config_json ignores non-matching env_profile overrides" {
  let cfg =
    #|{
    #|  "apps": [
    #|    {
    #|      "name": "a",
    #|      "cmd": "/bin/true",
    #|      "env": { "MODE": "dev" },
    #|      "env_production": { "MODE": "prod" }
    #|    }
    #|  ]
    #|}
  let no_profile = @protocol.parse_config_json(cfg, ".")
  assert_eq(no_profile[0].env.get("MODE"), Some("dev"))
  let other_profile = @protocol.parse_config_json(
    cfg,
    ".",
    env_profile="staging",
  )
  assert_eq(other_profile[0].env.get("MODE"), Some("dev"))
}

///|
test "parse_config_json defaults optional sections to empty values" {
  let cfg =
    #|[{"name": "bare", "cmd": "/bin/true"}]
  let req = @protocol.parse_config_json(cfg, ".")[0]
  assert_eq(req.args.length(), 0)
  assert_eq(req.watch.length(), 0)
  assert_eq(req.ignore_watch.length(), 0)
  assert_eq(req.cron_restart, "")
  assert_eq(req.health_url, "")
  assert_eq(req.max_memory_bytes, 0L)
  assert_eq(req.proxy_port, 0)
  assert_false(req.merge_logs)
  assert_false(req.wait_ready)
  assert_false(req.log_compress)
  assert_eq(req.kill_timeout_ms, @protocol.DEFAULT_KILL_TIMEOUT_MS)
  assert_eq(req.log_retain, @protocol.DEFAULT_LOG_RETAIN)
  assert_eq(req.proxy_idle_ms, @protocol.DEFAULT_PROXY_IDLE_MS)
  assert_eq(req.drain_timeout_ms, @protocol.DEFAULT_DRAIN_TIMEOUT_MS)
}

///|
test "app info and api response structs round-trip through JSON" {
  let inst : @protocol.InstanceInfo = {
    id: 1,
    pid: 4321,
    status: "online",
    restarts: 3,
    started_at: 1_700_000_000_000L,
    exit_code: 0,
    rss_bytes: 2048L,
    cpu_ms: 1500L,
    cpu_tenths: 25,
    health_status: "healthy",
    active_conns: 4,
    ready: true,
    out_log: "/x.out",
    err_log: "/x.err",
  }
  let json = @json.ToJson::to_json(inst)
  let decoded : @protocol.InstanceInfo = @json.from_json(json)
  assert_eq(decoded.id, 1)
  assert_eq(decoded.pid, 4321)
  assert_eq(decoded.status, "online")
  assert_eq(decoded.restarts, 3)
  assert_eq(decoded.started_at, 1_700_000_000_000L)
  assert_eq(decoded.rss_bytes, 2048L)
  assert_eq(decoded.cpu_tenths, 25)
  assert_eq(decoded.health_status, "healthy")
  assert_eq(decoded.active_conns, 4)
  assert_true(decoded.ready)
  assert_eq(decoded.out_log, "/x.out")

  let api : @protocol.ApiResponse = { ok: true, message: "done", }
  let decoded_api : @protocol.ApiResponse = @json.from_json(
    @json.ToJson::to_json(api),
  )
  assert_true(decoded_api.ok)
  assert_eq(decoded_api.message, "done")
}

///|
test "parse_apply_request accepts both wrapped ApplyRequest and legacy StartRequest" {
  let base_cfg =
    #|[{"name": "svc", "cmd": "/bin/true"}]
  let start_req = @protocol.parse_config_json(base_cfg, ".")[0]
  let wrapped : @protocol.ApplyRequest = { app: start_req, wait_ms: 1500, }
  let parsed_wrapped = @protocol.parse_apply_request(
    @utf8.encode(@json.ToJson::to_json(wrapped).stringify()),
  )
  assert_eq(parsed_wrapped.app.name, "svc")
  assert_eq(parsed_wrapped.wait_ms, 1500)

  let parsed_legacy = @protocol.parse_apply_request(
    @utf8.encode(@json.ToJson::to_json(start_req).stringify()),
  )
  assert_eq(parsed_legacy.app.name, "svc")
  assert_eq(parsed_legacy.wait_ms, 300)
}
