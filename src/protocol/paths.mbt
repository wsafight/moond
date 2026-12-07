///|
pub const VERSION : String = "0.2.1"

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
pub const DEFAULT_HEALTH_TIMEOUT_MS : Int32 = 3000

///|
pub const DEFAULT_WATCH_INTERVAL_MS : Int32 = 500

///|
pub const DEFAULT_DRAIN_TIMEOUT_MS : Int32 = 5000

///|
pub const DEFAULT_PROXY_IDLE_MS : Int32 = 60_000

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
pub fn socket_file(home : String) -> String {
  "\{home}/moond.sock"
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
/// Validate app name to prevent reserved names, path traversal, or selector ambiguity.
/// Allowed characters: ASCII letters, digits, '.', '_', '-'. Cannot be "." or "..".
pub fn validate_app_name(name : String) -> String? {
  if name.length() == 0 {
    return Some("app name cannot be empty")
  }
  if name == "all" {
    return Some("app name 'all' is reserved")
  }
  if name == "." || name == ".." {
    return Some("app name cannot be '.' or '..'")
  }
  for i = 0; i < name.length(); i = i + 1 {
    let ch = name[i].to_int()
    let ok = (ch >= 'a'.to_int() && ch <= 'z'.to_int()) ||
      (ch >= 'A'.to_int() && ch <= 'Z'.to_int()) ||
      (ch >= '0'.to_int() && ch <= '9'.to_int()) ||
      ch == '-'.to_int() ||
      ch == '_'.to_int() ||
      ch == '.'.to_int()
    if !ok {
      return Some(
        "invalid app name '\{name}': only ASCII letters, digits, '.', '_', '-' are allowed",
      )
    }
  }
  None
}

///|
/// Constant-time string comparison to avoid timing leaks when checking bearer tokens.
pub fn constant_time_eq(a : String, b : String) -> Bool {
  let len_a = a.length()
  let len_b = b.length()
  let mut diff = len_a ^ len_b
  let min_len = if len_a < len_b { len_a } else { len_b }
  for i = 0; i < min_len; i = i + 1 {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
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
