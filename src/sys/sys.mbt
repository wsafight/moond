///|
extern "C" fn moond_getpid() -> Int32 = "moond_getpid"

///|
extern "C" fn moond_setsid() -> Int32 = "moond_setsid"

///|
extern "C" fn moond_kill(pid : Int32, sig : Int32) -> Int32 = "moond_kill"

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
