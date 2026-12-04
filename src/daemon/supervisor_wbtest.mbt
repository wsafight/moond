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
    status: "stopped",
    restarts: 0,
    started_at: 0L,
    exit_code: 0,
    desired_running: false,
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

    let traversal_names = ["../evil", "a/b", "a\\b", ".", "..", "api:0", "my app"]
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
  assert_true(text.contains("moond_instance_restarts_total{app=\"api\",id=\"0\"} 2"))
  assert_true(text.contains("moond_instance_cpu_percent{app=\"api\",id=\"0\"} 1.5"))
  assert_true(text.contains("moond_instance_active_connections{app=\"api\",id=\"0\"} 3"))
}
