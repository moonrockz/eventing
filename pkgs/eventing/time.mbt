///|
/// Parse or arithmetic failure raised for invalid `Timestamp` values.
#derive(Eq, Debug)
pub suberror TimestampError {
  /// The resulting epoch milliseconds value is negative.
  Negative(epoch_millis~ : Int64)
  /// Adding a millisecond offset would exceed `Int64::MAX_VALUE`.
  Overflow(base_millis~ : Int64, delta_millis~ : Int64)
}

///|
/// A non-negative instant measured in milliseconds since the Unix epoch.
#derive(Eq, Compare, Hash, Debug)
pub struct Timestamp {
  priv epoch_millis : Int64
}

///|
/// Parse a non-negative `Int64` epoch millisecond value into a `Timestamp`.
pub fn Timestamp::Timestamp(
  epoch_millis : Int64,
) -> Timestamp raise TimestampError {
  if epoch_millis < 0L {
    raise TimestampError::Negative(epoch_millis~)
  }
  Timestamp::{ epoch_millis, }
}

///|
/// Return the Unix epoch timestamp (`0` milliseconds).
pub fn Timestamp::zero() -> Timestamp {
  Timestamp::{ epoch_millis: 0L, }
}

///|
/// Return the epoch millisecond value of this `Timestamp`.
pub fn Timestamp::epoch_millis(self : Timestamp) -> Int64 {
  self.epoch_millis
}

///|
/// Return a new `Timestamp` shifted by `delta_millis`, raising `TimestampError` on overflow or negative result.
pub fn Timestamp::add_millis(
  self : Timestamp,
  delta_millis : Int64,
) -> Timestamp raise TimestampError {
  if delta_millis > 0L && self.epoch_millis > @int64.MAX_VALUE - delta_millis {
    raise TimestampError::Overflow(base_millis=self.epoch_millis, delta_millis~)
  }
  let next = self.epoch_millis + delta_millis
  if next < 0L {
    raise TimestampError::Negative(epoch_millis=next)
  }
  Timestamp::{ epoch_millis: next, }
}

///|
pub impl Show for Timestamp with fn output(self, logger) {
  logger.write_string(self.epoch_millis.to_string())
}

///|
/// Explicit clock dependency supplying `Timestamp` values without reading ambient system time.
pub struct Clock {
  priv now_fn : () -> Timestamp
}

///|
/// Construct a `Clock` backed by an explicit timestamp supplier function.
pub fn Clock::Clock(now_fn : () -> Timestamp) -> Clock {
  Clock::{ now_fn, }
}

///|
/// Construct a deterministic `Clock` that always returns the same `Timestamp`.
pub fn Clock::fixed(timestamp : Timestamp) -> Clock {
  Clock::{ now_fn: () => timestamp, }
}

///|
/// Read the current `Timestamp` from this `Clock`.
pub fn Clock::now(self : Clock) -> Timestamp {
  (self.now_fn)()
}
