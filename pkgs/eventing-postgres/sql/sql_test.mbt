///|
test "sql subpackage links moonrockz/eventing on all targets" {
  assert_eq(@sql.core_version(), @eventing.version())
}
