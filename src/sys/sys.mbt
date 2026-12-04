///|
extern "C" fn moond_getpid() -> Int32 = "moond_getpid"

///|
extern "C" fn moond_setsid() -> Int32 = "moond_setsid"

///|
extern "C" fn moond_kill(pid : Int32, sig : Int32) -> Int32 = "moond_kill"

///|
extern "C" fn moond_kill_group(pid : Int32, sig : Int32) -> Int32 = "moond_kill_group"

///|
extern "C" fn moond_process_rss_bytes(pid : Int32) -> Int64 = "moond_process_rss_bytes"

///|
extern "C" fn moond_process_cpu_ms(pid : Int32) -> Int64 = "moond_process_cpu_ms"

///|
extern "C" fn moond_platform() -> Int32 = "moond_platform"

///|
pub fn getpid() -> Int32 {
  moond_getpid()
}

///|
/// Detach current process into a new session (Unix daemonize helper).
pub fn setsid() -> Int32 {
  moond_setsid()
}

///|
/// Send OS signal to pid. Returns 0 on success, -1 on failure.
pub fn kill(pid : Int32, sig : Int32) -> Int32 {
  moond_kill(pid, sig)
}

///|
/// Send OS signal to process group when pid is a distinct group leader, else pid.
pub fn kill_group(pid : Int32, sig : Int32) -> Int32 {
  moond_kill_group(pid, sig)
}

///|
/// Query resident memory (RSS) in bytes for a running process. Returns 0 if unavailable.
pub fn process_rss_bytes(pid : Int32) -> Int64 {
  moond_process_rss_bytes(pid)
}

///|
/// Query cumulative user+system CPU time in milliseconds. Returns 0 if unavailable.
pub fn process_cpu_ms(pid : Int32) -> Int64 {
  moond_process_cpu_ms(pid)
}

///|
/// Detect host OS: "linux", "macos", or "windows".
pub fn platform_name() -> String {
  match moond_platform() {
    1 => "macos"
    2 => "windows"
    _ => "linux"
  }
}

///|
/// Check whether a process with `pid` is still alive.
pub fn is_alive(pid : Int32) -> Bool {
  if pid <= 0 {
    return false
  }
  moond_kill(pid, 0) == 0
}

///|
pub const SIGTERM : Int32 = 15

///|
pub const SIGKILL : Int32 = 9

///|
pub const SIGHUP : Int32 = 1

///|
extern "C" fn moond_local_time_part(kind : Int32) -> Int32 = "moond_local_time_part"

///|
extern "C" fn moond_unix_seconds() -> Int64 = "moond_unix_seconds"

///|
/// Return local time component:
/// 0=year, 1=month(1..12), 2=day(1..31), 3=hour(0..23), 4=minute(0..59), 5=second(0..59), 6=dow(0..6, Sun=0).
pub fn local_time_part(kind : Int32) -> Int32 {
  moond_local_time_part(kind)
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    "\{n}"
  }
}

///|
let cached_ts_sec : Ref[Int64] = { val: -1L, }

///|
let cached_ts_str : Ref[String] = { val: "", }

///|
/// Format current local time as "YYYY-MM-DD HH:MM:SS" (cached per second).
pub fn local_timestamp() -> String {
  let sec = moond_unix_seconds()
  if sec == cached_ts_sec.val && cached_ts_str.val.length() > 0 {
    return cached_ts_str.val
  }
  let y = local_time_part(0)
  let mo = pad2(local_time_part(1))
  let d = pad2(local_time_part(2))
  let h = pad2(local_time_part(3))
  let mi = pad2(local_time_part(4))
  let s = pad2(local_time_part(5))
  let formatted = "\{y}-\{mo}-\{d} \{h}:\{mi}:\{s}"
  cached_ts_sec.val = sec
  cached_ts_str.val = formatted
  formatted
}
