///|
test "StreamVersion accepts positive values, orders strictly, and rejects non-positive or overflow" {
  let first = @eventing.StreamVersion::first()
  assert_eq(first.to_int64(), 1L)
  assert_eq(Show::to_string(first), "1")
  assert_eq(first, @eventing.StreamVersion(1L))
  let second = first.next()
  assert_eq(second.to_int64(), 2L)
  assert_true(first < second)
  for bad in [0L, -1L, @int64.MIN_VALUE] {
    try ignore(@eventing.StreamVersion(bad)) catch {
      @eventing.StreamVersionError::NonPositive(value=actual) =>
        assert_eq(actual, bad)
    } noraise {
      _ => fail("expected NonPositive error for \{bad}")
    }
  }
  let max_ver = @eventing.StreamVersion(@int64.MAX_VALUE)
  try ignore(max_ver.next()) catch {
    @eventing.OverflowError::MaxValueExceeded(type_name="StreamVersion") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected OverflowError at Int64::MAX_VALUE")
  }
}

///|
test "GlobalPosition accepts positive values, orders strictly, and rejects non-positive or overflow" {
  let first = @eventing.GlobalPosition::first()
  assert_eq(first.to_int64(), 1L)
  assert_eq(Show::to_string(first), "1")
  assert_eq(first, @eventing.GlobalPosition(1L))
  let second = first.next()
  assert_eq(second.to_int64(), 2L)
  assert_true(first < second)
  for bad in [0L, -1L, @int64.MIN_VALUE] {
    try ignore(@eventing.GlobalPosition(bad)) catch {
      @eventing.GlobalPositionError::NonPositive(value=actual) =>
        assert_eq(actual, bad)
    } noraise {
      _ => fail("expected NonPositive error for \{bad}")
    }
  }
  let max_pos = @eventing.GlobalPosition(@int64.MAX_VALUE)
  try ignore(max_pos.next()) catch {
    @eventing.OverflowError::MaxValueExceeded(type_name="GlobalPosition") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected OverflowError at Int64::MAX_VALUE")
  }
}

///|
test "ExpectedVersion matches absent and versioned stream states exhaustively" {
  let v1 = @eventing.StreamVersion::first()
  let v2 = v1.next()
  assert_true(@eventing.ExpectedVersion::Any.matches(None))
  assert_true(@eventing.ExpectedVersion::Any.matches(Some(v1)))
  assert_true(@eventing.ExpectedVersion::NoStream.matches(None))
  assert_false(@eventing.ExpectedVersion::NoStream.matches(Some(v1)))
  assert_false(@eventing.ExpectedVersion::StreamExists.matches(None))
  assert_true(@eventing.ExpectedVersion::StreamExists.matches(Some(v1)))
  assert_false(@eventing.ExpectedVersion::Exact(v1).matches(None))
  assert_true(@eventing.ExpectedVersion::Exact(v1).matches(Some(v1)))
  assert_false(@eventing.ExpectedVersion::Exact(v1).matches(Some(v2)))
}
