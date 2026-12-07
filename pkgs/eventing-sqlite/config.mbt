///|
/// Maximum supported SQLite busy timeout in milliseconds (1 hour).
let max_busy_timeout_millis : Int32 = 3_600_000

///|
/// Default SQLite busy timeout in milliseconds (5 seconds).
let default_busy_timeout_millis : Int32 = 5_000

///|
/// Parse failure raised when constructing validated SQLite configuration values.
#derive(Eq, Debug)
pub suberror SqliteConfigError {
  /// The supplied busy timeout is negative.
  NegativeBusyTimeout(millis~ : Int32)
  /// The supplied busy timeout exceeds the configured upper bound.
  BusyTimeoutTooLarge(millis~ : Int32, max_millis~ : Int32)
}

///|
/// Typed failure raised when opening or bootstrapping a SQLite database connection.
#derive(Eq, Debug)
pub suberror SqliteOpenError {
  /// The underlying SQLite driver failed during open, pragma setup, or schema initialization.
  DriverError(reason~ : String)
}

///|
/// Validated non-negative SQLite busy timeout in milliseconds (`0..=3_600_000`).
#derive(Eq, Compare, Hash, Debug)
pub struct BusyTimeout {
  priv millis : Int32
}

///|
/// Parse a raw millisecond count into a bounded `BusyTimeout`.
///
/// Rejects negative values and values above `3_600_000` milliseconds.
pub fn BusyTimeout::BusyTimeout(
  millis : Int32,
) -> BusyTimeout raise SqliteConfigError {
  if millis < 0 {
    raise SqliteConfigError::NegativeBusyTimeout(millis~)
  }
  if millis > max_busy_timeout_millis {
    raise SqliteConfigError::BusyTimeoutTooLarge(
      millis~,
      max_millis=max_busy_timeout_millis,
    )
  }
  BusyTimeout::{ millis, }
}

///|
/// Return the default `BusyTimeout` (`5000` milliseconds).
pub fn BusyTimeout::default() -> BusyTimeout {
  BusyTimeout::{ millis: default_busy_timeout_millis, }
}

///|
pub impl Default for BusyTimeout with fn default() {
  BusyTimeout::default()
}

///|
/// Return the busy timeout duration in milliseconds.
pub fn BusyTimeout::millis(self : BusyTimeout) -> Int32 {
  self.millis
}

///|
/// Immutable configuration for opening a `SqliteDatabase`.
///
/// Requires an explicit `@eventing.Clock` so event timestamps remain deterministic and testable.
pub struct SqliteConfig {
  priv busy_timeout : BusyTimeout
  priv clock : @eventing.Clock
}

///|
/// Construct an immutable in-memory SQLite configuration with the default busy timeout (`5000` ms).
pub fn SqliteConfig::in_memory(clock~ : @eventing.Clock) -> SqliteConfig {
  SqliteConfig::{ busy_timeout: BusyTimeout::default(), clock, }
}

///|
/// Return a new `SqliteConfig` with `busy_timeout` replaced, leaving `self` unchanged.
pub fn SqliteConfig::with_busy_timeout(
  self : SqliteConfig,
  busy_timeout : BusyTimeout,
) -> SqliteConfig {
  SqliteConfig::{ busy_timeout, clock: self.clock, }
}

///|
/// Return the configured `BusyTimeout`.
pub fn SqliteConfig::busy_timeout(self : SqliteConfig) -> BusyTimeout {
  self.busy_timeout
}

///|
/// Return the injected `@eventing.Clock`.
pub fn SqliteConfig::clock(self : SqliteConfig) -> @eventing.Clock {
  self.clock
}
