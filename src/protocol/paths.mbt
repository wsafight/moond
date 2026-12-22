///|
pub const VERSION : String = "0.2.2"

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
fn nonempty_env(key : String) -> String? {
  match @env.get_env_var(key) {
    Some(value) if value.length() > 0 => Some(value)
    _ => None
  }
}

///|
pub fn moond_home() -> String {
  match nonempty_env("MOOND_HOME") {
    Some(dir) => dir
    None =>
      match nonempty_env("USERPROFILE") {
        Some(profile) => "\{profile}/.moond"
        None =>
          match (nonempty_env("HOMEDRIVE"), nonempty_env("HOMEPATH")) {
            (Some(drive), Some(path)) => "\{drive}\{path}/.moond"
            _ =>
              match nonempty_env("HOME") {
                Some(home) => "\{home}/.moond"
                None => ".moond"
              }
          }
      }
  }
}

///|
#cfg(platform="windows")
fn host_is_windows() -> Bool {
  true
}

///|
#cfg(not(platform="windows"))
fn host_is_windows() -> Bool {
  false
}

///|
fn is_path_separator(ch : Int32, windows : Bool) -> Bool {
  ch == '/'.to_int() || (windows && ch == '\\'.to_int())
}

///|
fn path_separator(windows : Bool) -> String {
  if windows {
    "\\"
  } else {
    "/"
  }
}

///|
fn is_ascii_letter(ch : Int32) -> Bool {
  (ch >= 'a'.to_int() && ch <= 'z'.to_int()) ||
  (ch >= 'A'.to_int() && ch <= 'Z'.to_int())
}

///|
/// Return true for rooted Unix paths and Windows drive/UNC-rooted paths.
/// The explicit platform argument keeps both flavors testable on any host.
pub fn is_absolute_path_for(path : String, windows~ : Bool) -> Bool {
  if path.length() > 0 && is_path_separator(path[0].to_int(), windows) {
    return true
  }
  windows &&
  path.length() >= 3 &&
  is_ascii_letter(path[0].to_int()) &&
  path[1].to_int() == ':'.to_int() &&
  is_path_separator(path[2].to_int(), true)
}

///|
pub fn is_absolute_path(path : String) -> Bool {
  is_absolute_path_for(path, windows=host_is_windows())
}

///|
/// Return a canonical `\\server\share` prefix and the position just after the
/// share when the path begins with a valid Windows UNC root.
fn windows_unc_root(path : String) -> (String, Int32)? {
  let mut i = 2
  while i < path.length() && is_path_separator(path[i].to_int(), true) {
    i = i + 1
  }
  let server_start = i
  while i < path.length() && !is_path_separator(path[i].to_int(), true) {
    i = i + 1
  }
  if i == server_start || i >= path.length() {
    return None
  }
  let server = path[server_start:i].to_owned()
  while i < path.length() && is_path_separator(path[i].to_int(), true) {
    i = i + 1
  }
  if i >= path.length() {
    return None
  }
  let share_start = i
  while i < path.length() && !is_path_separator(path[i].to_int(), true) {
    i = i + 1
  }
  if i == share_start {
    return None
  }
  let share = path[share_start:i].to_owned()
  let mut root = "\\\\"
  root = root + server + "\\" + share
  Some((root, i))
}

///|
/// Lexically normalize '.' and '..' segments without touching the filesystem.
/// Unix treats '\\' as an ordinary filename character; Windows accepts both
/// slash styles and keeps a UNC server/share prefix as the traversal root.
pub fn normalize_path_for(path : String, windows~ : Bool) -> String {
  let mut prefix = ""
  let mut rooted = false
  let mut unc_root = false
  let mut double_root = false
  let mut i = 0
  if windows &&
    path.length() >= 2 &&
    is_ascii_letter(path[0].to_int()) &&
    path[1].to_int() == ':'.to_int() {
    prefix = path[:2].to_owned()
    i = 2
    if i < path.length() && is_path_separator(path[i].to_int(), true) {
      rooted = true
      i = i + 1
    }
  } else if path.length() > 0 && is_path_separator(path[0].to_int(), windows) {
    rooted = true
    i = 1
    if windows && path.length() > 1 && is_path_separator(path[1].to_int(), true) {
      match windows_unc_root(path) {
        Some((root, end)) => {
          prefix = root
          i = end
          unc_root = true
        }
        None => {
          double_root = true
          while i < path.length() && is_path_separator(path[i].to_int(), true) {
            i = i + 1
          }
        }
      }
    }
  }
  let segments : Array[String] = []
  let mut start = i
  let mut j = i
  while j <= path.length() {
    if j == path.length() || is_path_separator(path[j].to_int(), windows) {
      if j > start {
        let segment = path[start:j].to_owned()
        if segment == "." {
          ()
        } else if segment == ".." {
          if segments.length() > 0 && segments[segments.length() - 1] != ".." {
            segments.pop() |> ignore
          } else if !rooted {
            segments.push(segment)
          }
        } else {
          segments.push(segment)
        }
      }
      start = j + 1
    }
    j = j + 1
  }
  let separator = path_separator(windows)
  let buf = StringBuilder()
  buf.write_string(prefix)
  if rooted {
    if double_root {
      buf.write_string(separator)
      buf.write_string(separator)
    } else if !unc_root || segments.length() > 0 {
      buf.write_string(separator)
    }
  }
  for index = 0; index < segments.length(); index = index + 1 {
    if index > 0 {
      buf.write_string(separator)
    }
    buf.write_string(segments[index])
  }
  let result = buf.to_string()
  if result.length() == 0 {
    "."
  } else {
    result
  }
}

///|
pub fn normalize_path(path : String) -> String {
  normalize_path_for(path, windows=host_is_windows())
}

///|
/// Resolve a working directory against base. Absolute inputs are preserved;
/// relative paths are joined to base and lexically normalized.
pub fn resolve_cwd_for(base : String, cwd : String, windows~ : Bool) -> String {
  if is_absolute_path_for(cwd, windows~) {
    cwd
  } else {
    let actual_base = if base.length() == 0 { "." } else { base }
    let separator = path_separator(windows)
    normalize_path_for("\{actual_base}\{separator}\{cwd}", windows~)
  }
}

///|
pub fn resolve_cwd(base : String, cwd : String) -> String {
  resolve_cwd_for(base, cwd, windows=host_is_windows())
}

///|
/// Return the lexical parent directory of a config file path.
pub fn config_dirname_for(path : String, windows~ : Bool) -> String {
  let normalized = normalize_path_for(path, windows~)
  let mut last_separator = -1
  for i = 0; i < normalized.length(); i = i + 1 {
    if is_path_separator(normalized[i].to_int(), windows) {
      last_separator = i
    }
  }
  if last_separator < 0 {
    "."
  } else if last_separator == 0 {
    normalized[:1].to_owned()
  } else if windows &&
    last_separator == 2 &&
    normalized.length() >= 2 &&
    normalized[1].to_int() == ':'.to_int() {
    normalized[:3].to_owned()
  } else {
    if windows {
      match windows_unc_root(normalized) {
        Some((root, root_end)) if last_separator < root_end => return root
        _ => ()
      }
    }
    normalized[:last_separator].to_owned()
  }
}

///|
pub fn config_dirname(path : String) -> String {
  config_dirname_for(path, windows=host_is_windows())
}

///|
/// Extract an executable name using the selected platform's separators.
/// Windows also strips a leading drive prefix from the final component.
pub fn command_basename_for(cmd : String, windows~ : Bool) -> String {
  let mut end = cmd.length()
  while end > 0 && is_path_separator(cmd[end - 1].to_int(), windows) {
    end = end - 1
  }
  if end == 0 {
    return "app"
  }
  let mut last_separator = -1
  for i = 0; i < end; i = i + 1 {
    if is_path_separator(cmd[i].to_int(), windows) {
      last_separator = i
    }
  }
  let start = last_separator + 1
  let mut name = cmd[start:end].to_owned()
  if windows &&
    name.length() >= 2 &&
    is_ascii_letter(name[0].to_int()) &&
    name[1].to_int() == ':'.to_int() {
    name = name[2:].to_owned()
  }
  if name.length() == 0 {
    "app"
  } else {
    name
  }
}

///|
pub fn command_basename(cmd : String) -> String {
  command_basename_for(cmd, windows=host_is_windows())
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
