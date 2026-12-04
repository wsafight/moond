///|
/// Return the managed application name injected by moond (or "" if unmanaged).
pub fn app_name() -> String {
  @env.get_env_var("MOOND_APP_NAME").unwrap_or("")
}

///|
/// Return the zero-based instance ID injected by moond (defaults to 0).
pub fn instance_id() -> Int32 {
  match @env.get_env_var("MOOND_INSTANCE_ID") {
    Some(s) if s.length() > 0 =>
      @string.parse_int(s) catch {
        _ => 0
      }
    _ => 0
  }
}

///|
/// Return the total instance count injected by moond (defaults to 1).
pub fn instances() -> Int32 {
  match @env.get_env_var("MOOND_INSTANCES") {
    Some(s) if s.length() > 0 =>
      @string.parse_int(s) catch {
        _ => 1
      }
    _ => 1
  }
}

///|
/// Return the listen port for this worker, checking MOOND_WORKER_PORT, then PORT,
/// then falling back to `default_port`.
pub fn worker_port(default_port : Int32) -> Int32 {
  match @env.get_env_var("MOOND_WORKER_PORT") {
    Some(s) if s.length() > 0 =>
      return @string.parse_int(s) catch { _ => default_port }
    _ => ()
  }
  match @env.get_env_var("PORT") {
    Some(s) if s.length() > 0 =>
      return @string.parse_int(s) catch { _ => default_port }
    _ => ()
  }
  default_port
}

///|
/// Return true when SO_REUSEPORT multi-worker load balancing is supported natively (Linux).
pub fn reuse_port_enabled() -> Bool {
  @sys.platform_name() == "linux"
}

///|
/// Notify the supervising moond daemon that this worker instance is ready to serve traffic.
/// Used together with `moond start --wait-ready`.
pub async fn notify_ready() -> Bool {
  let url = match @env.get_env_var("MOOND_READY_URL") {
    Some(u) if u.length() > 0 => u
    _ => return false
  }
  let token = @env.get_env_var("MOOND_READY_TOKEN").unwrap_or("")
  let name = app_name()
  if name.length() == 0 {
    return false
  }
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  if token.length() > 0 {
    headers[@http.CaseInsensitiveString("authorization")] = "Bearer \{token}"
  }
  let payload : Map[String, Json] = Map([])
  payload["name"] = Json::string(name)
  payload["id"] = Json::number(instance_id().to_double())
  let res : Result[(@http.ResponseHeader, @http.MessageBody), Error] = Ok(
    @http.post_json(url, Json::object(payload), headers~),
  ) catch {
    e => Err(e)
  }
  match res {
    Ok((hdr, _)) => hdr.code >= 200 && hdr.code < 300
    Err(_) => false
  }
}
