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

///|
test "SchemaVersion accepts positive values, orders strictly, and rejects non-positive or overflow" {
  let first = @eventing.SchemaVersion::first()
  assert_eq(first.to_int(), 1)
  assert_eq(Show::to_string(first), "1")
  assert_eq(first, @eventing.SchemaVersion(1))
  let second = first.next()
  assert_eq(second.to_int(), 2)
  assert_true(first < second)
  for bad in [0, -1, @int.MIN_VALUE] {
    try ignore(@eventing.SchemaVersion(bad)) catch {
      @eventing.SchemaVersionError::NonPositive(value=actual) =>
        assert_eq(actual, bad)
    } noraise {
      _ => fail("expected NonPositive error for \{bad}")
    }
  }
  let max_ver = @eventing.SchemaVersion(@int.MAX_VALUE)
  assert_eq(max_ver.to_int(), @int.MAX_VALUE)
  try ignore(max_ver.next()) catch {
    @eventing.OverflowError::MaxValueExceeded(type_name="SchemaVersion") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected OverflowError at Int32::MAX_VALUE")
  }
}

///|
test "SnapshotVersion accepts positive values, orders strictly, and rejects non-positive or overflow" {
  let first = @eventing.SnapshotVersion::first()
  assert_eq(first.to_int64(), 1L)
  assert_eq(Show::to_string(first), "1")
  assert_eq(first, @eventing.SnapshotVersion(1L))
  let second = first.next()
  assert_eq(second.to_int64(), 2L)
  assert_true(first < second)
  for bad in [0L, -1L, @int64.MIN_VALUE] {
    try ignore(@eventing.SnapshotVersion(bad)) catch {
      @eventing.SnapshotVersionError::NonPositive(value=actual) =>
        assert_eq(actual, bad)
    } noraise {
      _ => fail("expected NonPositive error for \{bad}")
    }
  }
  let max_ver = @eventing.SnapshotVersion(@int64.MAX_VALUE)
  assert_eq(max_ver.to_int64(), @int64.MAX_VALUE)
  try ignore(max_ver.next()) catch {
    @eventing.OverflowError::MaxValueExceeded(type_name="SnapshotVersion") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected OverflowError at Int64::MAX_VALUE")
  }
}

///|
test "BatchSize accepts positive values, orders strictly, and rejects non-positive or overflow" {
  let first = @eventing.BatchSize::first()
  assert_eq(first.to_int(), 1)
  assert_eq(Show::to_string(first), "1")
  assert_eq(first, @eventing.BatchSize(1))
  let second = first.next()
  assert_eq(second.to_int(), 2)
  assert_true(first < second)
  let typical = @eventing.BatchSize(100)
  assert_eq(typical.to_int(), 100)
  assert_true(second < typical)
  for bad in [0, -1, @int.MIN_VALUE] {
    try ignore(@eventing.BatchSize(bad)) catch {
      @eventing.BatchSizeError::NonPositive(value=actual) =>
        assert_eq(actual, bad)
    } noraise {
      _ => fail("expected NonPositive error for \{bad}")
    }
  }
  let max_size = @eventing.BatchSize(@int.MAX_VALUE)
  assert_eq(max_size.to_int(), @int.MAX_VALUE)
  try ignore(max_size.next()) catch {
    @eventing.OverflowError::MaxValueExceeded(type_name="BatchSize") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected OverflowError at Int32::MAX_VALUE")
  }
}

///|
test "ReadDirection distinguishes Forward and Backward exhaustively" {
  let forward = @eventing.ReadDirection::Forward
  let backward = @eventing.ReadDirection::Backward
  assert_eq(forward, @eventing.ReadDirection::Forward)
  assert_eq(backward, @eventing.ReadDirection::Backward)
  assert_not_eq(forward, backward)
  let describe = (dir : @eventing.ReadDirection) => {
    match dir {
      Forward => "asc"
      Backward => "desc"
    }
  }
  assert_eq(describe(forward), "asc")
  assert_eq(describe(backward), "desc")
}
