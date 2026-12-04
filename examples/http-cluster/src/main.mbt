///|
async fn main {
  @signal.set_global_cancellation_signals([@signal.SIGINT, @signal.SIGTERM])
  let app_name = @env.get_env_var("MOOND_APP_NAME").unwrap_or("http-cluster")
  let instance_id = @env.get_env_var("MOOND_INSTANCE_ID").unwrap_or("0")
  let total = @env.get_env_var("MOOND_INSTANCES").unwrap_or("1")
  let base_port = match @env.get_env_var("PORT") {
    Some(s) => @string.parse_int(s) catch { _ => 8080 }
    None => 8080
  }
  let reuse_port = match @env.get_env_var("REUSE_PORT") {
    Some("1") | Some("true") => true
    _ => false
  }
  let id_num = @string.parse_int(instance_id) catch { _ => 0 }
  // Linux with REUSE_PORT=1 shares one port via kernel SO_REUSEPORT;
  // on macOS/dev, offset port by MOOND_INSTANCE_ID so multiple workers can run side by side.
  let port = if reuse_port { base_port } else { base_port + id_num }
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  let tcp_server = @socket.TcpServer::TcpServer(
    addr,
    reuse_addr=true,
    reuse_port_lb=reuse_port,
  )
  println(
    "[\{app_name}-\{instance_id}/\{total}] listening on http://127.0.0.1:\{port} (reuse_port_lb=\{reuse_port})",
  )
  tcp_server.run_forever(allow_failure=true, async fn(tcp) {
    let conn = @http.ServerConnection::ServerConnection(tcp)
    defer conn.close()
    let req = conn.read_request()
    conn.skip_request_body() catch {
      _ => ()
    }
    let headers : Map[@http.CaseInsensitiveString, String] = Map([])
    headers[@http.CaseInsensitiveString("content-type")] = "application/json; charset=utf-8"
    headers[@http.CaseInsensitiveString("x-moond-worker")] = instance_id
    conn.send_response(200, "OK", extra_headers=headers)
    let payload = "{\"app\":\"\{app_name}\",\"worker\":\{instance_id},\"total\":\{total},\"path\":\"\{req.path}\",\"port\":\{port}}\n"
    conn.write(@utf8.encode(payload))
    conn.end_response()
  })
}
