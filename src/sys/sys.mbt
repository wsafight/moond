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
