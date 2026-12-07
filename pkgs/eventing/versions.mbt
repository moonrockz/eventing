///|
/// Failure raised when incrementing a monotonic numeric value would exceed its maximum bound.
#derive(Eq, Debug)
pub suberror OverflowError {
  /// The monotonic counter is already at its maximum representable value.
  MaxValueExceeded(type_name~ : String)
}

///|
/// Parse failure raised when constructing a `StreamVersion` from a non-positive integer.
#derive(Eq, Debug)
pub suberror StreamVersionError {
  /// The supplied version number is zero or negative.
  NonPositive(value~ : Int64)
}

///|
/// A strictly positive (`>= 1`) per-stream event version number.
#derive(Eq, Compare, Hash, Debug)
pub struct StreamVersion {
  priv value : Int64
}

///|
/// Parse a raw `Int64` into a `StreamVersion`, rejecting zero and negative values.
pub fn StreamVersion::StreamVersion(
  value : Int64,
) -> StreamVersion raise StreamVersionError {
  if value <= 0L {
    raise StreamVersionError::NonPositive(value~)
  }
  StreamVersion::{ value, }
}

///|
/// Return the first valid stream version (`1`).
pub fn StreamVersion::first() -> StreamVersion {
  StreamVersion::{ value: 1L, }
}

///|
/// Return the next consecutive `StreamVersion`, or raise `OverflowError` at `Int64::MAX_VALUE`.
pub fn StreamVersion::next(
  self : StreamVersion,
) -> StreamVersion raise OverflowError {
  if self.value == @int64.MAX_VALUE {
    raise OverflowError::MaxValueExceeded(type_name="StreamVersion")
  }
  StreamVersion::{ value: self.value + 1L, }
}

///|
/// Return the underlying strictly positive `Int64` version number.
pub fn StreamVersion::to_int64(self : StreamVersion) -> Int64 {
  self.value
}

///|
pub impl Show for StreamVersion with fn output(self, logger) {
  logger.write_string(self.value.to_string())
}

///|
/// Parse failure raised when constructing a `GlobalPosition` from a non-positive integer.
#derive(Eq, Debug)
pub suberror GlobalPositionError {
  /// The supplied global position is zero or negative.
  NonPositive(value~ : Int64)
}

///|
/// A strictly positive (`>= 1`) monotonic position in the global event log.
#derive(Eq, Compare, Hash, Debug)
pub struct GlobalPosition {
  priv value : Int64
}

///|
/// Parse a raw `Int64` into a `GlobalPosition`, rejecting zero and negative values.
pub fn GlobalPosition::GlobalPosition(
  value : Int64,
) -> GlobalPosition raise GlobalPositionError {
  if value <= 0L {
    raise GlobalPositionError::NonPositive(value~)
  }
  GlobalPosition::{ value, }
}

///|
/// Return the first valid global log position (`1`).
pub fn GlobalPosition::first() -> GlobalPosition {
  GlobalPosition::{ value: 1L, }
}

///|
/// Return the next consecutive `GlobalPosition`, or raise `OverflowError` at `Int64::MAX_VALUE`.
pub fn GlobalPosition::next(
  self : GlobalPosition,
) -> GlobalPosition raise OverflowError {
  if self.value == @int64.MAX_VALUE {
    raise OverflowError::MaxValueExceeded(type_name="GlobalPosition")
  }
  GlobalPosition::{ value: self.value + 1L, }
}

///|
/// Return the underlying strictly positive `Int64` global position.
pub fn GlobalPosition::to_int64(self : GlobalPosition) -> Int64 {
  self.value
}

///|
pub impl Show for GlobalPosition with fn output(self, logger) {
  logger.write_string(self.value.to_string())
}

///|
/// Optimistic concurrency precondition checked when appending to a stream.
#derive(Eq, Debug)
pub(all) enum ExpectedVersion {
  /// Append succeeds regardless of the current stream state.
  Any
  /// Append succeeds only if the stream does not yet exist.
  NoStream
  /// Append succeeds only if the stream already contains at least one event.
  StreamExists
  /// Append succeeds only if the stream exists at this exact `StreamVersion`.
  Exact(StreamVersion)
}

///|
/// Evaluate whether this `ExpectedVersion` matches an observed stream version (`None` when absent).
pub fn ExpectedVersion::matches(
  self : ExpectedVersion,
  actual : StreamVersion?,
) -> Bool {
  match self {
    Any => true
    NoStream => actual is None
    StreamExists => actual is Some(_)
    Exact(expected) => actual == Some(expected)
  }
}
