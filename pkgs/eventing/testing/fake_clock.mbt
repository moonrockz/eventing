///|
/// Failure raised when stepping a `FakeClock` by an invalid millisecond delta.
#derive(Eq, Debug)
pub suberror FakeClockError {
  /// The supplied millisecond delta is negative; a clock cannot move backward.
  NegativeDelta(millis~ : Int64)
  /// Advancing the clock by `delta_millis` would exceed `Int64::MAX_VALUE`.
  Overflow(base_millis~ : Int64, delta_millis~ : Int64)
}

///|
/// Deterministic controllable clock test double that advances only when explicitly stepped.
pub struct FakeClock {
  priv mut current : @eventing.Timestamp
}

///|
/// Construct a `FakeClock` starting at `initial`.
pub fn FakeClock::FakeClock(initial~ : @eventing.Timestamp) -> FakeClock {
  FakeClock::{ current: initial, }
}

///|
/// Read the current `Timestamp` held by this `FakeClock`.
pub fn FakeClock::now(self : FakeClock) -> @eventing.Timestamp {
  self.current
}

///|
/// Advance this `FakeClock` forward by `millis` milliseconds.
///
/// Raises `FakeClockError::NegativeDelta` if `millis` is negative, or `FakeClockError::Overflow`
/// if advancing would exceed `Int64::MAX_VALUE`.
pub fn FakeClock::advance(
  self : FakeClock,
  millis : Int64,
) -> Unit raise FakeClockError {
  if millis < 0L {
    raise FakeClockError::NegativeDelta(millis~)
  }
  self.current = self.current.add_millis(millis) catch {
    @eventing.TimestampError::Overflow(base_millis~, delta_millis~) =>
      raise FakeClockError::Overflow(base_millis~, delta_millis~)
    @eventing.TimestampError::Negative(_) =>
      raise FakeClockError::NegativeDelta(millis~)
  }
}

///|
/// Return a `@eventing.Clock` view backed by this `FakeClock`.
pub fn FakeClock::clock(self : FakeClock) -> @eventing.Clock {
  @eventing.Clock(() => self.current)
}
