///|
extern "C" fn moond_getpid() -> Int32 = "moond_getpid"

///|
extern "C" fn moond_setsid() -> Int32 = "moond_setsid"

///|
extern "C" fn moond_kill(pid : Int32, sig : Int32) -> Int32 = "moond_kill"

///|
extern "C" fn moond_kill_group(pid : Int32, sig : Int32) -> Int32 = "moond_kill_group"

///|
extern "C" fn moond_process_group_alive(pid : Int32) -> Int32 = "moond_process_group_alive"

///|
#borrow(data)
extern "C" fn moond_exec_process(data : Bytes, count : Int32) -> Unit = "moond_exec_process"

///|
extern "C" fn moond_current_exe_bytes() -> Bytes = "moond_current_exe_bytes"

///|
/// Replace the current process with `argv[0]` and its arguments after placing
/// it in its own process group. Used by the hidden worker launch path on Unix.
pub fn exec_process(args : ArrayView[String]) -> Unit {
  let packed = StringBuilder()
  for arg in args {
    packed.write_string(arg)
    packed.write_char('\u0000')
  }
  moond_exec_process(@utf8.encode(packed.to_string()), args.length())
}

///|
/// Absolute path to the current executable, or an empty string if unavailable.
pub fn current_exe_path() -> String {
  @utf8.decode(moond_current_exe_bytes()) catch {
    _ => ""
  }
}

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
/// Whether any process in the managed worker's process group is still alive.
/// On Windows this probes the root process; tree termination is recursive.
pub fn process_group_alive(pid : Int32) -> Bool {
  pid > 0 && moond_process_group_alive(pid) == 1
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
extern "C" fn moond_local_time_packed() -> Int64 = "moond_local_time_packed"

///|
extern "C" fn moond_unix_seconds() -> Int64 = "moond_unix_seconds"

///|
pub(all) struct LocalTime {
  year : Int32
  month : Int32
  day : Int32
  hour : Int32
  minute : Int32
  second : Int32
  dow : Int32
}

///|
/// Return an atomic snapshot of the current local time (single time() + localtime_r call).
pub fn local_time() -> LocalTime {
  let packed = moond_local_time_packed().reinterpret_as_uint64()
  {
    year: ((packed >> 29) & 0xFFFFUL).to_int(),
    month: ((packed >> 25) & 0xFUL).to_int(),
    day: ((packed >> 20) & 0x1FUL).to_int(),
    hour: ((packed >> 15) & 0x1FUL).to_int(),
    minute: ((packed >> 9) & 0x3FUL).to_int(),
    second: ((packed >> 3) & 0x3FUL).to_int(),
    dow: (packed & 0x7UL).to_int(),
  }
}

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
/// Format current local time as "YYYY-MM-DD HH:MM:SS" (atomic snapshot, cached per second).
pub fn local_timestamp() -> String {
  let sec = moond_unix_seconds()
  if sec == cached_ts_sec.val && cached_ts_str.val.length() > 0 {
    return cached_ts_str.val
  }
  let t = local_time()
  let y = t.year
  let mo = pad2(t.month)
  let d = pad2(t.day)
  let h = pad2(t.hour)
  let mi = pad2(t.minute)
  let s = pad2(t.second)
  let formatted = "\{y}-\{mo}-\{d} \{h}:\{mi}:\{s}"
  cached_ts_sec.val = sec
  cached_ts_str.val = formatted
  formatted
}

///|
#borrow(sock_path)
extern "C" fn moond_uds_start_bridge(
  sock_path : Bytes,
  tcp_port : Int32,
) -> Int32 = "moond_uds_start_bridge"

///|
#borrow(sock_path)
extern "C" fn moond_uds_stop_bridge(sock_path : Bytes) -> Unit = "moond_uds_stop_bridge"

///|
fn to_cstr(s : String) -> Bytes {
  @utf8.encode("\{s}\u{00}")
}

///|
/// Start a 0600-permission Unix Domain Socket bridge forwarding to 127.0.0.1:tcp_port.
pub fn uds_start_bridge(sock_path : String, tcp_port : Int32) -> Bool {
  moond_uds_start_bridge(to_cstr(sock_path), tcp_port) == 0
}

///|
/// Stop the Unix Domain Socket bridge and unlink the socket path.
pub fn uds_stop_bridge(sock_path : String) -> Unit {
  moond_uds_stop_bridge(to_cstr(sock_path))
}

///|
#borrow(paths_nl)
extern "C" fn moond_watch_poll(paths_nl : Bytes) -> Int32 = "moond_watch_poll"

///|
/// Poll OS-native file events (kqueue on macOS, inotify on Linux) for newline-separated paths.
/// Returns 1 if events occurred (or watcher initialized), 0 if idle, -1 if unsupported.
pub fn watch_poll(paths : Array[String]) -> Int32 {
  if paths.length() == 0 {
    return -1
  }
  let sb = StringBuilder()
  for i = 0; i < paths.length(); i = i + 1 {
    if i > 0 {
      sb.write_char('\n')
    }
    sb.write_string(paths[i])
  }
  moond_watch_poll(to_cstr(sb.to_string()))
}

///|
extern "C" fn moond_tty_enable_raw() -> Int32 = "moond_tty_enable_raw"

///|
extern "C" fn moond_tty_restore() -> Unit = "moond_tty_restore"

///|
extern "C" fn moond_tty_read_key() -> Int32 = "moond_tty_read_key"

///|
pub fn tty_enable_raw() -> Bool {
  moond_tty_enable_raw() != 0
}

///|
pub fn tty_restore() -> Unit {
  moond_tty_restore()
}

///|
/// Non-blocking single key read in raw mode (returns 0 if no key pressed).
pub fn tty_read_key() -> Int32 {
  moond_tty_read_key()
}
