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
test "build_instance_env merges user env and injects MOOND vars" {
  let env : Map[String, String] = Map([])
  env["APP_ENV"] = "staging"
  env["MOOND_INSTANCE_ID"] = "999"
  let inst0 : ManagedInstance = {
    id: 0,
    pid: 0,
    status: "stopped",
    restarts: 0,
    started_at: 0L,
    exit_code: 0,
    desired_running: false,
    out_log: "a.out",
    err_log: "a.err",
    task: None,
  }
  let inst1 : ManagedInstance = {
    id: 1,
    pid: 0,
    status: "stopped",
    restarts: 0,
    started_at: 0L,
    exit_code: 0,
    desired_running: false,
    out_log: "b.out",
    err_log: "b.err",
    task: None,
  }
  let app : ManagedApp = {
    name: "svc",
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
    watch_fingerprint: "",
    instances: [inst0, inst1],
  }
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
  let inst : ManagedInstance = {
    id: 0,
    pid: 123,
    status: "online",
    restarts: 2,
    started_at: 1000L,
    exit_code: 0,
    desired_running: true,
    out_log: "o",
    err_log: "e",
    task: None,
  }
  let app : ManagedApp = {
    name: "demo",
    cmd: "/bin/sh",
    args: ["-c", "sleep 1"],
    cwd: "/tmp",
    env,
    max_restarts: 7,
    restart_delay_ms: 250,
    min_uptime_ms: 3000L,
    max_log_bytes: 4096L,
    watch: ["src"],
    ignore_watch: ["dist"],
    watch_delay_ms: 300,
    watch_fingerprint: "",
    instances: [inst],
  }
  let req = app.to_start_request()
  assert_eq(req.name, "demo")
  assert_eq(req.cmd, "/bin/sh")
  assert_eq(req.instances, 1)
  assert_eq(req.max_restarts, 7)
  assert_eq(req.restart_delay_ms, 250)
  assert_eq(req.min_uptime_ms, 3000L)
  assert_eq(req.max_log_bytes, 4096L)
  assert_eq(req.env.get("K"), Some("V"))
}

///|
async test "DaemonState rejects invalid start and missing app actions" {
  @async.with_task_group(async fn(group) {
    let state : DaemonState = {
      home: "/tmp/moond-unit-test",
      token: "test-token",
      apps: Map([]),
      shutting_down: false,
      group,
    }
    let empty_name : @protocol.StartRequest = {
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
    }
    let (ok1, _) = state.start_app(empty_name)
    assert_false(ok1)

    let empty_cmd : @protocol.StartRequest = {
      name: "bad",
      cmd: "",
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
