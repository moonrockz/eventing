///|
/// Maximum supported SQLite busy timeout in milliseconds (1 hour).
let max_busy_timeout_millis : Int32 = 3_600_000

///|
/// Default SQLite busy timeout in milliseconds (5 seconds).
let default_busy_timeout_millis : Int32 = 5_000

///|
/// Reserved SQLite in-memory database name rejected by `SqliteFilePath`.
let reserved_memory_path : String = ":memory:"

///|
/// Parse failure raised when constructing validated SQLite configuration values.
#derive(Eq, Debug)
pub suberror SqliteConfigError {
  /// The supplied file path string is empty.
  EmptyPath
  /// The supplied file path has leading or trailing whitespace.
  InvalidPathWhitespace(input~ : String)
  /// The supplied file path contains a NUL or ASCII control character (`< 0x20` or `0x7F`).
  InvalidPathControlChar(input~ : String)
  /// The supplied file path is the reserved literal `":memory:"`; use `SqliteConfig::in_memory`.
  ReservedMemoryPath
  /// The supplied busy timeout is negative.
  NegativeBusyTimeout(millis~ : Int32)
  /// The supplied busy timeout exceeds the configured upper bound.
  BusyTimeoutTooLarge(millis~ : Int32, max_millis~ : Int32)
}

///|
/// Typed failure raised when opening or bootstrapping a SQLite database connection.
#derive(Eq, Debug)
pub suberror SqliteOpenError {
  /// The requested storage mode is not supported on the active compilation target.
  UnsupportedTargetStorage(target~ : String, reason~ : String)
  /// The database's recorded `PRAGMA user_version` is not supported by this adapter.
  UnsupportedSchemaVersion(found~ : Int32, max_supported~ : Int32)
  /// The underlying SQLite driver failed during open, pragma setup, or schema initialization.
  DriverError(reason~ : String)
}

///|
/// Validated non-empty file path for a file-backed SQLite database.
///
/// Rejects empty strings, leading or trailing whitespace, NUL/ASCII control characters
/// (`< 0x20` or `0x7F`), and the reserved literal `":memory:"` so callers choose
/// `SqliteStorage::Memory` explicitly.
#derive(Eq, Compare, Hash, Debug)
pub struct SqliteFilePath {
  priv path : String
}

///|
/// Parse raw path text into a validated `SqliteFilePath`.
///
/// Rejects empty strings, leading or trailing whitespace, NUL and ASCII control characters
/// (`< 0x20` or `0x7F`), and the reserved literal `":memory:"`.
pub fn SqliteFilePath::SqliteFilePath(
  path : String,
) -> SqliteFilePath raise SqliteConfigError {
  if path.is_empty() {
    raise SqliteConfigError::EmptyPath
  }
  let mut first_char : Char? = None
  let mut last_char : Char? = None
  let mut has_control = false
  for c in path {
    if first_char is None {
      first_char = Some(c)
    }
    last_char = Some(c)
    if c.is_ascii_control() {
      has_control = true
    }
  }
  if has_control {
    raise SqliteConfigError::InvalidPathControlChar(input=path)
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if first.is_whitespace() || last.is_whitespace() {
        raise SqliteConfigError::InvalidPathWhitespace(input=path)
      }
    _ => ()
  }
  if path == reserved_memory_path {
    raise SqliteConfigError::ReservedMemoryPath
  }
  SqliteFilePath::{ path, }
}

///|
/// Return the validated file path string.
pub fn SqliteFilePath::as_string(self : SqliteFilePath) -> String {
  self.path
}

///|
pub impl Show for SqliteFilePath with fn output(self, logger) {
  logger.write_string(self.path)
}

///|
/// Journal mode applied to file-backed SQLite databases.
///
/// Carried only inside `SqliteStorage::File` so requesting WAL mode on an in-memory database is
/// unrepresentable at compile time.
#derive(Eq, Compare, Hash, Debug)
pub(all) enum FileJournalMode {
  /// Write-Ahead Logging (`PRAGMA journal_mode = WAL`, `PRAGMA synchronous = NORMAL`).
  Wal
  /// Rollback journal deleted after each transaction (`PRAGMA journal_mode = DELETE`).
  Delete
}

///|
/// Storage target for a `SqliteDatabase`.
///
/// Separates ephemeral in-memory storage from file-backed storage paired with a `FileJournalMode`.
#derive(Eq, Debug)
pub(all) enum SqliteStorage {
  /// Ephemeral in-memory SQLite database (`:memory:`).
  Memory
  /// File-backed SQLite database at a validated `SqliteFilePath` with an explicit `FileJournalMode`.
  File(path~ : SqliteFilePath, journal_mode~ : FileJournalMode)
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
  priv storage : SqliteStorage
  priv busy_timeout : BusyTimeout
  priv clock : @eventing.Clock
}

///|
/// Construct an immutable in-memory SQLite configuration with the default busy timeout (`5000` ms).
pub fn SqliteConfig::in_memory(clock~ : @eventing.Clock) -> SqliteConfig {
  SqliteConfig::{
    storage: SqliteStorage::Memory,
    busy_timeout: BusyTimeout::default(),
    clock,
  }
}

///|
/// Construct an immutable file-backed SQLite configuration with the default busy timeout (`5000` ms).
///
/// `journal_mode` defaults to `FileJournalMode::Wal`.
pub fn SqliteConfig::file(
  path : SqliteFilePath,
  clock~ : @eventing.Clock,
  journal_mode~ : FileJournalMode = FileJournalMode::Wal,
) -> SqliteConfig {
  SqliteConfig::{
    storage: SqliteStorage::File(path~, journal_mode~),
    busy_timeout: BusyTimeout::default(),
    clock,
  }
}

///|
/// Return a new `SqliteConfig` with `busy_timeout` replaced, leaving `self` unchanged.
pub fn SqliteConfig::with_busy_timeout(
  self : SqliteConfig,
  busy_timeout : BusyTimeout,
) -> SqliteConfig {
  SqliteConfig::{ storage: self.storage, busy_timeout, clock: self.clock, }
}

///|
/// Return the configured `SqliteStorage`.
pub fn SqliteConfig::storage(self : SqliteConfig) -> SqliteStorage {
  self.storage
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
