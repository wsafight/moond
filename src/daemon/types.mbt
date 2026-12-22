///|
priv struct ManagedInstance {
  id : Int32
  mut pid : Int32
  // Retained after the direct child exits so a restart backoff cannot lose
  // descendants that still belong to the old Unix process group / Windows tree.
  mut process_group_id : Int32
  mut status : String
  mut restarts : Int32
  mut started_at : Int64
  mut exit_code : Int32
  mut desired_running : Bool
  mut kill_timeout_ms : Int32
  mut last_cpu_ms : Int64
  mut last_cpu_sample_ms : Int64
  mut cpu_tenths : Int32
  mut health_status : String
  mut draining : Bool
  mut active_conns : Int32
  mut ready : Bool
  mut out_log : String
  mut err_log : String
  mut task : @async.Task[Unit]?
}

///|
priv struct ManagedApp {
  name : String
  mut removed : Bool
  mut cmd : String
  mut args : Array[String]
  mut cwd : String
  mut env : Map[String, String]
  mut max_restarts : Int32
  mut restart_delay_ms : Int32
  mut min_uptime_ms : Int64
  mut max_log_bytes : Int64
  mut watch : Array[String]
  mut ignore_watch : Array[String]
  mut watch_delay_ms : Int32
  mut watch_fingerprint : UInt64
  mut kill_timeout_ms : Int32
  mut max_memory_bytes : Int64
  mut cron_restart : String
  mut last_cron_key : Int64
  mut health_url : String
  mut health_tcp : String
  mut health_interval_ms : Int32
  mut health_retries : Int32
  mut health_failures : Int32
  mut last_health_check_ms : Int64
  mut log_retain : Int32
  mut merge_logs : Bool
  mut log_time : Bool
  mut log_compress : Bool
  mut proxy_port : Int32
  mut proxy_base_port : Int32
  mut proxy_max_conns : Int32
  mut proxy_idle_ms : Int32
  mut drain_timeout_ms : Int32
  mut wait_ready : Bool
  mut webhook_url : String
  mut alert_cmd : String
  mut proxy_rr : Int32
  mut proxy_active_conns : Int32
  mut proxy_server : @socket.TcpServer?
  mut proxy_task : @async.Task[Unit]?
  op_lock : @async.Semaphore
  instances : Array[ManagedInstance]
}

///|
priv struct DaemonState {
  home : String
  port : Int32
  token : String
  apps : Map[String, ManagedApp]
  worker_launcher : String
  mut shutting_down : Bool
  group : @async.TaskGroup
}

///|
fn ManagedInstance::to_info(self : ManagedInstance) -> @protocol.InstanceInfo {
  let (rss_bytes, cpu_ms) = if self.status == "online" && self.pid > 0 {
    (@sys.process_rss_bytes(self.pid), @sys.process_cpu_ms(self.pid))
  } else {
    (0L, 0L)
  }
  {
    id: self.id,
    pid: self.pid,
    status: self.status,
    restarts: self.restarts,
    started_at: self.started_at,
    exit_code: self.exit_code,
    rss_bytes,
    cpu_ms,
    cpu_tenths: if self.status == "online" {
      self.cpu_tenths
    } else {
      0
    },
    health_status: self.health_status,
    active_conns: self.active_conns,
    ready: self.ready,
    out_log: self.out_log,
    err_log: self.err_log,
  }
}

///|
fn ManagedApp::to_info(self : ManagedApp) -> @protocol.AppInfo {
  {
    name: self.name,
    cmd: self.cmd,
    args: self.args,
    cwd: self.cwd,
    env: self.env,
    max_restarts: self.max_restarts,
    restart_delay_ms: self.restart_delay_ms,
    min_uptime_ms: self.min_uptime_ms,
    max_log_bytes: self.max_log_bytes,
    watch: self.watch,
    ignore_watch: self.ignore_watch,
    watch_delay_ms: self.watch_delay_ms,
    kill_timeout_ms: self.kill_timeout_ms,
    max_memory_bytes: self.max_memory_bytes,
    cron_restart: self.cron_restart,
    health_url: self.health_url,
    health_tcp: self.health_tcp,
    health_interval_ms: self.health_interval_ms,
    health_retries: self.health_retries,
    log_retain: self.log_retain,
    merge_logs: self.merge_logs,
    log_time: self.log_time,
    log_compress: self.log_compress,
    proxy_port: self.proxy_port,
    proxy_base_port: self.proxy_base_port,
    proxy_max_conns: self.proxy_max_conns,
    proxy_idle_ms: self.proxy_idle_ms,
    drain_timeout_ms: self.drain_timeout_ms,
    wait_ready: self.wait_ready,
    webhook_url: self.webhook_url,
    alert_cmd: self.alert_cmd,
    instances: self.instances.map(fn(inst) { inst.to_info() }),
  }
}

///|
fn ManagedApp::to_start_request(self : ManagedApp) -> @protocol.StartRequest {
  {
    name: self.name,
    cmd: self.cmd,
    args: self.args,
    cwd: self.cwd,
    env: self.env,
    instances: self.instances.length(),
    max_restarts: self.max_restarts,
    restart_delay_ms: self.restart_delay_ms,
    min_uptime_ms: self.min_uptime_ms,
    max_log_bytes: self.max_log_bytes,
    watch: self.watch,
    ignore_watch: self.ignore_watch,
    watch_delay_ms: self.watch_delay_ms,
    kill_timeout_ms: self.kill_timeout_ms,
    max_memory_bytes: self.max_memory_bytes,
    cron_restart: self.cron_restart,
    health_url: self.health_url,
    health_tcp: self.health_tcp,
    health_interval_ms: self.health_interval_ms,
    health_retries: self.health_retries,
    log_retain: self.log_retain,
    merge_logs: self.merge_logs,
    log_time: self.log_time,
    log_compress: self.log_compress,
    proxy_port: self.proxy_port,
    proxy_base_port: self.proxy_base_port,
    proxy_max_conns: self.proxy_max_conns,
    proxy_idle_ms: self.proxy_idle_ms,
    drain_timeout_ms: self.drain_timeout_ms,
    wait_ready: self.wait_ready,
    webhook_url: self.webhook_url,
    alert_cmd: self.alert_cmd,
  }
}

///|
fn resolve_instance_logs(
  home : String,
  name : String,
  idx : Int32,
  merge_logs : Bool,
) -> (String, String) {
  if merge_logs {
    (
      @protocol.merged_out_log_path(home, name),
      @protocol.merged_err_log_path(home, name),
    )
  } else {
    (
      @protocol.out_log_path(home, name, idx),
      @protocol.err_log_path(home, name, idx),
    )
  }
}

///|
fn build_instance_env(
  app : ManagedApp,
  inst : ManagedInstance,
) -> Map[String, String] {
  let merged : Map[String, String] = Map([])
  for k, v in app.env {
    merged[k] = v
  }
  merged["MOOND_APP_NAME"] = app.name
  merged["MOOND_INSTANCE_ID"] = "\{inst.id}"
  merged["MOOND_INSTANCES"] = "\{app.instances.length()}"
  if app.proxy_port > 0 {
    let worker_port = worker_proxy_port(app, inst.id)
    merged["MOOND_WORKER_PORT"] = "\{worker_port}"
    merged["PORT"] = "\{worker_port}"
  }
  merged
}
