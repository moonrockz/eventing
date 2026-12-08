///|
/// Maximum supported lock wait timeout in milliseconds (1 hour).
let max_lock_timeout_millis : Int32 = 3_600_000

///|
/// Default lock wait timeout in milliseconds (5 seconds).
let default_lock_timeout_millis : Int32 = 5_000

///|
/// Minimum supported stale lockfile TTL in milliseconds (1 second).
let min_stale_lock_ttl_millis : Int32 = 1_000

///|
/// Maximum supported stale lockfile TTL in milliseconds (1 hour).
let max_stale_lock_ttl_millis : Int32 = 3_600_000

///|
/// Default stale lockfile TTL in milliseconds (30 seconds).
let default_stale_lock_ttl_millis : Int32 = 30_000

///|
/// Highest on-disk `manifest.json` format version supported by this adapter.
pub let current_format_version : Int32 = 1

///|
/// Parse failure raised when constructing validated JSONL configuration values.
#derive(Eq, Debug)
pub suberror JsonlConfigError {
  /// The supplied root directory string is empty.
  EmptyRootDir
  /// The supplied root directory has leading or trailing whitespace.
  InvalidRootDirWhitespace(input~ : String)
  /// The supplied root directory contains a NUL or ASCII control character (`< 0x20` or `0x7F`).
  InvalidRootDirControlChar(input~ : String)
  /// The supplied lock timeout is negative.
  NegativeLockTimeout(millis~ : Int32)
  /// The supplied lock timeout exceeds the configured upper bound.
  LockTimeoutTooLarge(millis~ : Int32, max_millis~ : Int32)
  /// The supplied stale lock TTL is below the configured lower bound.
  StaleLockTtlTooSmall(millis~ : Int32, min_millis~ : Int32)
  /// The supplied stale lock TTL exceeds the configured upper bound.
  StaleLockTtlTooLarge(millis~ : Int32, max_millis~ : Int32)
}

///|
/// Typed failure raised when opening or bootstrapping a JSONL store directory.
#derive(Eq, Debug)
pub(all) suberror JsonlOpenError {
  /// An existing directory manifest records a different `JsonlLayout` than requested.
  LayoutMismatch(expected~ : JsonlLayout, found~ : JsonlLayout)
  /// An existing directory manifest records a format version greater than `current_format_version`.
  UnsupportedFormatVersion(found~ : Int32, max_supported~ : Int32)
  /// An existing `manifest.json` could not be parsed or violated manifest invariants.
  CorruptManifest(reason~ : String)
  /// An existing log file failed strict torn-tail validation or had mid-file corruption during open.
  CorruptLog(path~ : FsPath, reason~ : String)
  /// Directory lock acquisition exceeded `LockTimeout` while opening the store.
  LockTimeoutExceeded(lock_path~ : FsPath, timeout~ : LockTimeout)
  /// An underlying filesystem or I/O error occurred while opening the store.
  IoError(reason~ : String)
}

///|
/// Validated non-empty root directory path for a JSONL event store.
///
/// Rejects empty strings, leading or trailing whitespace, and NUL or ASCII control characters
/// (`< 0x20` or `0x7F`).
#derive(Eq, Compare, Hash, Debug)
pub struct JsonlRootDir {
  priv path : String
}

///|
/// Parse raw directory text into a validated `JsonlRootDir`.
///
/// Rejects empty strings, leading or trailing whitespace, and NUL or ASCII control characters
/// (`< 0x20` or `0x7F`).
pub fn JsonlRootDir::JsonlRootDir(
  path : String,
) -> JsonlRootDir raise JsonlConfigError {
  if path.is_empty() {
    raise JsonlConfigError::EmptyRootDir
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
    raise JsonlConfigError::InvalidRootDirControlChar(input=path)
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if first.is_whitespace() || last.is_whitespace() {
        raise JsonlConfigError::InvalidRootDirWhitespace(input=path)
      }
    _ => ()
  }
  JsonlRootDir::{ path, }
}

///|
/// Return the validated root directory path string.
pub fn JsonlRootDir::as_string(self : JsonlRootDir) -> String {
  self.path
}

///|
pub impl Show for JsonlRootDir with fn output(self, logger) {
  logger.write_string(self.path)
}

///|
/// Canonical on-disk directory layout persisted in `manifest.json` and verified on every open.
#derive(Eq, Compare, Hash, Debug)
pub(all) enum JsonlLayout {
  /// One canonical `events.jsonl` file physically ordered by `GlobalPosition`.
  SingleLog
  /// One canonical `streams/<SafeFileStem>.jsonl` file per `StreamId`.
  PerStream
}

///|
/// Return the canonical manifest JSON token for this `JsonlLayout` (`"single_log"` or `"per_stream"`).
pub fn JsonlLayout::as_string(self : JsonlLayout) -> String {
  match self {
    SingleLog => "single_log"
    PerStream => "per_stream"
  }
}

///|
/// Parse a manifest layout token into `JsonlLayout`, or return `None` if unrecognized.
pub fn JsonlLayout::parse(raw : String) -> JsonlLayout? {
  match raw {
    "single_log" => Some(SingleLog)
    "per_stream" => Some(PerStream)
    _ => None
  }
}

///|
pub impl Show for JsonlLayout with fn output(self, logger) {
  logger.write_string(self.as_string())
}

///|
/// Durability flush policy applied after appending event batches or replacing files.
#derive(Eq, Compare, Hash, Debug)
pub(all) enum SyncPolicy {
  /// Synchronize file data and size (`fdatasync`) after each write (default).
  Data
  /// Synchronize full file data and metadata (`fsync`) after each write.
  Full
  /// Do not force an OS flush after writes (intended for benchmarks or ephemeral runs).
  NoSync
}

///|
/// Policy governing how a store handles an uncommitted torn EOF line or incomplete trailing batch.
///
/// Mid-file corruption always fails with `EventStoreError::StorageError` under every policy.
#derive(Eq, Compare, Hash, Debug)
pub(all) enum RecoveryPolicy {
  /// Repair an uncommitted EOF tail atomically under an exclusive lock before continuing (default).
  RepairTornTail
  /// Refuse to modify files on disk and fail with `EventStoreError::StorageError` on any torn tail.
  Strict
}

///|
/// Validated non-negative cross-process lock wait timeout in milliseconds (`0..=3_600_000`).
#derive(Eq, Compare, Hash, Debug)
pub struct LockTimeout {
  priv millis : Int32
}

///|
/// Parse a raw millisecond count into a bounded `LockTimeout` (`0..=3_600_000`).
pub fn LockTimeout::LockTimeout(
  millis : Int32,
) -> LockTimeout raise JsonlConfigError {
  if millis < 0 {
    raise JsonlConfigError::NegativeLockTimeout(millis~)
  }
  if millis > max_lock_timeout_millis {
    raise JsonlConfigError::LockTimeoutTooLarge(
      millis~,
      max_millis=max_lock_timeout_millis,
    )
  }
  LockTimeout::{ millis, }
}

///|
/// Return the default `LockTimeout` (`5000` milliseconds).
pub fn LockTimeout::default() -> LockTimeout {
  LockTimeout::{ millis: default_lock_timeout_millis, }
}

///|
pub impl Default for LockTimeout with fn default() {
  LockTimeout::default()
}

///|
/// Return the lock wait timeout in milliseconds.
pub fn LockTimeout::millis(self : LockTimeout) -> Int32 {
  self.millis
}

///|
/// Validated stale lockfile TTL in milliseconds (`1_000..=3_600_000`) for `"wx"` lockfile reclaim.
#derive(Eq, Compare, Hash, Debug)
pub struct StaleLockTtl {
  priv millis : Int32
}

///|
/// Parse a raw millisecond count into a bounded `StaleLockTtl` (`1_000..=3_600_000`).
pub fn StaleLockTtl::StaleLockTtl(
  millis : Int32,
) -> StaleLockTtl raise JsonlConfigError {
  if millis < min_stale_lock_ttl_millis {
    raise JsonlConfigError::StaleLockTtlTooSmall(
      millis~,
      min_millis=min_stale_lock_ttl_millis,
    )
  }
  if millis > max_stale_lock_ttl_millis {
    raise JsonlConfigError::StaleLockTtlTooLarge(
      millis~,
      max_millis=max_stale_lock_ttl_millis,
    )
  }
  StaleLockTtl::{ millis, }
}

///|
/// Return the default `StaleLockTtl` (`30_000` milliseconds).
pub fn StaleLockTtl::default() -> StaleLockTtl {
  StaleLockTtl::{ millis: default_stale_lock_ttl_millis, }
}

///|
pub impl Default for StaleLockTtl with fn default() {
  StaleLockTtl::default()
}

///|
/// Return the stale lockfile TTL in milliseconds.
pub fn StaleLockTtl::millis(self : StaleLockTtl) -> Int32 {
  self.millis
}

///|
/// Immutable configuration for opening a JSONL event store.
///
/// Requires an explicit `JsonlRootDir`, explicit `@eventing.Clock`, and explicit `JsonlLayout`.
pub struct JsonlConfig {
  priv root_dir : JsonlRootDir
  priv clock : @eventing.Clock
  priv layout : JsonlLayout
  priv sync_policy : SyncPolicy
  priv recovery_policy : RecoveryPolicy
  priv lock_timeout : LockTimeout
  priv stale_lock_ttl : StaleLockTtl
}

///|
/// Construct an immutable `JsonlConfig` with explicit `root_dir`, `clock`, and `layout`.
///
/// Defaults to `SyncPolicy::Data`, `RecoveryPolicy::RepairTornTail`, `LockTimeout::default()`
/// (`5000` ms), and `StaleLockTtl::default()` (`30_000` ms).
pub fn JsonlConfig::directory(
  root_dir : JsonlRootDir,
  clock~ : @eventing.Clock,
  layout~ : JsonlLayout,
) -> JsonlConfig {
  JsonlConfig::{
    root_dir,
    clock,
    layout,
    sync_policy: SyncPolicy::Data,
    recovery_policy: RecoveryPolicy::RepairTornTail,
    lock_timeout: LockTimeout::default(),
    stale_lock_ttl: StaleLockTtl::default(),
  }
}

///|
/// Return a new `JsonlConfig` with `sync_policy` replaced, leaving `self` unchanged.
pub fn JsonlConfig::with_sync_policy(
  self : JsonlConfig,
  sync_policy : SyncPolicy,
) -> JsonlConfig {
  JsonlConfig::{
    root_dir: self.root_dir,
    clock: self.clock,
    layout: self.layout,
    sync_policy,
    recovery_policy: self.recovery_policy,
    lock_timeout: self.lock_timeout,
    stale_lock_ttl: self.stale_lock_ttl,
  }
}

///|
/// Return a new `JsonlConfig` with `recovery_policy` replaced, leaving `self` unchanged.
pub fn JsonlConfig::with_recovery_policy(
  self : JsonlConfig,
  recovery_policy : RecoveryPolicy,
) -> JsonlConfig {
  JsonlConfig::{
    root_dir: self.root_dir,
    clock: self.clock,
    layout: self.layout,
    sync_policy: self.sync_policy,
    recovery_policy,
    lock_timeout: self.lock_timeout,
    stale_lock_ttl: self.stale_lock_ttl,
  }
}

///|
/// Return a new `JsonlConfig` with `lock_timeout` replaced, leaving `self` unchanged.
pub fn JsonlConfig::with_lock_timeout(
  self : JsonlConfig,
  lock_timeout : LockTimeout,
) -> JsonlConfig {
  JsonlConfig::{
    root_dir: self.root_dir,
    clock: self.clock,
    layout: self.layout,
    sync_policy: self.sync_policy,
    recovery_policy: self.recovery_policy,
    lock_timeout,
    stale_lock_ttl: self.stale_lock_ttl,
  }
}

///|
/// Return a new `JsonlConfig` with `stale_lock_ttl` replaced, leaving `self` unchanged.
pub fn JsonlConfig::with_stale_lock_ttl(
  self : JsonlConfig,
  stale_lock_ttl : StaleLockTtl,
) -> JsonlConfig {
  JsonlConfig::{
    root_dir: self.root_dir,
    clock: self.clock,
    layout: self.layout,
    sync_policy: self.sync_policy,
    recovery_policy: self.recovery_policy,
    lock_timeout: self.lock_timeout,
    stale_lock_ttl,
  }
}

///|
/// Return the validated storage root directory.
pub fn JsonlConfig::root_dir(self : JsonlConfig) -> JsonlRootDir {
  self.root_dir
}

///|
/// Return the injected `@eventing.Clock`.
pub fn JsonlConfig::clock(self : JsonlConfig) -> @eventing.Clock {
  self.clock
}

///|
/// Return the configured `JsonlLayout`.
pub fn JsonlConfig::layout(self : JsonlConfig) -> JsonlLayout {
  self.layout
}

///|
/// Return the configured `SyncPolicy`.
pub fn JsonlConfig::sync_policy(self : JsonlConfig) -> SyncPolicy {
  self.sync_policy
}

///|
/// Return the configured `RecoveryPolicy`.
pub fn JsonlConfig::recovery_policy(self : JsonlConfig) -> RecoveryPolicy {
  self.recovery_policy
}

///|
/// Return the configured `LockTimeout`.
pub fn JsonlConfig::lock_timeout(self : JsonlConfig) -> LockTimeout {
  self.lock_timeout
}

///|
/// Return the configured `StaleLockTtl`.
pub fn JsonlConfig::stale_lock_ttl(self : JsonlConfig) -> StaleLockTtl {
  self.stale_lock_ttl
}
