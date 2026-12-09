///|
test "version is the workspace version" {
  inspect(@eventing.version(), content="0.5.0")
}
