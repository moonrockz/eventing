///|
pub using @sql {
  type PgIdentifierField,
  type PgConfigError,
  type DurationMillis,
  type PgSchemaName,
  type TablePrefix,
  type PgChannelName,
  type AdvisoryLockKey,
  type PoolConfig,
  type GapPolicy,
  type PgStoreConfig,
  type PgSchemaLayout,
  type RawSql,
  type PgSql,
  type PgParam,
  type PgQuery,
  type SqlStateError,
  type SqlState,
  type PgErrorKind,
  type PgServerErrorInfo,
  type PgErrorClass,
  type StreamConflictSnapshot,
  type UniqueViolationResolution,
  escape_jsonb_operators,
  classify_server_error,
  find_duplicate_event_id,
  resolve_unique_violation,
}

///|
/// Return the version string of the underlying `moonrockz/eventing` core module.
pub fn core_version() -> String {
  @sql.core_version()
}
