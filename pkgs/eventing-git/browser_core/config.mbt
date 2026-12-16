///|
/// Typed validation, lifecycle, and storage errors for browser Git journals.
/// Never carries secret token text.
#derive(Eq, Debug)
pub(all) suberror BrowserStoreError {
  InvalidDatabaseName(String)
  InvalidChannelName(String)
  Unavailable(String)
  UnsupportedSchemaVersion(found~ : Int32, max_supported~ : Int32)
  Closed(String)
  StorageError(String)
}

///|
/// Current IndexedDB schema format version for `BrowserGitJournal`.
pub let browser_schema_format_version : Int32 = 1

///|
fn is_valid_browser_identifier(text : String) -> Bool {
  let len = text.length()
  if len == 0 || len > 128 || text.trim().is_empty() {
    return false
  }
  text
  .iter()
  .all(c => {
    let code = c.to_int()
    code >= 0x20 && code != 0x7f
  })
}

///|
/// Validated IndexedDB database name (`1..=128` printable characters, non-whitespace).
#derive(Eq, Compare, Hash, Debug)
pub struct BrowserDbName {
  priv value : String
}

///|
/// Construct a validated `BrowserDbName`.
pub fn BrowserDbName::BrowserDbName(
  text : String,
) -> BrowserDbName raise BrowserStoreError {
  guard is_valid_browser_identifier(text) else {
    raise InvalidDatabaseName(text)
  }
  { value: text, }
}

///|
/// Return the validated database name string.
pub fn BrowserDbName::as_string(self : BrowserDbName) -> String {
  self.value
}

///|
/// Validated Web Platform `BroadcastChannel` name (`1..=128` printable characters, non-whitespace).
#derive(Eq, Compare, Hash, Debug)
pub struct BrowserChannelName {
  priv value : String
}

///|
/// Construct a validated `BrowserChannelName`.
pub fn BrowserChannelName::BrowserChannelName(
  text : String,
) -> BrowserChannelName raise BrowserStoreError {
  guard is_valid_browser_identifier(text) else {
    raise InvalidChannelName(text)
  }
  { value: text, }
}

///|
/// Return the validated channel name string.
pub fn BrowserChannelName::as_string(self : BrowserChannelName) -> String {
  self.value
}

///|
/// Immutable configuration for `BrowserGitJournal`. `Debug` always redacts the GitHub token.
#derive(Eq)
pub struct BrowserJournalConfig {
  priv database : BrowserDbName
  priv broadcast_channel : BrowserChannelName?
  priv github : @github.GitHubConfig
}

///|
/// Construct a validated `BrowserJournalConfig`.
pub fn BrowserJournalConfig::BrowserJournalConfig(
  database~ : BrowserDbName,
  github~ : @github.GitHubConfig,
  broadcast_channel? : BrowserChannelName,
) -> BrowserJournalConfig {
  { database, broadcast_channel, github, }
}

///|
/// Return the configured IndexedDB database name.
pub fn BrowserJournalConfig::database(
  self : BrowserJournalConfig,
) -> BrowserDbName {
  self.database
}

///|
/// Return the optional `BroadcastChannel` name for cross-tab notifications.
pub fn BrowserJournalConfig::broadcast_channel(
  self : BrowserJournalConfig,
) -> BrowserChannelName? {
  self.broadcast_channel
}

///|
/// Return the embedded `GitHubConfig`.
pub fn BrowserJournalConfig::github(
  self : BrowserJournalConfig,
) -> @github.GitHubConfig {
  self.github
}

///|
pub impl @debug.Debug for BrowserJournalConfig with fn to_repr(self) {
  @debug.Repr::record({
    "database": @debug.Repr(self.database),
    "broadcast_channel": @debug.Repr(self.broadcast_channel),
    "github": @debug.Repr(self.github),
  })
}

///|
#derive(ToJson, FromJson)
priv struct QueueNotificationWire {
  format : Int32
  database : String
  branch : String
  local_ref : String
  published : String?
  version : String
}

///|
/// Immutable cross-tab notification emitted after a browser queue CAS commit.
/// Never carries event payloads or secret tokens.
#derive(Eq, Debug)
pub struct QueueNotification {
  priv database : BrowserDbName
  priv branch : @journal.Branch
  priv local_ref : @journal.LocalRef
  priv published : @journal.Oid?
  priv version : Int64
}

///|
/// Construct a `QueueNotification` for a committed queue version (`>= 1`).
pub fn QueueNotification::QueueNotification(
  database~ : BrowserDbName,
  branch~ : @journal.Branch,
  published~ : @journal.Oid?,
  version~ : Int64,
) -> QueueNotification raise BrowserStoreError {
  guard version >= 1L else { raise StorageError("invalid queue version") }
  {
    database,
    branch,
    local_ref: @journal.LocalRef::for_branch(branch),
    published,
    version,
  }
}

///|
pub fn QueueNotification::database(self : QueueNotification) -> BrowserDbName {
  self.database
}

///|
pub fn QueueNotification::branch(self : QueueNotification) -> @journal.Branch {
  self.branch
}

///|
pub fn QueueNotification::local_ref(
  self : QueueNotification,
) -> @journal.LocalRef {
  self.local_ref
}

///|
pub fn QueueNotification::published(self : QueueNotification) -> @journal.Oid? {
  self.published
}

///|
pub fn QueueNotification::version(self : QueueNotification) -> Int64 {
  self.version
}

///|
/// Encode this notification into canonical JSON for `BroadcastChannel` delivery.
pub fn QueueNotification::encode_json(self : QueueNotification) -> String {
  ToJson::to_json(QueueNotificationWire::{
    format: browser_schema_format_version,
    database: self.database.as_string(),
    branch: self.branch.as_string(),
    local_ref: self.local_ref.as_string(),
    published: self.published.map(o => o.as_string()),
    version: self.version.to_string(),
  }).stringify()
}

///|
/// Parse an untrusted `BroadcastChannel` message. Returns `None` on malformed,
/// unsupported-format, or inconsistent payloads instead of throwing.
pub fn QueueNotification::parse_untrusted(raw : String) -> QueueNotification? {
  try {
    let wire : QueueNotificationWire = @json.from_json(@json.parse(raw))
    guard wire.format == browser_schema_format_version else { return None }
    let database = BrowserDbName(wire.database)
    let branch = @journal.Branch(wire.branch)
    let expected_ref = @journal.LocalRef::for_branch(branch)
    guard wire.local_ref == expected_ref.as_string() else { return None }
    let published : @journal.Oid? = match wire.published {
      Some(s) => Some(@journal.Oid(s))
      None => None
    }
    let version = @string.parse_int64(wire.version)
    guard version >= 1L else { return None }
    Some({ database, branch, local_ref: expected_ref, published, version, })
  } catch {
    _ => None
  }
}
