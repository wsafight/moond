///|
test "compute_backoff_ms handles default base and exponential growth with cap" {
  assert_eq(compute_backoff_ms(0, 1), 500)
  assert_eq(compute_backoff_ms(-100, 1), 500)
  assert_eq(compute_backoff_ms(1000, 0), 1000)
  assert_eq(compute_backoff_ms(1000, 1), 1000)
  assert_eq(compute_backoff_ms(1000, 2), 2000)
  assert_eq(compute_backoff_ms(1000, 3), 4000)
  assert_eq(compute_backoff_ms(1000, 4), 8000)
  assert_eq(compute_backoff_ms(1000, 5), 16000)
  // Capped at 30_000ms
  assert_eq(compute_backoff_ms(1000, 6), 30000)
  assert_eq(compute_backoff_ms(1000, 20), 30000)
  assert_eq(compute_backoff_ms(20000, 2), 30000)
}

///|
fn make_test_inst(id : Int32) -> ManagedInstance {
  {
    id,
    pid: 0,
    process_group_id: 0,
    status: "stopped",
    restarts: 0,
    started_at: 0L,
    exit_code: 0,
    desired_running: false,
    kill_timeout_ms: 3000,
    last_cpu_ms: 0L,
    last_cpu_sample_ms: 0L,
    cpu_tenths: 0,
    health_status: "none",
    draining: false,
    active_conns: 0,
    ready: false,
    out_log: "a.out",
    err_log: "a.err",
    task: None,
  }
}

///|
fn make_test_app(
  name : String,
  env : Map[String, String],
  instances : Array[ManagedInstance],
) -> ManagedApp {
  {
    name,
    removed: false,
    cmd: "/bin/true",
    args: [],
    cwd: ".",
    env,
    max_restarts: 5,
    restart_delay_ms: 100,
    min_uptime_ms: 1000L,
    max_log_bytes: 1024L,
    watch: [],
    ignore_watch: [],
    watch_delay_ms: 500,
    watch_fingerprint: 0UL,
    kill_timeout_ms: 3000,
    max_memory_bytes: 0L,
    cron_restart: "",
    last_cron_key: 0L,
    health_url: "",
    health_tcp: "",
    health_interval_ms: 5000,
    health_retries: 3,
    health_failures: 0,
    last_health_check_ms: 0L,
    log_retain: 3,
    merge_logs: false,
    log_time: false,
    log_compress: false,
    proxy_port: 0,
    proxy_base_port: 0,
    proxy_max_conns: 0,
    proxy_idle_ms: 60_000,
    drain_timeout_ms: 5000,
    wait_ready: false,
    webhook_url: "",
    alert_cmd: "",
    proxy_rr: 0,
    proxy_active_conns: 0,
    proxy_server: None,
    proxy_task: None,
    op_lock: @async.Semaphore(1),
    instances,
  }
}

///|
test "build_instance_env merges user env and injects MOOND vars" {
  let env : Map[String, String] = Map([])
  env["APP_ENV"] = "staging"
  env["MOOND_INSTANCE_ID"] = "999"
  let inst0 = make_test_inst(0)
  let inst1 = make_test_inst(1)
  let app = make_test_app("svc", env, [inst0, inst1])
  let merged = build_instance_env(app, inst1)
  assert_eq(merged.get("APP_ENV"), Some("staging"))
  assert_eq(merged.get("MOOND_APP_NAME"), Some("svc"))
  assert_eq(merged.get("MOOND_INSTANCE_ID"), Some("1"))
  assert_eq(merged.get("MOOND_INSTANCES"), Some("2"))
}

///|
test "ManagedApp::to_start_request preserves all fields" {
  let env : Map[String, String] = Map([])
  env["K"] = "V"
  let inst = make_test_inst(0)
  let app = make_test_app("demo", env, [inst])
  app.kill_timeout_ms = 5000
  app.max_memory_bytes = 1048576L
  app.merge_logs = true
  app.log_time = true
  let req = app.to_start_request()
  assert_eq(req.name, "demo")
  assert_eq(req.instances, 1)
  assert_eq(req.kill_timeout_ms, 5000)
  assert_eq(req.max_memory_bytes, 1048576L)
  assert_true(req.merge_logs)
  assert_true(req.log_time)
  assert_eq(req.env.get("K"), Some("V"))
}

///|
test "resolve_instance_logs handles per-instance and merged logs" {
  assert_eq(
    resolve_instance_logs("/h", "api", 1, false),
    ("/h/logs/api-1.out.log", "/h/logs/api-1.err.log"),
  )
  assert_eq(
    resolve_instance_logs("/h", "api", 1, true),
    ("/h/logs/api.out.log", "/h/logs/api.err.log"),
  )
}

///|
async test "DaemonState rejects invalid start and missing app actions" {
  @async.with_task_group(async fn(group) {
    let state : DaemonState = {
      home: "/tmp/moond-unit-test",
      port: 0,
      token: "test-token",
      apps: Map([]),
      worker_launcher: "",
      shutting_down: false,
      group,
    }
    let base_req : @protocol.StartRequest = {
      name: "",
      cmd: "/bin/true",
      args: [],
      cwd: ".",
      env: Map([]),
      instances: 1,
      max_restarts: 1,
      restart_delay_ms: 100,
      min_uptime_ms: 1000L,
      max_log_bytes: 1024L,
      watch: [],
      ignore_watch: [],
      watch_delay_ms: 500,
      kill_timeout_ms: 3000,
      max_memory_bytes: 0L,
      cron_restart: "",
      health_url: "",
      health_tcp: "",
      health_interval_ms: 5000,
      health_retries: 3,
      log_retain: 3,
      merge_logs: false,
      log_time: false,
      log_compress: false,
      proxy_port: 0,
      proxy_base_port: 0,
      proxy_max_conns: 0,
      proxy_idle_ms: 60_000,
      drain_timeout_ms: 5000,
      wait_ready: false,
      webhook_url: "",
      alert_cmd: "",
    }
    let (ok1, _) = state.start_app(base_req)
    assert_false(ok1)

    let reserved_all : @protocol.StartRequest = { ..base_req, name: "all", }
    let (ok_all, _) = state.start_app(reserved_all)
    assert_false(ok_all)

    let traversal_names = [
      "../evil", "a/b", "a\\b", ".", "..", "api:0", "my app",
    ]
    for bad_name in traversal_names {
      let bad_req : @protocol.StartRequest = { ..base_req, name: bad_name, }
      let (ok_bad, _) = state.start_app(bad_req)
      assert_false(ok_bad)
    }

    let empty_cmd : @protocol.StartRequest = {
      ..base_req,
      name: "bad",
      cmd: "",
    }
    let (ok2, _) = state.start_app(empty_cmd)
    assert_false(ok2)

    let (ok_stop, _) = state.stop_app("missing")
    assert_false(ok_stop)
    let (ok_restart, _) = state.restart_app("missing")
    assert_false(ok_restart)
    let (ok_reload, _) = state.reload_app("missing", 100)
    assert_false(ok_reload)
    let (ok_del, _) = state.delete_app("missing")
    assert_false(ok_del)
    let (ok_scale_bad, _) = state.scale_app("missing", 0)
    assert_false(ok_scale_bad)
    let (ok_scale_miss, _) = state.scale_app("missing", 2)
    assert_false(ok_scale_miss)
    assert_eq(state.list_apps().length(), 0)
  })
}

///|
test "resolve_watch_path and is_ignored_watch_entry behave as expected" {
  assert_eq(resolve_watch_path("/app", "src"), "/app/src")
  assert_eq(resolve_watch_path("/app/", "src"), "/app/src")
  assert_eq(resolve_watch_path("/app", "/etc/conf"), "/etc/conf")
  assert_true(is_ignored_watch_entry(".git", "/app/.git", []))
  assert_true(is_ignored_watch_entry("node_modules", "/app/node_modules", []))
  assert_true(is_ignored_watch_entry("tmp.log", "/app/tmp.log", [".log"]))
  assert_false(
    is_ignored_watch_entry("main.mbt", "/app/src/main.mbt", [".log"]),
  )
}

///|
test "proxy port helpers and env injection work as expected" {
  assert_eq(resolve_proxy_base_port(8080, 0), 8081)
  assert_eq(resolve_proxy_base_port(8080, 18080), 18080)
  let inst0 = make_test_inst(0)
  inst0.status = "online"
  inst0.health_status = "healthy"
  let inst1 = make_test_inst(1)
  inst1.status = "online"
  inst1.health_status = "unhealthy"
  let inst2 = make_test_inst(2)
  inst2.status = "stopped"
  let app = make_test_app("web", Map([]), [inst0, inst1, inst2])
  app.proxy_port = 8080
  app.proxy_base_port = 18080
  let env0 = build_instance_env(app, inst0)
  let env1 = build_instance_env(app, inst1)
  assert_eq(env0.get("PORT"), Some("18080"))
  assert_eq(env0.get("MOOND_WORKER_PORT"), Some("18080"))
  assert_eq(env1.get("PORT"), Some("18081"))
  // Prefer healthy online instances over unhealthy ones
  let targets = collect_proxy_targets(app).map(fn(p) { p.1 })
  assert_eq(targets, [18080])
  // Draining instance is excluded from proxy routing
  inst0.draining = true
  assert_eq(collect_proxy_targets(app).map(fn(p) { p.1 }), [18081])
  inst0.draining = false
  // If all online instances are unhealthy, fallback to all online
  inst0.health_status = "unhealthy"
  assert_eq(collect_proxy_targets(app).map(fn(p) { p.1 }), [18080, 18081])
}

///|
test "format_prometheus_metrics renders standard metrics text" {
  let inst = make_test_inst(0)
  inst.status = "online"
  inst.restarts = 2
  inst.cpu_tenths = 15
  inst.health_status = "healthy"
  inst.active_conns = 3
  let app = make_test_app("api", Map([]), [inst])
  let text = format_prometheus_metrics([app.to_info()])
  assert_true(text.contains("moond_up 1"))
  assert_true(text.contains("moond_apps_total 1"))
  assert_true(text.contains("moond_instance_up{app=\"api\",id=\"0\"} 1"))
  assert_true(
    text.contains("moond_instance_restarts_total{app=\"api\",id=\"0\"} 2"),
  )
  assert_true(
    text.contains("moond_instance_cpu_percent{app=\"api\",id=\"0\"} 1.5"),
  )
  assert_true(
    text.contains("moond_instance_active_connections{app=\"api\",id=\"0\"} 3"),
  )
}

///|
test "format_prometheus_metrics maps health and offline states" {
  let healthy = make_test_inst(0)
  healthy.status = "online"
  healthy.health_status = "healthy"
  let unhealthy = make_test_inst(1)
  unhealthy.status = "online"
  unhealthy.health_status = "unhealthy"
  let nohealth = make_test_inst(2)
  nohealth.status = "stopped"
  let app = make_test_app("svc", Map([]), [healthy, unhealthy, nohealth])
  let text = format_prometheus_metrics([app.to_info()])
  assert_true(text.contains("moond_instance_health{app=\"svc\",id=\"0\"} 1"))
  assert_true(text.contains("moond_instance_health{app=\"svc\",id=\"1\"} 0"))
  assert_true(text.contains("moond_instance_health{app=\"svc\",id=\"2\"} -1"))
  assert_true(text.contains("moond_instance_up{app=\"svc\",id=\"2\"} 0"))
  // Empty app list still emits header metrics
  let empty_text = format_prometheus_metrics([])
  assert_true(empty_text.contains("moond_apps_total 0"))
  assert_false(empty_text.contains("moond_instance_up{"))
}

///|
test "prom_escape escapes backslash, quote, and newline" {
  assert_eq(prom_escape("plain"), "plain")
  assert_eq(prom_escape("a\\b"), "a\\\\b")
  assert_eq(prom_escape("say \"hi\""), "say \\\"hi\\\"")
  assert_eq(prom_escape("line1\nline2"), "line1\\nline2")
  assert_eq(prom_escape(""), "")
}

///|
test "fnv1a hashing is deterministic and input-sensitive" {
  let h1 = fnv1a_update_str(FNV_OFFSET_BASIS, "same-input")
  let h2 = fnv1a_update_str(FNV_OFFSET_BASIS, "same-input")
  let h3 = fnv1a_update_str(FNV_OFFSET_BASIS, "same-inpuT")
  assert_eq(h1, h2)
  assert_true(h1 != h3)
  let u1 = fnv1a_update_u64(FNV_OFFSET_BASIS, 42UL)
  let u2 = fnv1a_update_u64(FNV_OFFSET_BASIS, 43UL)
  assert_true(u1 != u2)
  // A zero byte pattern still produces a non-zero hash
  assert_true(fnv1a_update_u64(FNV_OFFSET_BASIS, 0UL) != FNV_OFFSET_BASIS)
}

///|
test "ManagedInstance::to_info zeroes metrics for non-online instances" {
  let inst = make_test_inst(3)
  inst.status = "stopped"
  inst.cpu_tenths = 42
  let info = inst.to_info()
  assert_eq(info.cpu_tenths, 0)
  assert_eq(info.rss_bytes, 0L)
  assert_eq(info.cpu_ms, 0L)
  assert_eq(info.id, 3)
  assert_eq(info.out_log, "a.out")
  assert_eq(info.err_log, "a.err")
  // Online instances with pid=0 (not yet spawned) also report zero usage
  let online = make_test_inst(0)
  online.status = "online"
  let online_info = online.to_info()
  assert_eq(online_info.rss_bytes, 0L)
  assert_eq(online_info.cpu_ms, 0L)
}

///|
test "ManagedApp::to_info copies config and instance list" {
  let inst = make_test_inst(0)
  let app = make_test_app("demo", Map([]), [inst])
  app.watch = ["src"]
  app.cron_restart = "0 0 * * *"
  let info = app.to_info()
  assert_eq(info.name, "demo")
  assert_eq(info.instances.length(), 1)
  assert_eq(info.watch.length(), 1)
  assert_eq(info.cron_restart, "0 0 * * *")
  assert_eq(info.max_restarts, 5)
}

///|
async test "compute_watch_fingerprint tracks filesystem state changes" {
  let dir = "_build/fptest-\{@sys.getpid()}"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let file = "\{dir}/watched.txt"
  @fs.write_text(file, "v1-content", create_mode=@fs.CreateOrTruncate)
  let fp1 = compute_watch_fingerprint(".", [dir], [])
  let fp1_again = compute_watch_fingerprint(".", [dir], [])
  assert_eq(fp1, fp1_again)
  // Size-changing write must alter the fingerprint
  @fs.write_text(file, "v2-content-longer", create_mode=@fs.CreateOrTruncate)
  let fp2 = compute_watch_fingerprint(".", [dir], [])
  assert_true(fp1 != fp2)
  // Nonexistent paths produce a stable non-zero fingerprint
  let missing1 = compute_watch_fingerprint(".", ["\{dir}/nope"], [])
  let missing2 = compute_watch_fingerprint(".", ["\{dir}/nope"], [])
  assert_eq(missing1, missing2)
  assert_true(missing1 != 0UL)
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
async test "compute_watch_fingerprint respects ignore patterns" {
  let dir = "_build/fpign-\{@sys.getpid()}"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  @fs.write_text("\{dir}/keep.txt", "a", create_mode=@fs.CreateOrTruncate)
  @fs.write_text("\{dir}/skip.log", "x", create_mode=@fs.CreateOrTruncate)
  let fp_before = compute_watch_fingerprint(".", [dir], [".log"])
  // Changing the ignored file must not affect the fingerprint
  @fs.write_text("\{dir}/skip.log", "xxxxxxx", create_mode=@fs.CreateOrTruncate)
  let fp_after = compute_watch_fingerprint(".", [dir], [".log"])
  assert_eq(fp_before, fp_after)
  // Without the ignore pattern the same change is visible
  let fp_all1 = compute_watch_fingerprint(".", [dir], [])
  @fs.write_text(
    "\{dir}/skip.log",
    "yyyyyyyyyyyyy",
    create_mode=@fs.CreateOrTruncate,
  )
  let fp_all2 = compute_watch_fingerprint(".", [dir], [])
  assert_true(fp_all1 != fp_all2)
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
async test "check_health_once passes with no probe and fails on dead endpoints" {
  assert_true(check_health_once("", ""))
  // TCP connect to a port nobody listens on must fail
  assert_false(check_health_once("", "127.0.0.1:1"))
  // HTTP GET to an unroutable endpoint must fail fast instead of hanging
  assert_false(check_health_once("http://127.0.0.1:1/health", ""))
  // URL probe takes precedence over tcp probe
  assert_false(check_health_once("http://127.0.0.1:1/health", "127.0.0.1:1"))
}

///|
async test "check_health_once tcp probe succeeds on a listening socket" {
  let port = 24391
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  let server = @socket.TcpServer::TcpServer(addr, reuse_addr=true)
  defer server.close()
  let ok = check_health_once("", "127.0.0.1:\{port}")
  assert_true(ok)
}

///|
test "instance health targets expand port and id placeholders" {
  let inst = make_test_inst(2)
  let app = make_test_app("health", Map([]), [inst])
  app.proxy_port = 9000
  assert_eq(
    expand_instance_health_target(
      "http://127.0.0.1:{port}/{worker_port}/{instance}/{id}", app, inst,
    ),
    "http://127.0.0.1:9003/9003/2/2",
  )
  assert_false(health_target_has_instance_placeholders(app))
  app.health_tcp = "127.0.0.1:{id}"
  assert_true(health_target_has_instance_placeholders(app))
  assert_true(health_target_uses_instance_port(app) == false)
  app.health_url = "http://127.0.0.1:{worker_port}/health"
  assert_true(health_target_uses_instance_port(app))
}

///|
fn make_test_state(home : String, group : @async.TaskGroup) -> DaemonState {
  {
    home,
    port: 0,
    token: "t",
    apps: Map([]),
    worker_launcher: "",
    shutting_down: false,
    group,
  }
}

///|
async test "lifecycle operations reject an app marked removed while stale" {
  @async.with_task_group(async fn(group) {
    let state = make_test_state("_build/removed-race", group)
    let app = make_test_app("stale", Map([]), [])
    state.apps["stale"] = app
    app.removed = true

    let (stop_ok, _) = state.stop_app("stale")
    let (restart_ok, _) = state.restart_app("stale")
    let (reload_ok, _) = state.reload_app("stale", 100)
    let (scale_ok, _) = state.scale_app("stale", 2)
    let (delete_ok, _) = state.delete_app("stale")
    let req = make_sleep_req("stale", "30", 1)
    let (apply_ok, _) = state.apply_app(req, 100)

    assert_false(stop_ok)
    assert_false(restart_ok)
    assert_false(reload_ok)
    assert_false(scale_ok)
    assert_false(delete_ok)
    assert_false(apply_ok)
    // A stale delete must not have removed the map entry behind the caller's
    // back; the test cleans it up directly because normal delete refuses it.
    assert_true(state.apps.get("stale") is Some(_))
    state.apps.remove("stale")
  })
}

///|
fn sleep_cmd(secs : String) -> (String, Array[String]) {
  if @sys.platform_name() == "windows" {
    // No /bin/sleep on Windows; `ping -n N` waits ~1s per extra count.
    if secs == "0" {
      ("ping.exe", ["-n", "1", "127.0.0.1"])
    } else {
      ("ping.exe", ["-n", "35", "127.0.0.1"])
    }
  } else {
    ("/bin/sleep", [secs])
  }
}

///|
fn fast_exit_cmd() -> (String, Array[String]) {
  if @sys.platform_name() == "windows" {
    ("cmd.exe", ["/c", "exit", "0"])
  } else {
    ("/bin/true", [])
  }
}

///|
fn make_sleep_req(
  name : String,
  secs : String,
  instances : Int32,
) -> @protocol.StartRequest {
  let (cmd, args) = sleep_cmd(secs)
  {
    name,
    cmd,
    args,
    cwd: ".",
    env: Map([]),
    instances,
    max_restarts: 2,
    restart_delay_ms: 50,
    min_uptime_ms: 1000L,
    max_log_bytes: 1024L,
    watch: [],
    ignore_watch: [],
    watch_delay_ms: 100,
    kill_timeout_ms: 500,
    max_memory_bytes: 0L,
    cron_restart: "",
    health_url: "",
    health_tcp: "",
    health_interval_ms: 5000,
    health_retries: 3,
    log_retain: 2,
    merge_logs: false,
    log_time: false,
    log_compress: false,
    proxy_port: 0,
    proxy_base_port: 0,
    proxy_max_conns: 0,
    proxy_idle_ms: 60_000,
    drain_timeout_ms: 1000,
    wait_ready: false,
    webhook_url: "",
    alert_cmd: "",
  }
}

///|
async test "mark_instance_ready updates instance flags and validates input" {
  @async.with_task_group(group => {
    let state = make_test_state("/tmp/moond-mr", group)
    let inst0 = make_test_inst(0)
    inst0.health_status = "starting"
    let app = make_test_app("web", Map([]), [inst0])
    state.apps["web"] = app
    let (ok, msg) = state.mark_instance_ready("web", 0)
    assert_true(ok)
    assert_true(msg.contains("ready"))
    assert_true(app.instances[0].ready)
    assert_eq(app.instances[0].health_status, "healthy")
    // Unknown app and out-of-range ids are rejected
    let (ok_missing, _) = state.mark_instance_ready("ghost", 0)
    assert_false(ok_missing)
    let (ok_range, _) = state.mark_instance_ready("web", 5)
    assert_false(ok_range)
    let (ok_neg, _) = state.mark_instance_ready("web", -1)
    assert_false(ok_neg)
    // An explicitly unhealthy instance keeps its status
    inst0.ready = false
    inst0.health_status = "unhealthy"
    ignore(state.mark_instance_ready("web", 0))
    assert_eq(app.instances[0].health_status, "unhealthy")
  })
}

///|
async test "flush_logs truncates instance logs and reports missing apps" {
  @async.with_task_group(async fn(group) {
    let dir = "_build/flushtest-\{@sys.getpid()}"
    @fs.mkdir(dir, recursive=true, allow_existing=true)
    let state = make_test_state(dir, group)
    let inst = make_test_inst(0)
    inst.out_log = "\{dir}/out.log"
    inst.err_log = "\{dir}/err.log"
    let app = make_test_app("svc", Map([]), [inst])
    state.apps["svc"] = app
    @fs.write_text(inst.out_log, "noise", create_mode=@fs.CreateOrTruncate)
    @fs.write_text(inst.err_log, "noise", create_mode=@fs.CreateOrTruncate)
    let (ok, _) = state.flush_logs("svc")
    assert_true(ok)
    assert_eq(@fs.file_size(inst.out_log), 0L)
    assert_eq(@fs.file_size(inst.err_log), 0L)
    let (ok_missing, _) = state.flush_logs("ghost")
    assert_false(ok_missing)
    // Flushing all apps succeeds even with no name filter
    @fs.write_text(inst.out_log, "noise", create_mode=@fs.CreateOrTruncate)
    let (ok_all, _) = state.flush_logs("all")
    assert_true(ok_all)
    assert_eq(@fs.file_size(inst.out_log), 0L)
    @fs.remove(dir, recursive=true, allow_missing=true)
  })
}

///|
async test "rotate_log_if_needed renames oversized logs and keeps small ones" {
  @async.with_task_group(async fn(group) {
    let dir = "_build/rottest-\{@sys.getpid()}"
    @fs.mkdir(dir, recursive=true, allow_existing=true)
    let state = make_test_state(dir, group)
    let small = "\{dir}/small.log"
    @fs.write_text(small, "abc", create_mode=@fs.CreateOrTruncate)
    state.rotate_log_if_needed(small, 1000L, 3, false)
    assert_true(@fs.exists(small) catch { _ => false })
    assert_false(@fs.exists("\{small}.1") catch { _ => true })
    // Oversized log rotates into .1, second rotation shifts .1 -> .2
    let big = "\{dir}/big.log"
    @fs.write_text(big, "0123456789", create_mode=@fs.CreateOrTruncate)
    state.rotate_log_if_needed(big, 5L, 3, false)
    assert_true(@fs.exists("\{big}.1") catch { _ => false })
    assert_false(@fs.exists(big) catch { _ => true })
    @fs.write_text(big, "0123456789", create_mode=@fs.CreateOrTruncate)
    state.rotate_log_if_needed(big, 5L, 3, false)
    assert_true(@fs.exists("\{big}.2") catch { _ => false })
    assert_true(@fs.exists("\{big}.1") catch { _ => false })
    // max_bytes <= 0 disables rotation entirely
    @fs.write_text(big, "0123456789", create_mode=@fs.CreateOrTruncate)
    state.rotate_log_if_needed(big, 0L, 3, false)
    assert_true(@fs.exists(big) catch { _ => false })
    // Missing files are silently ignored
    state.rotate_log_if_needed("\{dir}/missing.log", 5L, 3, false)
    @fs.remove(dir, recursive=true, allow_missing=true)
  })
}

///|
async test "stream_copy_file copies content and fails on missing source" {
  let dir = "_build/copytest-\{@sys.getpid()}"
  @fs.mkdir(dir, recursive=true, allow_existing=true)
  let src = "\{dir}/src.log"
  let dst = "\{dir}/dst.log"
  @fs.write_text(src, "log-payload-123", create_mode=@fs.CreateOrTruncate)
  let ok = stream_copy_file(src, dst)
  assert_true(ok)
  assert_eq(@fs.read_text(dst), "log-payload-123")
  let bad = stream_copy_file("\{dir}/missing.log", "\{dir}/out2.log")
  assert_false(bad)
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
test "state save temporary paths are unique within the daemon process" {
  let seen : Map[String, Bool] = Map([])
  for _i = 0; _i < 32; _i = _i + 1 {
    let path = next_state_tmp_path("/tmp/moond-state.json")
    assert_true(seen.get(path) is None)
    seen[path] = true
  }
}

///|
async test "concurrent state saves commit valid JSON without leftover temps" {
  @async.with_task_group(async fn(group) {
    let home = "_build/state-concurrent-\{@sys.getpid()}"
    @fs.mkdir(home, recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let results : Array[(Bool, String)] = []
    @async.with_task_group(fn(savers) {
      for _i = 0; _i < 8; _i = _i + 1 {
        savers.spawn_bg(allow_failure=true, async fn() {
          results.push(state.save_state())
        })
      }
    })
    for result in results {
      assert_true(result.0)
    }
    let saved : @protocol.SavedState = @json.from_json(
      @json.parse(@fs.read_text("\{home}/state.json")),
    )
    assert_eq(saved.apps.length(), 0)
    for entry in @fs.readdir(home, include_hidden=false, sort=true) {
      assert_false(entry.has_suffix(".tmp"))
    }
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "save_state and resurrect_state round-trip running apps" {
  @async.with_task_group(async fn(group) {
    let home = "_build/statert-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    // No state file yet: resurrect reports failure
    let (ok_none, _) = state.resurrect_state()
    assert_false(ok_none)
    // Save an empty app list, then resurrect reports success with zero apps
    let (ok_save0, _) = state.save_state()
    assert_true(ok_save0)
    let (ok_res0, _) = state.resurrect_state()
    assert_true(ok_res0)
    // Start a real app, save, delete it in-memory, resurrect restores it
    let req = make_sleep_req("rtapp", "30", 1)
    let (ok_start, _) = state.start_app(req)
    assert_true(ok_start)
    let (ok_save, _) = state.save_state()
    assert_true(ok_save)
    let (ok_del, _) = state.delete_app("rtapp")
    assert_true(ok_del)
    assert_eq(state.apps.length(), 0)
    let (ok_res, _) = state.resurrect_state()
    assert_true(ok_res)
    assert_true(state.apps.get("rtapp") is Some(_))
    // Resurrecting again skips already-running apps without failing
    let (ok_res2, _) = state.resurrect_state()
    assert_true(ok_res2)
    state.shutting_down = true
    for _, app in state.apps {
      DaemonState::stop_instances_concurrent(app.instances)
    }
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "save_state restores stopped and running instances selectively" {
  @async.with_task_group(async fn(group) {
    let home = "_build/state-selective-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("mixed", "30", 2)
    let (ok_start, _) = state.start_app(req)
    assert_true(ok_start)
    let (ok_stop, _) = state.stop_app("mixed:0")
    assert_true(ok_stop)
    match state.apps.get("mixed") {
      Some(app) => app.instances[0].status = "errored"
      None => assert_true(false)
    }
    let (ok_save, _) = state.save_state()
    assert_true(ok_save)
    let (ok_delete, _) = state.delete_app("mixed")
    assert_true(ok_delete)
    let (ok_resurrect, _) = state.resurrect_state()
    assert_true(ok_resurrect)
    match state.apps.get("mixed") {
      Some(app) => {
        assert_false(app.instances[0].desired_running)
        assert_eq(app.instances[0].status, "errored")
        assert_eq(app.instances[0].pid, 0)
        assert_true(app.instances[1].desired_running)
        let mut online = false
        for _i = 0; _i < 50; _i = _i + 1 {
          if app.instances[1].status == "online" && app.instances[1].pid > 0 {
            online = true
            break
          }
          @async.sleep(20)
        }
        assert_true(online)
      }
      None => assert_true(false)
    }
    let (ok_cleanup, _) = state.delete_app("mixed")
    assert_true(ok_cleanup)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "resurrect_state treats legacy state without instance states as running" {
  @async.with_task_group(async fn(group) {
    let home = "_build/state-legacy-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("legacy", "30", 1)
    let request_json = @json.ToJson::to_json(req).stringify()
    @fs.write_text(
      "\{home}/state.json",
      "{\"apps\":[\{request_json}]}",
      create_mode=@fs.CreateOrTruncate,
      permission=0o600,
    )
    let (ok, msg) = state.resurrect_state()
    assert_true(ok)
    assert_true(msg.contains("resurrected 1 app(s)"))
    match state.apps.get("legacy") {
      Some(app) => {
        assert_true(app.instances[0].desired_running)
        let mut online = false
        for _i = 0; _i < 50; _i = _i + 1 {
          if app.instances[0].status == "online" && app.instances[0].pid > 0 {
            online = true
            break
          }
          @async.sleep(20)
        }
        assert_true(online)
      }
      None => assert_true(false)
    }
    let (deleted, _) = state.delete_app("legacy")
    assert_true(deleted)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "start_app spawns processes and lifecycle operations manage them" {
  @async.with_task_group(async fn(group) {
    let home = "_build/lifetest-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("lcapp", "30", 2)
    let (ok_start, msg) = state.start_app(req)
    assert_true(ok_start)
    assert_true(msg.contains("lcapp"))
    // Duplicate start is rejected
    let (ok_dup, _) = state.start_app(req)
    assert_false(ok_dup)
    let apps = state.list_apps()
    assert_eq(apps.length(), 1)
    assert_eq(apps[0].instances.length(), 2)
    // Wait until both instances are actually spawned
    let mut online_count = 0
    for _i = 0; _i < 50; _i = _i + 1 {
      match state.apps.get("lcapp") {
        Some(app) => {
          online_count = 0
          for inst in app.instances {
            if inst.status == "online" && inst.pid > 0 {
              online_count = online_count + 1
            }
          }
          if online_count == 2 {
            break
          }
        }
        None => break
      }
      @async.sleep(100)
    }
    assert_eq(online_count, 2)
    // Scaling up adds instances, scaling down removes them
    let (ok_up, _) = state.scale_app("lcapp", 3)
    assert_true(ok_up)
    assert_eq(state.apps.get("lcapp").unwrap().instances.length(), 3)
    let (ok_same, _) = state.scale_app("lcapp", 3)
    assert_true(ok_same)
    let (ok_down, _) = state.scale_app("lcapp", 1)
    assert_true(ok_down)
    assert_eq(state.apps.get("lcapp").unwrap().instances.length(), 1)
    let (ok_zero, _) = state.scale_app("lcapp", 0)
    assert_false(ok_zero)
    // Stopping an out-of-range instance id is rejected
    let (ok_bad_id, _) = state.stop_app("lcapp:9")
    assert_false(ok_bad_id)
    // Stopping a valid instance id works
    let (ok_one, _) = state.stop_app("lcapp:0")
    assert_true(ok_one)
    assert_eq(state.apps.get("lcapp").unwrap().instances[0].status, "stopped")
    // Restarting the whole app brings instances back online
    let (ok_restart, _) = state.restart_app("lcapp")
    assert_true(ok_restart)
    let mut back_online = false
    for _i = 0; _i < 50; _i = _i + 1 {
      match state.apps.get("lcapp") {
        Some(app) =>
          if app.instances[0].status == "online" && app.instances[0].pid > 0 {
            back_online = true
            break
          }
        None => break
      }
      @async.sleep(100)
    }
    assert_true(back_online)
    // Delete removes the app from the registry
    let (ok_del, _) = state.delete_app("lcapp")
    assert_true(ok_del)
    assert_true(state.apps.get("lcapp") is None)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "apply_app creates missing apps and reloads existing ones" {
  @async.with_task_group(async fn(group) {
    let home = "_build/applytest-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("apapp", "30", 1)
    // Apply on a fresh daemon behaves like start
    let (ok_create, _) = state.apply_app(req, 100)
    assert_true(ok_create)
    assert_true(state.apps.get("apapp") is Some(_))
    // Apply with an empty command is rejected for existing apps
    let bad_req : @protocol.StartRequest = { ..req, cmd: "", }
    let (ok_bad, _) = state.apply_app(bad_req, 100)
    assert_false(ok_bad)
    // Apply updates mutable config and performs a rolling reload
    let updated : @protocol.StartRequest = { ..req, restart_delay_ms: 321, }
    let (ok_apply, msg) = state.apply_app(updated, 100)
    assert_true(ok_apply)
    assert_true(msg.contains("apapp"))
    assert_eq(state.apps.get("apapp").unwrap().restart_delay_ms, 321)
    // Apply rescales instances to the requested count
    let scaled : @protocol.StartRequest = { ..req, instances: 2, }
    let (ok_scale, _) = state.apply_app(scaled, 100)
    assert_true(ok_scale)
    assert_eq(state.apps.get("apapp").unwrap().instances.length(), 2)
    let (ok_del, _) = state.delete_app("apapp")
    assert_true(ok_del)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "fast-exiting commands restart with backoff and error out" {
  @async.with_task_group(async fn(group) {
    let home = "_build/crashtest-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    // A fast-exiting command with max_restarts=1 must reach the terminal
    // "errored" state after exceeding the restart budget.
    let req = make_sleep_req("crash", "0", 1)
    let (fx_cmd, fx_args) = fast_exit_cmd()
    let crash_req : @protocol.StartRequest = {
      ..req,
      cmd: fx_cmd,
      args: fx_args,
      max_restarts: 1,
    }
    let (ok_start, _) = state.start_app(crash_req)
    assert_true(ok_start)
    let mut errored = false
    for _i = 0; _i < 100; _i = _i + 1 {
      match state.apps.get("crash") {
        Some(app) =>
          if app.instances[0].status == "errored" {
            errored = true
            break
          }
        None => break
      }
      @async.sleep(100)
    }
    assert_true(errored)
    let app = state.apps.get("crash").unwrap()
    assert_true(app.instances[0].restarts >= 2)
    assert_false(app.instances[0].desired_running)
    ignore(state.delete_app("crash"))
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "drain_instance_if_needed skips non-proxy apps and isolates proxied instances" {
  let inst = make_test_inst(0)
  inst.active_conns = 5
  let app = make_test_app("noproxy", Map([]), [inst])
  // No proxy configured: returns immediately without entering drain mode
  drain_instance_if_needed(app, inst)
  assert_false(inst.draining)
  // Zero active connections still removes the instance from proxy rotation
  // before it is stopped or removed from the app.
  let inst2 = make_test_inst(0)
  let app2 = make_test_app("proxied", Map([]), [inst2])
  app2.proxy_port = 8080
  drain_instance_if_needed(app2, inst2)
  assert_true(inst2.draining)
}

///|
async test "drain_instance_if_needed respects drain timeout when connections persist" {
  let inst = make_test_inst(0)
  inst.active_conns = 99
  let app = make_test_app("sticky", Map([]), [inst])
  app.proxy_port = 8080
  app.drain_timeout_ms = 150
  let before = @async.now()
  drain_instance_if_needed(app, inst)
  let elapsed = @async.now() - before
  assert_true(inst.draining)
  // Timed out around drain_timeout_ms (generous upper bound for scheduling jitter)
  assert_true(elapsed >= 100L)
  assert_true(elapsed < 2000L)
}

///|
test "worker_proxy_port derives per-instance ports from base resolution" {
  let app = make_test_app("p", Map([]), [])
  app.proxy_port = 9000
  app.proxy_base_port = 0
  assert_eq(worker_proxy_port(app, 0), 9001)
  assert_eq(worker_proxy_port(app, 3), 9004)
  app.proxy_base_port = 20000
  assert_eq(worker_proxy_port(app, 0), 20000)
  assert_eq(worker_proxy_port(app, 2), 20002)
}

///|
test "is_ignored_watch_entry matches exact names and substring patterns" {
  assert_true(is_ignored_watch_entry(".mooncakes", "/x/.mooncakes", []))
  assert_true(is_ignored_watch_entry("build", "/x/build", ["build"]))
  // Substring match against the full path
  assert_true(is_ignored_watch_entry("a.txt", "/x/target/a.txt", ["target"]))
  assert_false(is_ignored_watch_entry("src", "/x/src", ["target"]))
  // Empty patterns never match
  assert_false(is_ignored_watch_entry("", "/x/", [""]))
  assert_false(is_ignored_watch_entry("main.mbt", "/x/main.mbt", []))
}

///|
async test "compute_watch_fingerprint caps scan depth without crashing" {
  let dir = "_build/fpdeep-\{@sys.getpid()}"
  let mut deep = dir
  for _i = 0; _i < 10; _i = _i + 1 {
    deep = "\{deep}/d"
  }
  @fs.mkdir(deep, recursive=true, allow_existing=true)
  @fs.write_text("\{deep}/leaf.txt", "leaf", create_mode=@fs.CreateOrTruncate)
  let fp1 = compute_watch_fingerprint(".", [dir], [])
  let fp2 = compute_watch_fingerprint(".", [dir], [])
  assert_eq(fp1, fp2)
  assert_true(fp1 != 0UL)
  @fs.remove(dir, recursive=true, allow_missing=true)
}

///|
async test "resurrect_state reports parse failure on corrupt state file" {
  @async.with_task_group(async fn(group) {
    let home = "_build/badstate-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    @fs.write_text(
      "\{home}/state.json",
      "{corrupted json!!!",
      create_mode=@fs.CreateOrTruncate,
    )
    let (ok, msg) = state.resurrect_state()
    assert_false(ok)
    assert_true(msg.contains("failed to parse"))
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "start_app rejects out-of-range proxy port" {
  @async.with_task_group(async fn(group) {
    let home = "_build/proxytest-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req : @protocol.StartRequest = {
      ..make_sleep_req("pxy", "30", 1),
      proxy_port: 70000,
    }
    let (ok, msg) = state.start_app(req)
    assert_false(ok)
    assert_true(msg.contains("proxy_port"))
    assert_true(state.apps.get("pxy") is None)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
fn tcp_server_port(server : @socket.TcpServer) -> Int32 {
  let address = server.local_addr().to_string()
  match address.rev_find(":") {
    Some(index) => {
      let mut port = 0
      for i = index + 1; i < address.length(); i = i + 1 {
        let digit = address[i].to_int() - '0'.to_int()
        if digit < 0 || digit > 9 {
          return 0
        }
        port = port * 10 + digit
      }
      port
    }
    None => 0
  }
}

///|
async fn unused_tcp_port() -> Int32 {
  let server = @socket.TcpServer::TcpServer(
    @socket.Addr::parse("127.0.0.1:0"),
    reuse_addr=true,
  )
  let port = tcp_server_port(server)
  server.close()
  port
}

///|
async test "concurrent starts reserve an app name before proxy binding" {
  @async.with_task_group(async fn(group) {
    let home = "_build/start-race-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let server1 = @socket.TcpServer::TcpServer(
      @socket.Addr::parse("127.0.0.1:0"),
      reuse_addr=false,
    )
    let server2 = @socket.TcpServer::TcpServer(
      @socket.Addr::parse("127.0.0.1:0"),
      reuse_addr=false,
    )
    let port1 = tcp_server_port(server1)
    let port2 = tcp_server_port(server2)
    server1.close()
    server2.close()
    assert_true(port1 > 0 && port2 > 0)
    let req1 : @protocol.StartRequest = {
      ..make_sleep_req("race", "30", 1),
      proxy_port: port1,
    }
    let req2 : @protocol.StartRequest = { ..req1, proxy_port: port2, }
    let results : Array[(Bool, String)] = []
    @async.with_task_group(fn(starters) {
      starters.spawn_bg(allow_failure=true, async fn() {
        results.push(state.start_app(req1))
      })
      starters.spawn_bg(allow_failure=true, async fn() {
        results.push(state.start_app(req2))
      })
    })
    let mut succeeded = 0
    let mut duplicate_rejected = false
    for result in results {
      if result.0 {
        succeeded = succeeded + 1
      } else if result.1.contains("already exists") {
        duplicate_rejected = true
      }
    }
    assert_eq(succeeded, 1)
    assert_true(duplicate_rejected)
    assert_eq(state.apps.length(), 1)
    let (deleted, _) = state.delete_app("race")
    assert_true(deleted)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "apply restores config and previous proxy after bind failure" {
  @async.with_task_group(async fn(group) {
    let home = "_build/proxy-rollback-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let old_port = unused_tcp_port()
    assert_true(old_port > 0)
    let req : @protocol.StartRequest = {
      ..make_sleep_req("rollback", "30", 1),
      proxy_port: old_port,
      proxy_base_port: 20000,
    }
    let (started, start_msg) = state.start_app(req)
    assert_true(started)
    assert_true(start_msg.contains("rollback"))
    let blocker = @socket.TcpServer::TcpServer(
      @socket.Addr::parse("0.0.0.0:0"),
      reuse_addr=false,
    )
    defer blocker.close()
    let blocked_port = tcp_server_port(blocker)
    assert_true(blocked_port > 0 && blocked_port != old_port)
    let bad_req = { ..req, proxy_port: blocked_port, }
    let (applied, apply_msg) = state.apply_app(bad_req, 100)
    assert_false(applied)
    assert_true(apply_msg.contains("restored"))
    match state.apps.get("rollback") {
      Some(app) => {
        assert_eq(app.proxy_port, old_port)
        assert_eq(app.proxy_base_port, 20000)
        assert_true(app.proxy_server is Some(_))
        assert_true(app.proxy_task is Some(_))
      }
      None => assert_true(false)
    }
    let connected = try {
      let conn = @socket.Tcp::connect(
        @socket.Addr::parse("127.0.0.1:\{old_port}"),
      )
      conn.close()
      true
    } catch {
      _ => false
    }
    assert_true(connected)
    let (deleted, _) = state.delete_app("rollback")
    assert_true(deleted)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}

///|
async test "reload_app with zero wait uses default step and reports rolling" {
  @async.with_task_group(async fn(group) {
    let home = "_build/reloadtest-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("rlapp", "30", 2)
    let (ok_start, _) = state.start_app(req)
    assert_true(ok_start)
    let old_pid = state.apps.get("rlapp").unwrap().instances[0].pid
    let (ok_reload, msg) = state.reload_app("rlapp", 0)
    assert_true(ok_reload)
    assert_true(msg.contains("rlapp"))
    // Rolling reload replaces the original process
    let mut new_pid = 0
    for _i = 0; _i < 50; _i = _i + 1 {
      new_pid = state.apps.get("rlapp").unwrap().instances[0].pid
      if new_pid > 0 && new_pid != old_pid {
        break
      }
      @async.sleep(100)
    }
    assert_true(new_pid > 0)
    assert_true(new_pid != old_pid)
    // Reloading a single instance target works too
    let (ok_one, _) = state.reload_app("rlapp:1", 100)
    assert_true(ok_one)
    let (ok_bad, _) = state.reload_app("rlapp:99", 100)
    assert_false(ok_bad)
    ignore(state.delete_app("rlapp"))
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}
