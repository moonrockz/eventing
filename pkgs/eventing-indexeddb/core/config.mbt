///|
/// Internal object store names reserved by `moonrockz/eventing-indexeddb`.
pub let meta_store_name : String = "eventing_meta"

///|
/// Internal object store holding persisted event records keyed by 8-byte big-endian `GlobalPosition`.
pub let events_store_name : String = "eventing_events"

///|
/// Internal object store holding catch-up projection checkpoints keyed by `ProjectionName`.
pub let checkpoints_store_name : String = "eventing_checkpoints"

///|
/// Internal object store holding stream snapshots keyed by `StreamId`.
pub let snapshots_store_name : String = "eventing_snapshots"

///|
/// Maximum internal schema format version supported by this release.
pub let current_schema_format_version : Int32 = 1

///|
/// Maximum IndexedDB integer version permitted by the W3C IndexedDB specification (2^53 - 1).
pub let max_indexeddb_schema_version : Int64 = 9_007_199_254_740_991L

///|
/// Typed validation errors raised when parsing IndexedDB configuration values.
#derive(Eq, Debug)
pub suberror IndexedDbConfigError {
  EmptyName(field~ : String)
  ControlCharacter(field~ : String, input~ : String)
  ReservedStoreName(name~ : String)
  InvalidSchemaVersion(value~ : Int64)
  DuplicateStoreName(name~ : String)
}

///|
/// Typed lifecycle errors raised when opening an IndexedDB database.
#derive(Eq, Debug)
pub(all) suberror IndexedDbOpenError {
  Unavailable(reason~ : String)
  UnsupportedSchemaVersion(found~ : Int32, max_supported~ : Int32)
  VersionTooLow(requested~ : Int64, existing~ : Int64)
  Blocked(reason~ : String)
  UpgradeAborted(reason~ : String)
  MissingProjectionStore(name~ : ObjectStoreName)
  MissingEventingStores(reason~ : String)
  StorageError(reason~ : String)
}

///|
/// Reason why an `IndexedDbStore` connection transitioned to the closed state.
#derive(Eq, Debug)
pub(all) enum IndexedDbCloseReason {
  Explicit
  VersionChange
  Abnormal
}

///|
/// IndexedDB `readwrite` transaction durability mode.
#derive(Eq, Debug)
pub(all) enum IdbDurability {
  /// Flush to durable storage before `oncomplete` fires (default).
  Strict
  /// Allow browser-buffered commits for lower latency.
  Relaxed
  /// Defer to the browser's default durability policy.
  Default
}

///|
/// Returns the W3C IndexedDB durability string for `self`.
pub fn IdbDurability::as_string(self : IdbDurability) -> String {
  match self {
    Strict => "strict"
    Relaxed => "relaxed"
    Default => "default"
  }
}

///|
fn validate_nonempty_identifier(
  field : String,
  text : String,
) -> Unit raise IndexedDbConfigError {
  guard !text.is_empty() else { raise EmptyName(field~) }
  for c in text {
    let code = c.to_int()
    if code < 0x20 || code == 0x7f {
      raise ControlCharacter(field~, input=text)
    }
  }
}

///|
fn is_reserved_store_name(name : String) -> Bool {
  name == meta_store_name ||
  name == events_store_name ||
  name == checkpoints_store_name ||
  name == snapshots_store_name
}

///|
/// Validated non-empty IndexedDB database name without ASCII control characters.
#derive(Compare, Eq, Hash, Debug)
pub struct IndexedDbName {
  priv value : String
}

///|
/// Parses an IndexedDB database name.
pub fn IndexedDbName::IndexedDbName(
  text : String,
) -> IndexedDbName raise IndexedDbConfigError {
  validate_nonempty_identifier("database", text)
  { value: text, }
}

///|
/// Returns the database name string.
pub fn IndexedDbName::as_string(self : IndexedDbName) -> String {
  self.value
}

///|
/// Implements `Show` for `IndexedDbName`.
pub impl Show for IndexedDbName with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Validated user projection object store name excluding reserved internal eventing store names.
#derive(Compare, Eq, Hash, Debug)
pub struct ObjectStoreName {
  priv value : String
}

///|
/// Parses a custom projection object store name.
pub fn ObjectStoreName::ObjectStoreName(
  text : String,
) -> ObjectStoreName raise IndexedDbConfigError {
  validate_nonempty_identifier("object_store", text)
  guard !is_reserved_store_name(text) else {
    raise ReservedStoreName(name=text)
  }
  { value: text, }
}

///|
/// Returns the object store name string.
pub fn ObjectStoreName::as_string(self : ObjectStoreName) -> String {
  self.value
}

///|
/// Implements `Show` for `ObjectStoreName`.
pub impl Show for ObjectStoreName with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Validated positive IndexedDB schema version in the W3C range `1..=2^53 - 1`.
#derive(Compare, Eq, Hash, Debug)
pub struct IndexedDbSchemaVersion {
  priv value : Int64
}

///|
/// Parses an IndexedDB schema version.
pub fn IndexedDbSchemaVersion::IndexedDbSchemaVersion(
  value : Int64,
) -> IndexedDbSchemaVersion raise IndexedDbConfigError {
  guard value >= 1L && value <= max_indexeddb_schema_version else {
    raise InvalidSchemaVersion(value~)
  }
  { value, }
}

///|
/// Returns the initial schema version (`1`).
pub fn IndexedDbSchemaVersion::first() -> IndexedDbSchemaVersion {
  { value: 1L, }
}

///|
/// Returns the integer schema version.
pub fn IndexedDbSchemaVersion::to_int64(self : IndexedDbSchemaVersion) -> Int64 {
  self.value
}

///|
/// Implements `Show` for `IndexedDbSchemaVersion`.
pub impl Show for IndexedDbSchemaVersion with fn output(self, logger) {
  logger.write_string(self.value.to_string())
}

///|
/// Validated `BroadcastChannel` name for optional cross-tab commit notifications.
#derive(Compare, Eq, Hash, Debug)
pub struct BroadcastChannelName {
  priv value : String
}

///|
/// Parses a `BroadcastChannel` name.
pub fn BroadcastChannelName::BroadcastChannelName(
  text : String,
) -> BroadcastChannelName raise IndexedDbConfigError {
  validate_nonempty_identifier("broadcast_channel", text)
  { value: text, }
}

///|
/// Returns the channel name string.
pub fn BroadcastChannelName::as_string(self : BroadcastChannelName) -> String {
  self.value
}

///|
/// Implements `Show` for `BroadcastChannelName`.
pub impl Show for BroadcastChannelName with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Declaration of a custom user read-model object store (out-of-line string keys).
#derive(Eq, Debug)
pub struct ProjectionStoreSpec {
  priv name : ObjectStoreName
}

///|
/// Declares a custom out-of-line-key projection object store.
pub fn ProjectionStoreSpec::ProjectionStoreSpec(
  name : ObjectStoreName,
) -> ProjectionStoreSpec {
  { name, }
}

///|
/// Returns the declared object store name.
pub fn ProjectionStoreSpec::name(self : ProjectionStoreSpec) -> ObjectStoreName {
  self.name
}

///|
/// Immutable configuration for an IndexedDB event store instance.
pub struct IndexedDbConfig {
  priv database : IndexedDbName
  priv clock : @eventing.Clock
  priv schema_version : IndexedDbSchemaVersion
  priv durability : IdbDurability
  priv projection_stores : ReadOnlyArray[ProjectionStoreSpec]
  priv broadcast_channel : BroadcastChannelName?
}

///|
/// Constructs a validated `IndexedDbConfig`, rejecting duplicate custom projection store names.
pub fn IndexedDbConfig::IndexedDbConfig(
  database~ : IndexedDbName,
  clock~ : @eventing.Clock,
  schema_version~ : IndexedDbSchemaVersion = IndexedDbSchemaVersion::first(),
  durability~ : IdbDurability = IdbDurability::Strict,
  projection_stores~ : ReadOnlyArray[ProjectionStoreSpec] = [],
  broadcast_channel~ : BroadcastChannelName? = None,
) -> IndexedDbConfig raise IndexedDbConfigError {
  let seen : Map[String, Bool] = Map([])
  let copied : Array[ProjectionStoreSpec] = []
  for spec in projection_stores {
    let key = spec.name().as_string()
    guard !seen.contains(key) else { raise DuplicateStoreName(name=key) }
    seen[key] = true
    copied.push(spec)
  }
  {
    database,
    clock,
    schema_version,
    durability,
    projection_stores: ReadOnlyArray::from_array(copied),
    broadcast_channel,
  }
}

///|
/// Returns the configured database name.
pub fn IndexedDbConfig::database(self : IndexedDbConfig) -> IndexedDbName {
  self.database
}

///|
/// Returns the configured explicit clock.
pub fn IndexedDbConfig::clock(self : IndexedDbConfig) -> @eventing.Clock {
  self.clock
}

///|
/// Returns the configured IndexedDB schema version.
pub fn IndexedDbConfig::schema_version(
  self : IndexedDbConfig,
) -> IndexedDbSchemaVersion {
  self.schema_version
}

///|
/// Returns the configured transaction durability mode.
pub fn IndexedDbConfig::durability(self : IndexedDbConfig) -> IdbDurability {
  self.durability
}

///|
/// Returns the declared custom projection object stores.
pub fn IndexedDbConfig::projection_stores(
  self : IndexedDbConfig,
) -> ReadOnlyArray[ProjectionStoreSpec] {
  self.projection_stores
}

///|
/// Returns whether `store` is declared in this configuration's projection stores.
pub fn IndexedDbConfig::has_projection_store(
  self : IndexedDbConfig,
  store : ObjectStoreName,
) -> Bool {
  for spec in self.projection_stores {
    if spec.name() == store {
      return true
    }
  }
  false
}

///|
/// Returns the optional `BroadcastChannel` name for commit notifications.
pub fn IndexedDbConfig::broadcast_channel(
  self : IndexedDbConfig,
) -> BroadcastChannelName? {
  self.broadcast_channel
}
