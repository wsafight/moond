///|
#derive(ToJson, FromJson)
pub(all) struct StartRequest {
  name : String
  cmd : String
  args : Array[String]
  cwd : String
  env : Map[String, String]
  instances : Int32
  max_restarts : Int32
  restart_delay_ms : Int32
  min_uptime_ms : Int64
  max_log_bytes : Int64
  watch : Array[String]
  ignore_watch : Array[String]
  watch_delay_ms : Int32
  kill_timeout_ms : Int32
  max_memory_bytes : Int64
  cron_restart : String
  health_url : String
  health_tcp : String
  health_interval_ms : Int32
  health_retries : Int32
  log_retain : Int32
  merge_logs : Bool
  log_time : Bool
  log_compress : Bool
  proxy_port : Int32
  proxy_base_port : Int32
  proxy_max_conns : Int32
  proxy_idle_ms : Int32
  drain_timeout_ms : Int32
  wait_ready : Bool
  webhook_url : String
  alert_cmd : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct NameRequest {
  name : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct FlushRequest {
  name : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct ScaleRequest {
  name : String
  instances : Int32
}

///|
#derive(ToJson, FromJson)
pub(all) struct ReloadRequest {
  name : String
  wait_ms : Int32
}

///|
#derive(ToJson, FromJson)
pub(all) struct ApplyRequest {
  app : StartRequest
  wait_ms : Int32
}

///|
#derive(ToJson, FromJson)
pub(all) struct ReadyRequest {
  name : String
  id : Int32
}

///|
#derive(ToJson, FromJson)
pub(all) struct InstanceInfo {
  id : Int32
  pid : Int32
  status : String
  restarts : Int32
  started_at : Int64
  exit_code : Int32
  rss_bytes : Int64
  cpu_ms : Int64
  cpu_tenths : Int32
  health_status : String
  active_conns : Int32
  ready : Bool
  out_log : String
  err_log : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct AppInfo {
  name : String
  cmd : String
  args : Array[String]
  cwd : String
  env : Map[String, String]
  max_restarts : Int32
  restart_delay_ms : Int32
  min_uptime_ms : Int64
  max_log_bytes : Int64
  watch : Array[String]
  ignore_watch : Array[String]
  watch_delay_ms : Int32
  kill_timeout_ms : Int32
  max_memory_bytes : Int64
  cron_restart : String
  health_url : String
  health_tcp : String
  health_interval_ms : Int32
  health_retries : Int32
  log_retain : Int32
  merge_logs : Bool
  log_time : Bool
  log_compress : Bool
  proxy_port : Int32
  proxy_base_port : Int32
  proxy_max_conns : Int32
  proxy_idle_ms : Int32
  drain_timeout_ms : Int32
  wait_ready : Bool
  webhook_url : String
  alert_cmd : String
  instances : Array[InstanceInfo]
}

///|
#derive(ToJson, FromJson)
pub(all) struct ApiResponse {
  ok : Bool
  message : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct AppsResponse {
  ok : Bool
  now_ms : Int64
  daemon_pid : Int32
  apps : Array[AppInfo]
}

///|
#derive(ToJson, FromJson)
pub(all) struct SavedInstance {
  desired_running : Bool
  status : String
}

///|
#derive(ToJson, FromJson)
pub(all) struct SavedState {
  apps : Array[StartRequest]
  instance_states : Map[String, Array[SavedInstance]]?
}

///|
pub fn parse_start_request(raw : Bytes) -> StartRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
pub fn parse_name_request(raw : Bytes) -> NameRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
pub fn parse_flush_request(raw : Bytes) -> FlushRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
pub fn parse_scale_request(raw : Bytes) -> ScaleRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
pub fn parse_reload_request(raw : Bytes) -> ReloadRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
pub fn parse_ready_request(raw : Bytes) -> ReadyRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  @json.from_json(json)
}

///|
/// Parse ApplyRequest, also accepting legacy raw StartRequest JSON with default wait_ms=300.
pub fn parse_apply_request(raw : Bytes) -> ApplyRequest raise {
  let text = @utf8.decode(raw)
  let json = @json.parse(text)
  match json {
    Object(obj) =>
      match obj.get("app") {
        Some(_) => @json.from_json(json)
        None => {
          let app : StartRequest = @json.from_json(json)
          { app, wait_ms: 300, }
        }
      }
    _ => @json.from_json(json)
  }
}
