///|
test "workspace test module imports moonrockz/eventing" {
  @expect.expect(@eventing.version()).to_equal("0.5.0")
}
