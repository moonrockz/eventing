///|
pub using @sql {
  type PgIdentifierField,
  type PgConfigError,
  type PgConnectionField,
  type PgConnectionConfigError,
  type PgConnectionConfig,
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
  type PgTxContext,
  type PgPayloadKind,
  type PgEncodedPayload,
  type PgEncodedMetadata,
  type PgAppendStatus,
  escape_jsonb_operators,
  classify_server_error,
  find_duplicate_event_id,
  resolve_unique_violation,
  string_contains_nul,
  json_contains_nul,
  decode_pg_payload,
  decode_pg_metadata,
  encode_expected_version,
}

///|
/// Return the version string of the underlying `moonrockz/eventing` core module.
pub fn core_version() -> String {
  @sql.core_version()
}
