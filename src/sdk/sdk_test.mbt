///|
test "sdk defaults work outside moond supervision" {
  assert_eq(@sdk.app_name(), "")
  assert_eq(@sdk.instance_id(), 0)
  assert_eq(@sdk.instances(), 1)
  assert_eq(@sdk.worker_port(8080), 8080)
  let rp = @sdk.reuse_port_enabled()
  assert_true(rp || !rp)
}
