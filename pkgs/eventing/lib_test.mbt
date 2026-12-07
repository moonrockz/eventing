///|
test "version is the workspace version" {
  inspect(@eventing.version(), content="0.1.0")
}
