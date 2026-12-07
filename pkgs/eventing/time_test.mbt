///|
test "Timestamp accepts non-negative values and handles add_millis boundaries" {
  let zero = @eventing.Timestamp::zero()
  assert_eq(zero.epoch_millis(), 0L)
  assert_eq(Show::to_string(zero), "0")
  assert_eq(zero, @eventing.Timestamp(0L))
  let t1 = zero.add_millis(1_000L)
  assert_eq(t1.epoch_millis(), 1_000L)
  assert_true(zero < t1)
  assert_eq(t1.add_millis(-1_000L), zero)
  assert_eq(t1.add_millis(0L), t1)
  let almost_max = @eventing.Timestamp(@int64.MAX_VALUE - 1L)
  assert_eq(almost_max.add_millis(1L), @eventing.Timestamp(@int64.MAX_VALUE))
  for bad in [-1L, @int64.MIN_VALUE] {
    try ignore(@eventing.Timestamp(bad)) catch {
      @eventing.TimestampError::Negative(epoch_millis=actual) =>
        assert_eq(actual, bad)
      err => fail("unexpected error for \{bad}: \{Repr(err)}")
    } noraise {
      _ => fail("expected Negative error for \{bad}")
    }
  }
  try ignore(zero.add_millis(-1L)) catch {
    @eventing.TimestampError::Negative(epoch_millis=-1L) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Negative error when shifting below zero")
  }
  try ignore(zero.add_millis(@int64.MIN_VALUE)) catch {
    @eventing.TimestampError::Negative(epoch_millis=actual) =>
      assert_eq(actual, @int64.MIN_VALUE)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Negative error for Int64::MIN_VALUE shift")
  }
  let max_ts = @eventing.Timestamp(@int64.MAX_VALUE)
  try ignore(max_ts.add_millis(1L)) catch {
    @eventing.TimestampError::Overflow(
      base_millis=9223372036854775807L,
      delta_millis=1L,
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Overflow error at Int64::MAX_VALUE")
  }
}

///|
test "Clock reads strictly from its supplied timestamp function" {
  let fixed_ts = @eventing.Timestamp(42_000L)
  let fixed_clock = @eventing.Clock::fixed(fixed_ts)
  assert_eq(fixed_clock.now(), fixed_ts)
  assert_eq(fixed_clock.now(), fixed_ts)
  let mut ticks = 0L
  let stepping_clock = @eventing.Clock(() => {
    let ts = @eventing.Timestamp(ticks) catch {
      _ => @eventing.Timestamp::zero()
    }
    ticks = ticks + 10L
    ts
  })
  assert_eq(stepping_clock.now(), @eventing.Timestamp(0L))
  assert_eq(stepping_clock.now(), @eventing.Timestamp(10L))
}
