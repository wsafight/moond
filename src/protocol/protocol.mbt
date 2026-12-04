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
pub const DEFAULT_KILL_TIMEOUT_MS : Int32 = 3000

///|
pub const DEFAULT_LOG_RETAIN : Int32 = 3

///|
pub const DEFAULT_HEALTH_INTERVAL_MS : Int32 = 5000

///|
pub const DEFAULT_HEALTH_RETRIES : Int32 = 3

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
pub fn merged_out_log_path(home : String, name : String) -> String {
  "\{home}/logs/\{name}.out.log"
}

///|
pub fn merged_err_log_path(home : String, name : String) -> String {
  "\{home}/logs/\{name}.err.log"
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
  cpu_tenths : Int32
  health_status : String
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
fn json_bool_or(obj : Map[String, Json], key : String, default : Bool) -> Bool {
  match obj.get(key) {
    Some(True) => true
    Some(False) => false
    _ => default
  }
}

///|
/// Parse human-readable memory size like "512M", "512MB", "1G", "256K", or raw bytes.
pub fn parse_memory_bytes(raw : String) -> Int64? {
  let s = raw.trim().to_owned()
  if s.length() == 0 {
    return None
  }
  let upper = s.to_upper()
  let (num_str, mult) : (String, Int64) = if upper.has_suffix("GB") {
    (upper[:upper.length() - 2].to_owned(), 1024L * 1024L * 1024L)
  } else if upper.has_suffix("G") {
    (upper[:upper.length() - 1].to_owned(), 1024L * 1024L * 1024L)
  } else if upper.has_suffix("MB") {
    (upper[:upper.length() - 2].to_owned(), 1024L * 1024L)
  } else if upper.has_suffix("M") {
    (upper[:upper.length() - 1].to_owned(), 1024L * 1024L)
  } else if upper.has_suffix("KB") {
    (upper[:upper.length() - 2].to_owned(), 1024L)
  } else if upper.has_suffix("K") {
    (upper[:upper.length() - 1].to_owned(), 1024L)
  } else if upper.has_suffix("B") {
    (upper[:upper.length() - 1].to_owned(), 1L)
  } else {
    (upper, 1L)
  }
  let n = @string.parse_int64(num_str.trim().to_owned()) catch {
    _ => return None
  }
  if n <= 0L {
    None
  } else {
    Some(n * mult)
  }
}

///|
/// Parse target selector such as "api", "all", or "api:0" into (app_name, optional_instance_id).
pub fn parse_target(target : String) -> (String, Int32?) {
  match target.rev_find(":") {
    Some(idx) if idx > 0 && idx + 1 < target.length() => {
      let id_part = target[idx + 1:].to_owned()
      let parsed_id : Int32? = Some(@string.parse_int(id_part)) catch {
        _ => None
      }
      match parsed_id {
        Some(id) if id >= 0 => (target[:idx].to_owned(), Some(id))
        _ => (target, None)
      }
    }
    _ => (target, None)
  }
}

///|
fn cron_field_matches(field : String, value : Int32) -> Bool {
  if field == "*" {
    return true
  }
  for part_view in field.split(",") {
    let part = part_view.to_owned().trim().to_owned()
    if part.length() == 0 {
      continue
    }
    let (range_part, step) : (String, Int32) = match part.find("/") {
      Some(slash_idx) => {
        let step_str = part[slash_idx + 1:].to_owned()
        let parsed_step = @string.parse_int(step_str) catch { _ => 0 }
        if parsed_step <= 0 {
          continue
        }
        (part[:slash_idx].to_owned(), parsed_step)
      }
      None => (part, 1)
    }
    if range_part == "*" {
      if value % step == 0 {
        return true
      }
      continue
    }
    match range_part.find("-") {
      Some(dash_idx) => {
        let lo = @string.parse_int(range_part[:dash_idx].to_owned()) catch {
          _ => continue
        }
        let hi = @string.parse_int(range_part[dash_idx + 1:].to_owned()) catch {
          _ => continue
        }
        if value >= lo && value <= hi && (value - lo) % step == 0 {
          return true
        }
      }
      None => {
        let exact = @string.parse_int(range_part) catch { _ => continue }
        if exact == value {
          return true
        }
      }
    }
  }
  false
}

///|
/// Match a standard 5-field cron expression ("min hour dom month dow").
pub fn cron_matches(
  expr : String,
  minute : Int32,
  hour : Int32,
  dom : Int32,
  month : Int32,
  dow : Int32,
) -> Bool {
  let parts : Array[String] = []
  for tok in expr.trim().to_owned().split(" ") {
    let s = tok.to_owned().trim().to_owned()
    if s.length() > 0 {
      parts.push(s)
    }
  }
  if parts.length() != 5 {
    return false
  }
  cron_field_matches(parts[0], minute) &&
  cron_field_matches(parts[1], hour) &&
  cron_field_matches(parts[2], dom) &&
  cron_field_matches(parts[3], month) &&
  (
    cron_field_matches(parts[4], dow) ||
    (dow == 0 && cron_field_matches(parts[4], 7))
  )
}

///|
fn json_memory_bytes_or(obj : Map[String, Json], key : String) -> Int64 {
  match obj.get(key) {
    Some(String(s)) => parse_memory_bytes(s).unwrap_or(0L)
    Some(Number(n, ..)) => if n > 0.0 { n.to_int64() } else { 0L }
    _ => 0L
  }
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
          kill_timeout_ms: json_int_or(
            obj,
            "kill_timeout_ms",
            DEFAULT_KILL_TIMEOUT_MS,
          ),
          max_memory_bytes: {
            let m = json_memory_bytes_or(obj, "max_memory_restart")
            if m > 0L {
              m
            } else {
              json_memory_bytes_or(obj, "max_memory_bytes")
            }
          },
          cron_restart: json_str_or(obj, "cron_restart", ""),
          health_url: json_str_or(obj, "health_url", ""),
          health_tcp: json_str_or(obj, "health_tcp", ""),
          health_interval_ms: json_int_or(
            obj,
            "health_interval_ms",
            DEFAULT_HEALTH_INTERVAL_MS,
          ),
          health_retries: json_int_or(
            obj,
            "health_retries",
            DEFAULT_HEALTH_RETRIES,
          ),
          log_retain: json_int_or(obj, "log_retain", DEFAULT_LOG_RETAIN),
          merge_logs: json_bool_or(obj, "merge_logs", false),
          log_time: json_bool_or(
            obj,
            "log_time",
            json_bool_or(obj, "time", false),
          ),
        })
      }
      _ => fail("each entry in 'apps' must be a JSON object")
    }
  }
  reqs
}
