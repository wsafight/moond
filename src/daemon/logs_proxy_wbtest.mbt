///|
test "parse_archive_generation recognizes both log archive suffixes" {
  assert_eq(
    parse_archive_generation("api.out.log", "api.out.log.1"),
    Some((1L, false)),
  )
  assert_eq(
    parse_archive_generation("api.out.log", "api.out.log.12.gz"),
    Some((12L, true)),
  )
  // The active log and unrelated files must never be treated as archives.
  assert_true(parse_archive_generation("api.out.log", "api.out.log") is None)
  assert_true(
    parse_archive_generation("api.out.log", "api.out.log.1.tmp") is None,
  )
  assert_true(
    parse_archive_generation("api.out.log", "other.out.log.2") is None,
  )
  assert_true(parse_archive_generation("api.out.log", "api.out.log.gz") is None)
}

///|
test "split_log_path separates directory and basename" {
  assert_eq(split_log_path("api.out.log"), (".", "api.out.log"))
  assert_eq(split_log_path("/var/log/api.out.log"), ("/var/log", "api.out.log"))
  assert_eq(split_log_path("/api.out.log"), ("/", "api.out.log"))
}

///|
test "log rotation claims are exclusive for each active log" {
  let path = "_build/rotation-claim-\{@sys.getpid()}.out.log"
  let other = "\{path}.other"
  rotation_inflight.remove(path)
  rotation_inflight.remove(other)
  assert_true(begin_log_rotation(path))
  assert_false(begin_log_rotation(path))
  assert_true(begin_log_rotation(other))
  rotation_inflight.remove(path)
  assert_true(begin_log_rotation(path))
  rotation_inflight.remove(path)
  rotation_inflight.remove(other)
}

///|
async test "shift_rotated_archives manages compressed and plain generations" {
  let dir = @fs.tmpdir(prefix="moond-log-retention-")
  defer @fs.remove(dir, recursive=true, allow_missing=true)
  let path = "\{dir}/api.out.log"
  @fs.write_text(path, "active-log", create_mode=@fs.CreateOrTruncate)
  for generation = 1; generation <= 6; generation = generation + 1 {
    @fs.write_text(
      "\{path}.\{generation}",
      "plain-\{generation}",
      create_mode=@fs.CreateOrTruncate,
    )
    @fs.write_text(
      "\{path}.\{generation}.gz",
      "gzip-\{generation}",
      create_mode=@fs.CreateOrTruncate,
    )
  }

  shift_rotated_archives(path, 3, false)

  // Main log is untouched.
  assert_eq(@fs.read_text(path), "active-log")
  // Generations at the retention boundary were removed before shifting.
  assert_false(@fs.exists("\{path}.1") catch { _ => true })
  assert_false(@fs.exists("\{path}.1.gz") catch { _ => true })
  assert_eq(@fs.read_text("\{path}.2"), "plain-1")
  assert_eq(@fs.read_text("\{path}.2.gz"), "gzip-1")
  assert_eq(@fs.read_text("\{path}.3"), "plain-2")
  assert_eq(@fs.read_text("\{path}.3.gz"), "gzip-2")
  for generation = 4; generation <= 6; generation = generation + 1 {
    assert_false(@fs.exists("\{path}.\{generation}") catch { _ => true })
    assert_false(@fs.exists("\{path}.\{generation}.gz") catch { _ => true })
  }

  // Simulate switching compression strategy: new `.1` files coexist with the
  // old `.gz` generations and the next rotation still bounds both suffixes.
  @fs.write_text("\{path}.1", "new-plain", create_mode=@fs.CreateOrTruncate)
  @fs.write_text("\{path}.1.gz", "new-gzip", create_mode=@fs.CreateOrTruncate)
  shift_rotated_archives(path, 3, true)
  let entries = @fs.readdir(dir, include_hidden=false, sort=true)
  let mut archive_count = 0
  for entry in entries {
    match parse_archive_generation("api.out.log", entry) {
      Some((generation, _)) => {
        assert_true(generation >= 1L && generation <= 3L)
        archive_count = archive_count + 1
      }
      None => ()
    }
  }
  assert_true(archive_count <= 6)

  // retain <= 0 falls back to one generation; even the opposite suffix at the
  // boundary is removed instead of being stranded forever.
  shift_rotated_archives(path, 0, false)
  assert_false(@fs.exists("\{path}.1") catch { _ => true })
  assert_false(@fs.exists("\{path}.1.gz") catch { _ => true })
  assert_false(@fs.exists("\{path}.2") catch { _ => true })
  assert_false(@fs.exists("\{path}.2.gz") catch { _ => true })
  assert_false(@fs.exists("\{path}.3") catch { _ => true })
  assert_false(@fs.exists("\{path}.3.gz") catch { _ => true })
}

///|
test "stopping an instance immediately removes it from proxy rotation" {
  let inst = make_test_inst(0)
  inst.status = "online"
  inst.desired_running = true
  inst.ready = true
  let app = make_test_app("stop-drain", Map([]), [inst])
  app.proxy_port = 18080
  assert_eq(collect_proxy_targets(app).length(), 1)
  begin_instance_stop(inst)
  assert_false(inst.desired_running)
  assert_true(inst.draining)
  assert_false(inst.ready)
  assert_eq(collect_proxy_targets(app).length(), 0)
}

///|
test "proxy slot reservation rejects excess connections and balances releases" {
  let app = make_test_app("proxy-slots", Map([]), [])
  app.proxy_max_conns = 2
  assert_true(try_reserve_proxy_slot(app))
  assert_eq(app.proxy_active_conns, 1)
  assert_true(try_reserve_proxy_slot(app))
  assert_eq(app.proxy_active_conns, 2)
  assert_false(try_reserve_proxy_slot(app))
  assert_eq(app.proxy_active_conns, 2)
  release_proxy_app_slot(app)
  assert_eq(app.proxy_active_conns, 1)
  release_proxy_app_slot(app)
  release_proxy_app_slot(app)
  assert_eq(app.proxy_active_conns, 0)

  // Non-positive limits are unlimited and intentionally do not reserve.
  app.proxy_max_conns = 0
  assert_true(try_reserve_proxy_slot(app))
  assert_eq(app.proxy_active_conns, 0)
  app.proxy_max_conns = -1
  assert_true(try_reserve_proxy_slot(app))
  assert_eq(app.proxy_active_conns, 0)

  let inst = make_test_inst(0)
  inst.active_conns = 1
  release_proxy_instance_slot(inst)
  assert_eq(inst.active_conns, 0)
  release_proxy_instance_slot(inst)
  assert_eq(inst.active_conns, 0)
}

///|
async test "handle_proxy_client returns reserved slot when targets are empty" {
  let server = @socket.TcpServer::TcpServer(
    @socket.Addr::parse("127.0.0.1:0"),
    reuse_addr=true,
  )
  defer server.close()
  let client = @socket.Tcp::connect(server.local_addr())
  let app = make_test_app("proxy-no-targets", Map([]), [])
  app.proxy_max_conns = 1
  handle_proxy_client(app, client)
  assert_eq(app.proxy_active_conns, 0)
}

///|
async test "proxy bind failures abort restart reload and scale before mutation" {
  @async.with_task_group(async fn(group) {
    let blocker = @socket.TcpServer::TcpServer(
      @socket.Addr::parse("0.0.0.0:0"),
      reuse_addr=false,
    )
    defer blocker.close()
    let port = blocker.local_addr().port.to_int()
    let inst = make_test_inst(0)
    inst.status = "online"
    inst.desired_running = true
    let app = make_test_app("restart-bind-failure", Map([]), [inst])
    app.proxy_port = port
    let state : DaemonState = {
      home: "/tmp/moond-unit-test",
      port: 0,
      token: "test-token",
      apps: Map([]),
      worker_launcher: "",
      shutting_down: false,
      group,
    }
    state.apps[app.name] = app

    let (single_ok, single_message) = state.restart_app("\{app.name}:0")
    assert_false(single_ok)
    assert_true(
      single_message.contains("restart aborted before stopping worker"),
    )
    assert_eq(inst.status, "online")
    assert_true(inst.desired_running)

    let (reload_ok, reload_message) = state.reload_app(app.name, 100)
    assert_false(reload_ok)
    assert_true(
      reload_message.contains("reload aborted before stopping workers"),
    )
    assert_eq(inst.status, "online")
    assert_true(inst.desired_running)

    let (scale_ok, scale_message) = state.scale_app(app.name, 2)
    assert_false(scale_ok)
    assert_true(scale_message.contains("scale aborted before adding instances"))
    assert_eq(app.instances.length(), 1)
    assert_eq(inst.status, "online")
    assert_true(inst.desired_running)

    let (ok, message) = state.restart_app(app.name)
    assert_false(ok)
    assert_true(message.contains("restart aborted before stopping workers"))
    assert_true(message.contains("proxy is unavailable"))
    assert_eq(inst.status, "online")
    assert_true(inst.desired_running)
    assert_true(app.proxy_server is None)
  })
}

///|
async test "single instance restart restores a closed proxy listener" {
  @async.with_task_group(async fn(group) {
    let home = "_build/proxy-restore-\{@sys.getpid()}"
    @fs.mkdir("\{home}/logs", recursive=true, allow_existing=true)
    let state = make_test_state(home, group)
    let req = make_sleep_req("proxy-restore", "30", 1)
    let (started, start_message) = state.start_app(req)
    assert_true(started)
    assert_eq(start_message.contains("started"), true)
    let (stopped, _) = state.stop_app("proxy-restore")
    assert_true(stopped)
    let port = unused_tcp_port()
    match state.apps.get("proxy-restore") {
      Some(app) => app.proxy_port = port
      None => assert_true(false)
    }
    let (restarted, restart_message) = state.restart_app("proxy-restore:0")
    assert_true(restarted)
    assert_eq(restart_message.contains("restarted"), true)
    match state.apps.get("proxy-restore") {
      Some(app) => assert_true(app.proxy_server is Some(_))
      None => assert_true(false)
    }
    let (deleted, _) = state.delete_app("proxy-restore")
    assert_true(deleted)
    @fs.remove(home, recursive=true, allow_missing=true)
  })
}
