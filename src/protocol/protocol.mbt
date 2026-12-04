///|
pub const DEFAULT_PORT : Int32 = 19876

///|
pub const DEFAULT_MAX_RESTARTS : Int32 = 15

///|
pub const DEFAULT_RESTART_DELAY_MS : Int32 = 1000

///|
pub const DEFAULT_MIN_UPTIME_MS : Int64 = 10_000L

///|
pub const DEFAULT_MAX_LOG_BYTES : Int64 = 10_485_760L

///|
pub const DEFAULT_WATCH_DELAY_MS : Int32 = 500

///|
pub fn moond_home() -> String {
  match @env.get_env_var("MOOND_HOME") {
    Some(dir) if dir.length() > 0 => dir
    _ =>
      match @env.get_env_var("HOME") {
        Some(home) if home.length() > 0 => "\{home}/.moond"
        _ => ".moond"
      }
  }
}

///|
pub fn moond_port() -> Int32 {
  match @env.get_env_var("MOOND_PORT") {
    Some(s) if s.length() > 0 =>
      @string.parse_int(s) catch {
        _ => DEFAULT_PORT
      }
    _ => DEFAULT_PORT
  }
}

///|
pub fn logs_dir(home : String) -> String {
  "\{home}/logs"
}

///|
pub fn daemon_pid_file(home : String) -> String {
  "\{home}/daemon.pid"
}

///|
pub fn daemon_log_file(home : String) -> String {
  "\{home}/daemon.log"
}

///|
pub fn daemon_token_file(home : String) -> String {
  "\{home}/token"
}

///|
pub fn state_file(home : String) -> String {
  "\{home}/state.json"
}

///|
pub fn out_log_path(home : String, name : String, idx : Int32) -> String {
  "\{home}/logs/\{name}-\{idx}.out.log"
}

///|
pub fn err_log_path(home : String, name : String, idx : Int32) -> String {
  "\{home}/logs/\{name}-\{idx}.err.log"
}

///|
pub fn daemon_base_url(port : Int32) -> String {
  "http://127.0.0.1:\{port}"
}

///|
fn hex_nibble(v : Int32) -> Char {
  let digits = "0123456789abcdef"
  digits[v].to_int().unsafe_to_char()
}

///|
pub fn generate_token() -> String {
  match @env.rand(24) {
    Some(bytes) => {
      let buf = StringBuilder()
      for i = 0; i < bytes.length(); i = i + 1 {
        let b = bytes[i].to_int()
        buf.write_char(hex_nibble((b >> 4) & 0xf))
        buf.write_char(hex_nibble(b & 0xf))
      }
      buf.to_string()
    }
    None => "moond-\{@env.now()}"
  }
}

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
pub(all) struct InstanceInfo {
  id : Int32
  pid : Int32
  status : String
  restarts : Int32
  started_at : Int64
  exit_code : Int32
  rss_bytes : Int64
  cpu_ms : Int64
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
pub(all) struct SavedState {
  apps : Array[StartRequest]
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
fn json_str_or(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default
  }
}

///|
fn json_int_or(obj : Map[String, Json], key : String, default : Int32) -> Int32 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
  }
}

///|
fn json_int64_or(
  obj : Map[String, Json],
  key : String,
  default : Int64,
) -> Int64 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int64()
    _ => default
  }
}

///|
fn json_str_array_or(obj : Map[String, Json], key : String) -> Array[String] {
  let res : Array[String] = []
  match obj.get(key) {
    Some(Array(items)) =>
      for item in items {
        match item {
          String(s) => res.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  res
}

///|
fn json_env_map_or(
  obj : Map[String, Json],
  key : String,
) -> Map[String, String] {
  let res : Map[String, String] = Map([])
  match obj.get(key) {
    Some(Object(map)) =>
      for k, v in map {
        match v {
          String(s) => res[k] = s
          _ => ()
        }
      }
    _ => ()
  }
  res
}

///|
fn json_watch_paths(
  obj : Map[String, Json],
  default_target : String,
) -> Array[String] {
  match obj.get("watch") {
    Some(True) => [default_target]
    Some(String(s)) if s.length() > 0 => [s]
    Some(Array(items)) => {
      let res : Array[String] = []
      for item in items {
        match item {
          String(s) if s.length() > 0 => res.push(s)
          _ => ()
        }
      }
      res
    }
    _ => []
  }
}

///|
/// Parse a declarative moond.json config file into StartRequest list.
/// Supports optional fields, watch configuration, and `env_<profile>` overrides.
pub fn parse_config_json(
  text : String,
  default_cwd : String,
  env_profile~ : String = "",
) -> Array[StartRequest] raise {
  let root = @json.parse(text)
  let apps_json : Array[Json] = match root {
    Object(obj) =>
      match obj.get("apps") {
        Some(Array(arr)) => arr
        _ => fail("config json must contain an 'apps' array")
      }
    Array(arr) => arr
    _ => fail("config json must be an object with 'apps' or an array")
  }
  let reqs : Array[StartRequest] = []
  for item in apps_json {
    match item {
      Object(obj) => {
        let name = json_str_or(obj, "name", "")
        let cmd = json_str_or(obj, "cmd", "")
        if cmd.length() == 0 {
          fail("app entry missing 'cmd'")
        }
        let resolved_name = if name.length() > 0 { name } else { cmd }
        let cwd = json_str_or(obj, "cwd", default_cwd)
        let env = json_env_map_or(obj, "env")
        if env_profile.length() > 0 {
          let profile_env = json_env_map_or(obj, "env_\{env_profile}")
          for k, v in profile_env {
            env[k] = v
          }
        }
        reqs.push({
          name: resolved_name,
          cmd,
          args: json_str_array_or(obj, "args"),
          cwd,
          env,
          instances: json_int_or(obj, "instances", 1),
          max_restarts: json_int_or(obj, "max_restarts", DEFAULT_MAX_RESTARTS),
          restart_delay_ms: json_int_or(
            obj,
            "restart_delay_ms",
            DEFAULT_RESTART_DELAY_MS,
          ),
          min_uptime_ms: json_int64_or(
            obj,
            "min_uptime_ms",
            DEFAULT_MIN_UPTIME_MS,
          ),
          max_log_bytes: json_int64_or(
            obj,
            "max_log_bytes",
            DEFAULT_MAX_LOG_BYTES,
          ),
          watch: json_watch_paths(obj, cwd),
          ignore_watch: json_str_array_or(obj, "ignore_watch"),
          watch_delay_ms: json_int_or(
            obj,
            "watch_delay_ms",
            DEFAULT_WATCH_DELAY_MS,
          ),
        })
      }
      _ => fail("each entry in 'apps' must be a JSON object")
    }
  }
  reqs
}
