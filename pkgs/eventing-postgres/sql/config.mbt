///|
/// Maximum PostgreSQL identifier length in bytes (`NAMEDATALEN - 1`).
let max_pg_identifier_bytes : Int32 = 63

///|
/// Reserved suffix allowance for `TablePrefix` (`prefix.length() + 18 <= 63`)
/// so every generated table, index, and routine identifier fits within 63 bytes.
let table_prefix_suffix_reserve : Int32 = 18

///|
/// Maximum allowed length for a `TablePrefix` in ASCII bytes (`45`).
let max_table_prefix_bytes : Int32 = max_pg_identifier_bytes -
  table_prefix_suffix_reserve

///|
/// Default pool acquire timeout in milliseconds (`30_000` ms).
let default_pool_acquire_timeout_millis : Int64 = 30_000L

///|
/// Default pool minimum connections (`0`).
let default_pool_min_connections : Int32 = 0

///|
/// Default pool maximum connections (`16`).
let default_pool_max_connections : Int32 = 16

///|
/// Default sequence-gap stall warning threshold in milliseconds (`5_000` ms).
let default_gap_stall_warning_millis : Int64 = 5_000L

///|
/// Default maximum sequence-gap span inspected per catch-up step (`1024`).
let default_gap_max_span : Int32 = 1024

///|
/// 64-bit FNV-1a offset basis.
let fnv1a_offset_basis : UInt64 = 0xcbf29ce484222325UL

///|
/// 64-bit FNV-1a prime.
let fnv1a_prime : UInt64 = 0x00000100000001b3UL

///|
/// Identifies which validated PostgreSQL identifier configuration type failed parsing.
#derive(Eq, Debug)
pub(all) enum PgIdentifierField {
  /// PostgreSQL schema identifier (`PgSchemaName`).
  Schema
  /// PostgreSQL table prefix identifier (`TablePrefix`).
  Prefix
  /// PostgreSQL `LISTEN`/`NOTIFY` channel identifier (`PgChannelName`).
  Channel
}

///|
/// Parse failure raised when constructing validated PostgreSQL configuration values.
#derive(Eq, Debug)
pub suberror PgConfigError {
  /// An identifier (`PgSchemaName`, `TablePrefix`, or `PgChannelName`) is empty.
  EmptyIdentifier(field~ : PgIdentifierField, input~ : String)
  /// An identifier exceeds its maximum PostgreSQL byte length.
  IdentifierTooLong(
    field~ : PgIdentifierField,
    input~ : String,
    max_bytes~ : Int32,
    actual_bytes~ : Int32,
  )
  /// An identifier starts with a digit instead of an ASCII letter (`A-Z`, `a-z`) or underscore (`_`).
  InvalidIdentifierStart(field~ : PgIdentifierField, input~ : String)
  /// An identifier contains a character outside ASCII letters, digits, and underscore (`[A-Za-z0-9_]`),
  /// such as quotes, spaces, semicolons, non-ASCII text, or control characters.
  InvalidIdentifierCharacter(
    field~ : PgIdentifierField,
    input~ : String,
    ch~ : Char,
  )
  /// A `DurationMillis` value is zero or negative.
  NonPositiveDuration(millis~ : Int64)
  /// `PoolConfig.min_connections` is negative.
  NegativeMinConnections(min_connections~ : Int32)
  /// `PoolConfig.max_connections` is zero or negative.
  NonPositiveMaxConnections(max_connections~ : Int32)
  /// `PoolConfig.min_connections` exceeds `PoolConfig.max_connections`.
  MinExceedsMaxConnections(min_connections~ : Int32, max_connections~ : Int32)
}

///|
fn is_ascii_alpha_or_underscore(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code == 95
}

///|
fn is_ascii_digit(c : Char) -> Bool {
  let code = c.to_int()
  code >= 48 && code <= 57
}

///|
fn is_pg_identifier_char(c : Char) -> Bool {
  is_ascii_alpha_or_underscore(c) || is_ascii_digit(c)
}

///|
fn parse_pg_identifier(
  field : PgIdentifierField,
  text : String,
  max_bytes : Int32,
) -> String raise PgConfigError {
  if text.is_empty() {
    raise PgConfigError::EmptyIdentifier(field~, input=text)
  }
  let mut first_char : Char? = None
  for c in text {
    if first_char is None {
      first_char = Some(c)
    }
    if !is_pg_identifier_char(c) {
      raise PgConfigError::InvalidIdentifierCharacter(field~, input=text, ch=c)
    }
  }
  match first_char {
    Some(first) =>
      if !is_ascii_alpha_or_underscore(first) {
        raise PgConfigError::InvalidIdentifierStart(field~, input=text)
      }
    None => raise PgConfigError::EmptyIdentifier(field~, input=text)
  }
  // Every character is strictly ASCII, so UTF-16 length equals UTF-8 byte length.
  let actual_bytes = text.length()
  if actual_bytes > max_bytes {
    raise PgConfigError::IdentifierTooLong(
      field~,
      input=text,
      max_bytes~,
      actual_bytes~,
    )
  }
  text
}

///|
fn fnv1a_update_bytes(hash : UInt64, bytes : Bytes) -> UInt64 {
  let mut acc = hash
  for b in bytes {
    acc = (acc ^ b.to_uint64()) * fnv1a_prime
  }
  acc
}

///|
fn fnv1a_update_byte(hash : UInt64, byte : Byte) -> UInt64 {
  (hash ^ byte.to_uint64()) * fnv1a_prime
}

///|
/// A validated, strictly positive duration measured in milliseconds (`>= 1`).
#derive(Eq, Compare, Hash, Debug)
pub struct DurationMillis {
  priv millis : Int64
}

///|
/// Parse a strictly positive millisecond count (`>= 1`) into a `DurationMillis`.
///
/// Rejects zero and negative values with `PgConfigError::NonPositiveDuration`.
pub fn DurationMillis::DurationMillis(
  millis : Int64,
) -> DurationMillis raise PgConfigError {
  if millis <= 0L {
    raise PgConfigError::NonPositiveDuration(millis~)
  }
  DurationMillis::{ millis, }
}

///|
/// Return the duration value in milliseconds.
pub fn DurationMillis::millis(self : DurationMillis) -> Int64 {
  self.millis
}

///|
pub impl Show for DurationMillis with fn output(self, logger) {
  logger.write_string(self.millis.to_string())
  logger.write_string("ms")
}

///|
/// A validated PostgreSQL schema identifier (`[A-Za-z_][A-Za-z0-9_]*`, 1..=63 ASCII bytes).
#derive(Eq, Compare, Hash, Debug)
pub struct PgSchemaName {
  priv value : String
}

///|
/// Parse raw text into a `PgSchemaName`.
///
/// Requires a non-empty ASCII identifier matching `[A-Za-z_][A-Za-z0-9_]*` with length `1..=63`
/// bytes so schema names can be double-quoted into DDL safely without SQL injection risk.
pub fn PgSchemaName::PgSchemaName(
  text : String,
) -> PgSchemaName raise PgConfigError {
  let value = parse_pg_identifier(
    PgIdentifierField::Schema,
    text,
    max_pg_identifier_bytes,
  )
  PgSchemaName::{ value, }
}

///|
/// Return the default PostgreSQL `"public"` schema name.
pub fn PgSchemaName::public_schema() -> PgSchemaName {
  PgSchemaName::{ value: "public", }
}

///|
/// Return the default `PgSchemaName` (`"public"`).
pub fn PgSchemaName::default() -> PgSchemaName {
  PgSchemaName::public_schema()
}

///|
pub impl Default for PgSchemaName with fn default() {
  PgSchemaName::default()
}

///|
/// Return the unquoted canonical identifier text of this `PgSchemaName`.
pub fn PgSchemaName::as_string(self : PgSchemaName) -> String {
  self.value
}

///|
/// Return the double-quoted PostgreSQL SQL identifier for this `PgSchemaName`.
pub fn PgSchemaName::quoted(self : PgSchemaName) -> String {
  "\"" + self.value + "\""
}

///|
pub impl Show for PgSchemaName with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// A validated table prefix for Eventing PostgreSQL tables, indexes, and routines.
///
/// Either empty (via `TablePrefix::none()`) or an ASCII identifier matching
/// `[A-Za-z_][A-Za-z0-9_]*` with `prefix.length() + 18 <= 63` (`1..=45` bytes).
#derive(Eq, Compare, Hash, Debug)
pub struct TablePrefix {
  priv value : String
}

///|
/// Parse raw non-empty text into a `TablePrefix`.
///
/// Rejects empty strings (use `TablePrefix::none()` for no prefix), invalid identifier characters,
/// digit-leading text, and prefixes longer than `45` bytes (`prefix.length() + 18 <= 63`).
pub fn TablePrefix::TablePrefix(
  text : String,
) -> TablePrefix raise PgConfigError {
  let value = parse_pg_identifier(
    PgIdentifierField::Prefix,
    text,
    max_table_prefix_bytes,
  )
  TablePrefix::{ value, }
}

///|
/// Return an empty `TablePrefix` (`""`), valid by construction.
pub fn TablePrefix::none() -> TablePrefix {
  TablePrefix::{ value: "", }
}

///|
/// Return the default `TablePrefix` (`"eventing_"`).
pub fn TablePrefix::default_prefix() -> TablePrefix {
  TablePrefix::{ value: "eventing_", }
}

///|
/// Return the default `TablePrefix` (`"eventing_"`).
pub fn TablePrefix::default() -> TablePrefix {
  TablePrefix::default_prefix()
}

///|
pub impl Default for TablePrefix with fn default() {
  TablePrefix::default()
}

///|
/// Return the raw prefix string (empty when constructed via `TablePrefix::none()`).
pub fn TablePrefix::as_string(self : TablePrefix) -> String {
  self.value
}

///|
/// Return whether this `TablePrefix` is empty.
pub fn TablePrefix::is_empty(self : TablePrefix) -> Bool {
  self.value.is_empty()
}

///|
pub impl Show for TablePrefix with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// A validated PostgreSQL `LISTEN`/`NOTIFY` channel identifier
/// (`[A-Za-z_][A-Za-z0-9_]*`, 1..=63 ASCII bytes).
#derive(Eq, Compare, Hash, Debug)
pub struct PgChannelName {
  priv value : String
}

///|
/// Parse raw text into a `PgChannelName`.
///
/// Requires a non-empty ASCII identifier matching `[A-Za-z_][A-Za-z0-9_]*` with length `1..=63`
/// bytes so channel names can be safely used in `LISTEN` and `pg_notify`.
pub fn PgChannelName::PgChannelName(
  text : String,
) -> PgChannelName raise PgConfigError {
  let value = parse_pg_identifier(
    PgIdentifierField::Channel,
    text,
    max_pg_identifier_bytes,
  )
  PgChannelName::{ value, }
}

///|
/// Return the unquoted canonical identifier text of this `PgChannelName`.
pub fn PgChannelName::as_string(self : PgChannelName) -> String {
  self.value
}

///|
/// Return the double-quoted PostgreSQL SQL identifier for this `PgChannelName`.
pub fn PgChannelName::quoted(self : PgChannelName) -> String {
  "\"" + self.value + "\""
}

///|
pub impl Show for PgChannelName with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// An immutable 64-bit PostgreSQL advisory lock key for leader election and schema bootstrap.
#derive(Eq, Compare, Hash, Debug)
pub struct AdvisoryLockKey {
  priv key : Int64
}

///|
/// Construct an `AdvisoryLockKey` directly from an `Int64`.
pub fn AdvisoryLockKey::AdvisoryLockKey(key : Int64) -> AdvisoryLockKey {
  AdvisoryLockKey::{ key, }
}

///|
/// Construct an `AdvisoryLockKey` from an explicit `Int64` value.
pub fn AdvisoryLockKey::from_int64(key : Int64) -> AdvisoryLockKey {
  AdvisoryLockKey::{ key, }
}

///|
/// Derive a deterministic 64-bit FNV-1a `AdvisoryLockKey` from a `PgSchemaName` and
/// `@eventing.ProjectionName`.
///
/// Inserts a `0x00` separator byte between the schema and projection names so distinct pairs
/// cannot alias on concatenation boundaries.
pub fn AdvisoryLockKey::for_projection(
  schema : PgSchemaName,
  projection : @eventing.ProjectionName,
) -> AdvisoryLockKey {
  let mut hash = fnv1a_offset_basis
  hash = fnv1a_update_bytes(hash, @utf8.encode(schema.as_string()))
  hash = fnv1a_update_byte(hash, b'\x00')
  hash = fnv1a_update_bytes(hash, @utf8.encode(projection.as_string()))
  AdvisoryLockKey::{ key: hash.reinterpret_as_int64(), }
}

///|
/// Derive a deterministic 64-bit FNV-1a `AdvisoryLockKey` for serializing idempotent schema
/// bootstrap transactions for `(schema, table_prefix)`.
pub fn AdvisoryLockKey::for_schema_bootstrap(
  schema : PgSchemaName,
  table_prefix : TablePrefix,
) -> AdvisoryLockKey {
  let mut hash = fnv1a_offset_basis
  hash = fnv1a_update_bytes(hash, @utf8.encode("eventing:bootstrap"))
  hash = fnv1a_update_byte(hash, b'\x00')
  hash = fnv1a_update_bytes(hash, @utf8.encode(schema.as_string()))
  hash = fnv1a_update_byte(hash, b'\x00')
  hash = fnv1a_update_bytes(hash, @utf8.encode(table_prefix.as_string()))
  AdvisoryLockKey::{ key: hash.reinterpret_as_int64(), }
}

///|
/// Return the underlying `Int64` advisory lock key passed to `pg_try_advisory_lock` /
/// `pg_advisory_xact_lock`.
pub fn AdvisoryLockKey::to_int64(self : AdvisoryLockKey) -> Int64 {
  self.key
}

///|
pub impl Show for AdvisoryLockKey with fn output(self, logger) {
  logger.write_string(self.key.to_string())
}

///|
/// Validated connection pool sizing and acquire-timeout bounds for PostgreSQL.
///
/// Guarantees `min_connections >= 0`, `max_connections >= 1`,
/// `min_connections <= max_connections`, and `acquire_timeout >= 1` ms.
#derive(Eq, Debug)
pub struct PoolConfig {
  priv min_connections : Int32
  priv max_connections : Int32
  priv acquire_timeout : DurationMillis
}

///|
/// Parse connection pool bounds into a validated `PoolConfig`.
///
/// Rejects `min_connections < 0`, `max_connections <= 0`, and
/// `min_connections > max_connections` with typed `PgConfigError` variants.
pub fn PoolConfig::PoolConfig(
  min_connections~ : Int32 = default_pool_min_connections,
  max_connections~ : Int32 = default_pool_max_connections,
  acquire_timeout~ : DurationMillis = DurationMillis::{
    millis: default_pool_acquire_timeout_millis,
  },
) -> PoolConfig raise PgConfigError {
  if min_connections < 0 {
    raise PgConfigError::NegativeMinConnections(min_connections~)
  }
  if max_connections <= 0 {
    raise PgConfigError::NonPositiveMaxConnections(max_connections~)
  }
  if min_connections > max_connections {
    raise PgConfigError::MinExceedsMaxConnections(
      min_connections~,
      max_connections~,
    )
  }
  PoolConfig::{ min_connections, max_connections, acquire_timeout, }
}

///|
/// Return the default `PoolConfig` (`min_connections = 0`, `max_connections = 16`,
/// `acquire_timeout = 30_000` ms).
pub fn PoolConfig::default() -> PoolConfig {
  PoolConfig::{
    min_connections: default_pool_min_connections,
    max_connections: default_pool_max_connections,
    acquire_timeout: DurationMillis::{
      millis: default_pool_acquire_timeout_millis,
    },
  }
}

///|
pub impl Default for PoolConfig with fn default() {
  PoolConfig::default()
}

///|
/// Return the validated minimum connection count (`>= 0`).
pub fn PoolConfig::min_connections(self : PoolConfig) -> Int32 {
  self.min_connections
}

///|
/// Return the validated maximum connection count (`>= 1`).
pub fn PoolConfig::max_connections(self : PoolConfig) -> Int32 {
  self.max_connections
}

///|
/// Return the validated pool acquire timeout duration (`>= 1` ms).
pub fn PoolConfig::acquire_timeout(self : PoolConfig) -> DurationMillis {
  self.acquire_timeout
}

///|
/// Validated policy controlling sequence-gap stall reporting and per-step gap inspection span.
///
/// `stall_warning_threshold` is strictly for observability and stall reporting; it never causes
/// catch-up to skip an active transaction.
#derive(Eq, Debug)
pub struct GapPolicy {
  priv stall_warning_threshold : DurationMillis
  priv max_gap_span : @eventing.BatchSize
}

///|
fn default_max_gap_span() -> @eventing.BatchSize {
  try! @eventing.BatchSize(default_gap_max_span)
}

///|
/// Construct an immutable `GapPolicy` from validated `DurationMillis` and `@eventing.BatchSize`
/// values.
pub fn GapPolicy::GapPolicy(
  stall_warning_threshold~ : DurationMillis = DurationMillis::{
    millis: default_gap_stall_warning_millis,
  },
  max_gap_span~ : @eventing.BatchSize = default_max_gap_span(),
) -> GapPolicy {
  GapPolicy::{ stall_warning_threshold, max_gap_span, }
}

///|
/// Return the default `GapPolicy` (`stall_warning_threshold = 5_000` ms, `max_gap_span = 1024`).
pub fn GapPolicy::default() -> GapPolicy {
  GapPolicy::GapPolicy()
}

///|
pub impl Default for GapPolicy with fn default() {
  GapPolicy::default()
}

///|
/// Return the elapsed duration after which an unresolved sequence gap emits a stall warning.
pub fn GapPolicy::stall_warning_threshold(self : GapPolicy) -> DurationMillis {
  self.stall_warning_threshold
}

///|
/// Return the maximum number of sequence slots inspected per catch-up step.
pub fn GapPolicy::max_gap_span(self : GapPolicy) -> @eventing.BatchSize {
  self.max_gap_span
}

///|
/// Return a new `GapPolicy` with `stall_warning_threshold` replaced, leaving `self` unchanged.
pub fn GapPolicy::with_stall_warning_threshold(
  self : GapPolicy,
  stall_warning_threshold : DurationMillis,
) -> GapPolicy {
  GapPolicy::{ stall_warning_threshold, max_gap_span: self.max_gap_span, }
}

///|
/// Return a new `GapPolicy` with `max_gap_span` replaced, leaving `self` unchanged.
pub fn GapPolicy::with_max_gap_span(
  self : GapPolicy,
  max_gap_span : @eventing.BatchSize,
) -> GapPolicy {
  GapPolicy::{
    stall_warning_threshold: self.stall_warning_threshold,
    max_gap_span,
  }
}

///|
/// Immutable PostgreSQL event store configuration bundle holding validated schema, table prefix,
/// optional `LISTEN`/`NOTIFY` channel, connection pool bounds, and an explicit `@eventing.Clock`.
pub struct PgStoreConfig {
  priv schema : PgSchemaName
  priv table_prefix : TablePrefix
  priv notify_channel : PgChannelName?
  priv pool : PoolConfig
  priv clock : @eventing.Clock
}

///|
/// Construct an immutable `PgStoreConfig` from validated primitives and an explicit `@eventing.Clock`.
///
/// Defaults to `schema = PgSchemaName::public_schema()`, `table_prefix = TablePrefix::default_prefix()`,
/// `notify_channel = None`, and `pool = PoolConfig::default()`.
pub fn PgStoreConfig::PgStoreConfig(
  clock~ : @eventing.Clock,
  schema~ : PgSchemaName = PgSchemaName::public_schema(),
  table_prefix~ : TablePrefix = TablePrefix::default_prefix(),
  notify_channel~ : PgChannelName? = None,
  pool~ : PoolConfig = PoolConfig::default(),
) -> PgStoreConfig {
  PgStoreConfig::{ schema, table_prefix, notify_channel, pool, clock, }
}

///|
/// Return the configured `PgSchemaName`.
pub fn PgStoreConfig::schema(self : PgStoreConfig) -> PgSchemaName {
  self.schema
}

///|
/// Return the configured `TablePrefix`.
pub fn PgStoreConfig::table_prefix(self : PgStoreConfig) -> TablePrefix {
  self.table_prefix
}

///|
/// Return the optional `PgChannelName` used for transactional `pg_notify` wake-ups.
pub fn PgStoreConfig::notify_channel(self : PgStoreConfig) -> PgChannelName? {
  self.notify_channel
}

///|
/// Return the configured `PoolConfig`.
pub fn PgStoreConfig::pool(self : PgStoreConfig) -> PoolConfig {
  self.pool
}

///|
/// Return the injected `@eventing.Clock`.
pub fn PgStoreConfig::clock(self : PgStoreConfig) -> @eventing.Clock {
  self.clock
}

///|
/// Return a new `PgStoreConfig` with `schema` replaced, leaving `self` unchanged.
pub fn PgStoreConfig::with_schema(
  self : PgStoreConfig,
  schema : PgSchemaName,
) -> PgStoreConfig {
  PgStoreConfig::{
    schema,
    table_prefix: self.table_prefix,
    notify_channel: self.notify_channel,
    pool: self.pool,
    clock: self.clock,
  }
}

///|
/// Return a new `PgStoreConfig` with `table_prefix` replaced, leaving `self` unchanged.
pub fn PgStoreConfig::with_table_prefix(
  self : PgStoreConfig,
  table_prefix : TablePrefix,
) -> PgStoreConfig {
  PgStoreConfig::{
    schema: self.schema,
    table_prefix,
    notify_channel: self.notify_channel,
    pool: self.pool,
    clock: self.clock,
  }
}

///|
/// Return a new `PgStoreConfig` with `notify_channel` replaced, leaving `self` unchanged.
pub fn PgStoreConfig::with_notify_channel(
  self : PgStoreConfig,
  notify_channel : PgChannelName?,
) -> PgStoreConfig {
  PgStoreConfig::{
    schema: self.schema,
    table_prefix: self.table_prefix,
    notify_channel,
    pool: self.pool,
    clock: self.clock,
  }
}

///|
/// Return a new `PgStoreConfig` with `pool` replaced, leaving `self` unchanged.
pub fn PgStoreConfig::with_pool(
  self : PgStoreConfig,
  pool : PoolConfig,
) -> PgStoreConfig {
  PgStoreConfig::{
    schema: self.schema,
    table_prefix: self.table_prefix,
    notify_channel: self.notify_channel,
    pool,
    clock: self.clock,
  }
}

///|
/// Return a new `PgStoreConfig` with `clock` replaced, leaving `self` unchanged.
pub fn PgStoreConfig::with_clock(
  self : PgStoreConfig,
  clock : @eventing.Clock,
) -> PgStoreConfig {
  PgStoreConfig::{
    schema: self.schema,
    table_prefix: self.table_prefix,
    notify_channel: self.notify_channel,
    pool: self.pool,
    clock,
  }
}

///|
/// Default PostgreSQL TCP port (`5432`).
let default_pg_port : Int32 = 5432

///|
/// Minimum valid TCP port number (`1`).
let min_pg_port : Int32 = 1

///|
/// Maximum valid TCP port number (`65535`).
let max_pg_port : Int32 = 65535

///|
/// Identifies which validated PostgreSQL connection setting failed parsing.
#derive(Eq, Debug)
pub(all) enum PgConnectionField {
  /// PostgreSQL server host name or IP address.
  Host
  /// PostgreSQL authentication role/user name.
  User
  /// PostgreSQL database name.
  Database
}

///|
/// Parse failure raised when constructing a `PgConnectionConfig` from invalid connection settings.
#derive(Eq, Debug)
pub suberror PgConnectionConfigError {
  /// A required connection field (`Host`, `User`, or `Database`) is empty.
  EmptyField(field~ : PgConnectionField, input~ : String)
  /// A connection field starts or ends with whitespace.
  SurroundingWhitespace(field~ : PgConnectionField, input~ : String)
  /// A connection field contains an ASCII control character (`<= 0x1F` or `0x7F`).
  ControlCharacter(field~ : PgConnectionField, input~ : String, ch~ : Char)
  /// A TCP port number lies outside `1..=65535`.
  InvalidPort(port~ : Int32)
}

///|
fn is_ascii_control_char(c : Char) -> Bool {
  let code = c.to_int()
  code <= 31 || code == 127
}

///|
fn is_ascii_whitespace_char(c : Char) -> Bool {
  let code = c.to_int()
  code == 32 || (code >= 9 && code <= 13)
}

///|
fn parse_connection_field(
  field : PgConnectionField,
  text : String,
) -> String raise PgConnectionConfigError {
  if text.is_empty() {
    raise PgConnectionConfigError::EmptyField(field~, input=text)
  }
  let mut first_char : Char? = None
  let mut last_char : Char? = None
  for c in text {
    if first_char is None {
      first_char = Some(c)
    }
    last_char = Some(c)
    if is_ascii_control_char(c) {
      raise PgConnectionConfigError::ControlCharacter(field~, input=text, ch=c)
    }
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if is_ascii_whitespace_char(first) || is_ascii_whitespace_char(last) {
        raise PgConnectionConfigError::SurroundingWhitespace(field~, input=text)
      }
    _ => raise PgConnectionConfigError::EmptyField(field~, input=text)
  }
  text
}

///|
fn parse_pg_port(port : Int32) -> Int32 raise PgConnectionConfigError {
  if port < min_pg_port || port > max_pg_port {
    raise PgConnectionConfigError::InvalidPort(port~)
  }
  port
}

///|
/// Validated immutable PostgreSQL connection settings (`host`, `port`, `user`, `password`,
/// `database`).
///
/// `password` is stored as an opaque `String` because PostgreSQL accepts arbitrary (including
/// empty, for trust authentication) password text; `Show` redacts `password`.
#derive(Eq)
pub struct PgConnectionConfig {
  priv host : String
  priv port : Int32
  priv user : String
  priv password : String
  priv database : String
}

///|
/// Parse raw PostgreSQL connection parameters into an immutable `PgConnectionConfig`.
///
/// Rejects empty, whitespace-padded, or control-character `host`, `user`, or `database` values,
/// and rejects TCP ports outside `1..=65535`. `password` is opaque and defaults to `""`.
pub fn PgConnectionConfig::PgConnectionConfig(
  host~ : String,
  port~ : Int32 = default_pg_port,
  user~ : String,
  password~ : String = "",
  database~ : String,
) -> PgConnectionConfig raise PgConnectionConfigError {
  let valid_host = parse_connection_field(PgConnectionField::Host, host)
  let valid_port = parse_pg_port(port)
  let valid_user = parse_connection_field(PgConnectionField::User, user)
  let valid_database = parse_connection_field(
    PgConnectionField::Database,
    database,
  )
  PgConnectionConfig::{
    host: valid_host,
    port: valid_port,
    user: valid_user,
    password,
    database: valid_database,
  }
}

///|
/// Return the validated PostgreSQL server host.
pub fn PgConnectionConfig::host(self : PgConnectionConfig) -> String {
  self.host
}

///|
/// Return the validated PostgreSQL TCP port (`1..=65535`).
pub fn PgConnectionConfig::port(self : PgConnectionConfig) -> Int32 {
  self.port
}

///|
/// Return the validated PostgreSQL role/user name.
pub fn PgConnectionConfig::user(self : PgConnectionConfig) -> String {
  self.user
}

///|
/// Return the configured PostgreSQL password (opaque string, may be empty).
pub fn PgConnectionConfig::password(self : PgConnectionConfig) -> String {
  self.password
}

///|
/// Return the validated PostgreSQL database name.
pub fn PgConnectionConfig::database(self : PgConnectionConfig) -> String {
  self.database
}

///|
/// Return a new `PgConnectionConfig` with `host` replaced after validation, leaving `self` unchanged.
pub fn PgConnectionConfig::with_host(
  self : PgConnectionConfig,
  host : String,
) -> PgConnectionConfig raise PgConnectionConfigError {
  let valid_host = parse_connection_field(PgConnectionField::Host, host)
  PgConnectionConfig::{
    host: valid_host,
    port: self.port,
    user: self.user,
    password: self.password,
    database: self.database,
  }
}

///|
/// Return a new `PgConnectionConfig` with `port` replaced after validation, leaving `self` unchanged.
pub fn PgConnectionConfig::with_port(
  self : PgConnectionConfig,
  port : Int32,
) -> PgConnectionConfig raise PgConnectionConfigError {
  let valid_port = parse_pg_port(port)
  PgConnectionConfig::{
    host: self.host,
    port: valid_port,
    user: self.user,
    password: self.password,
    database: self.database,
  }
}

///|
/// Return a new `PgConnectionConfig` with `user` replaced after validation, leaving `self` unchanged.
pub fn PgConnectionConfig::with_user(
  self : PgConnectionConfig,
  user : String,
) -> PgConnectionConfig raise PgConnectionConfigError {
  let valid_user = parse_connection_field(PgConnectionField::User, user)
  PgConnectionConfig::{
    host: self.host,
    port: self.port,
    user: valid_user,
    password: self.password,
    database: self.database,
  }
}

///|
/// Return a new `PgConnectionConfig` with `password` replaced, leaving `self` unchanged.
pub fn PgConnectionConfig::with_password(
  self : PgConnectionConfig,
  password : String,
) -> PgConnectionConfig {
  PgConnectionConfig::{
    host: self.host,
    port: self.port,
    user: self.user,
    password,
    database: self.database,
  }
}

///|
/// Return a new `PgConnectionConfig` with `database` replaced after validation, leaving `self` unchanged.
pub fn PgConnectionConfig::with_database(
  self : PgConnectionConfig,
  database : String,
) -> PgConnectionConfig raise PgConnectionConfigError {
  let valid_database = parse_connection_field(
    PgConnectionField::Database,
    database,
  )
  PgConnectionConfig::{
    host: self.host,
    port: self.port,
    user: self.user,
    password: self.password,
    database: valid_database,
  }
}

///|
/// Render a connection summary with the password redacted.
pub impl Show for PgConnectionConfig with fn output(self, logger) {
  logger.write_string("postgres://")
  logger.write_string(self.user)
  logger.write_string(":***@")
  logger.write_string(self.host)
  logger.write_char(':')
  logger.write_string(self.port.to_string())
  logger.write_char('/')
  logger.write_string(self.database)
}
