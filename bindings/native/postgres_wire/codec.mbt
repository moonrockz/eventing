///|
/// Four-target pure wire codecs for PostgreSQL `@sql` types, `@moondb` values/rows/exec results,
/// root PostgreSQL DTOs, and bridge-level error envelopes.

///|
/// Encode a `UInt64` as a canonical decimal JSON string.
pub fn encode_uint64(value : UInt64) -> Json {
  Json::string(value.to_string())
}

///|
/// Parse a strict canonical unsigned 64-bit decimal string (`"0"` .. `"18446744073709551615"`).
pub fn parse_uint64_decimal(
  raw : String,
  field~ : String,
) -> UInt64 raise @wire.WireDecodeError {
  if raw.is_empty() {
    raise @wire.WireDecodeError::InvalidDomainValue(
      field~,
      reason="empty unsigned 64-bit integer string",
    )
  }
  if raw.length() > 1 && raw.code_unit_at(0) == '0' {
    raise @wire.WireDecodeError::InvalidDomainValue(
      field~,
      reason="non-canonical leading zero in '\{raw}'",
    )
  }
  let max_u64 : UInt64 = 18446744073709551615UL
  let mut acc : UInt64 = 0UL
  for i in 0..<raw.length() {
    let cu = raw.code_unit_at(i).to_int()
    if cu < 48 || cu > 57 {
      raise @wire.WireDecodeError::InvalidDomainValue(
        field~,
        reason="invalid character in unsigned 64-bit integer '\{raw}'",
      )
    }
    let digit = (cu - 48).to_uint64()
    if acc > (max_u64 - digit) / 10UL {
      raise @wire.WireDecodeError::InvalidDomainValue(
        field~,
        reason="unsigned 64-bit integer overflow for '\{raw}'",
      )
    }
    acc = acc * 10UL + digit
  }
  acc
}

///|
/// Require a JSON string encoding a strict unsigned 64-bit decimal integer.
pub fn expect_uint64(
  value : Json,
  field~ : String,
) -> UInt64 raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field~)
  parse_uint64_decimal(raw, field~)
}

///|
/// Encode a `@sql.PgSchemaName` as a JSON string.
pub fn encode_pg_schema_name(schema : @sql.PgSchemaName) -> Json {
  Json::string(schema.as_string())
}

///|
/// Decode a `@sql.PgSchemaName` from a JSON string.
pub fn decode_pg_schema_name(
  value : Json,
) -> @sql.PgSchemaName raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field="schema")
  @sql.PgSchemaName(raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="schema",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.TablePrefix` as a JSON string.
pub fn encode_table_prefix(prefix : @sql.TablePrefix) -> Json {
  Json::string(prefix.as_string())
}

///|
/// Decode a `@sql.TablePrefix` from a JSON string.
pub fn decode_table_prefix(
  value : Json,
) -> @sql.TablePrefix raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field="tablePrefix")
  @sql.TablePrefix(raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="tablePrefix",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.PgChannelName` as a JSON string.
pub fn encode_pg_channel_name(channel : @sql.PgChannelName) -> Json {
  Json::string(channel.as_string())
}

///|
/// Decode a `@sql.PgChannelName` from a JSON string.
pub fn decode_pg_channel_name(
  value : Json,
) -> @sql.PgChannelName raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field="channel")
  @sql.PgChannelName(raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="channel",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.DurationMillis` as a signed 64-bit decimal JSON string.
pub fn encode_duration_millis(duration : @sql.DurationMillis) -> Json {
  @wire.encode_int64(duration.millis())
}

///|
/// Decode a `@sql.DurationMillis` from a signed 64-bit decimal JSON string.
pub fn decode_duration_millis(
  value : Json,
) -> @sql.DurationMillis raise @wire.WireDecodeError {
  let ms = @wire.expect_int64(value, field="durationMillis")
  @sql.DurationMillis(ms) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="durationMillis",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.AdvisoryLockKey` as a signed 64-bit decimal JSON string.
pub fn encode_advisory_lock_key(key : @sql.AdvisoryLockKey) -> Json {
  @wire.encode_int64(key.to_int64())
}

///|
/// Decode a `@sql.AdvisoryLockKey` from a signed 64-bit decimal JSON string.
pub fn decode_advisory_lock_key(
  value : Json,
) -> @sql.AdvisoryLockKey raise @wire.WireDecodeError {
  let raw = @wire.expect_int64(value, field="lockKey")
  @sql.AdvisoryLockKey(raw)
}

///|
/// Encode a `@sql.SqlState` as a JSON string.
pub fn encode_sql_state(state : @sql.SqlState) -> Json {
  Json::string(state.as_string())
}

///|
/// Decode a `@sql.SqlState` from a JSON string.
pub fn decode_sql_state(
  value : Json,
) -> @sql.SqlState raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field="sqlstate")
  @sql.SqlState(raw) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="sqlstate",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.PgXid8` as an unsigned 64-bit decimal JSON string.
pub fn encode_pg_xid8(xid : @sql.PgXid8) -> Json {
  encode_uint64(xid.to_uint64())
}

///|
/// Decode a `@sql.PgXid8` from an unsigned 64-bit decimal JSON string.
pub fn decode_pg_xid8(value : Json) -> @sql.PgXid8 raise @wire.WireDecodeError {
  let raw = @wire.expect_string(value, field="xid8")
  let parsed = parse_uint64_decimal(raw, field="xid8")
  @sql.PgXid8(parsed) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="xid8",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.PgTxSnapshot` as `{"xmin": "<uint64>", "xmax": "<uint64>"}`.
pub fn encode_pg_tx_snapshot(snapshot : @sql.PgTxSnapshot) -> Json {
  @wire.obj([
    ("xmin", encode_pg_xid8(snapshot.xmin())),
    ("xmax", encode_pg_xid8(snapshot.xmax())),
  ])
}

///|
/// Decode a `@sql.PgTxSnapshot` from `{"xmin": "<uint64>", "xmax": "<uint64>"}`.
pub fn decode_pg_tx_snapshot(
  value : Json,
) -> @sql.PgTxSnapshot raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PgTxSnapshot")
  let xmin = decode_pg_xid8(@wire.require_field(map, "xmin"))
  let xmax = decode_pg_xid8(@wire.require_field(map, "xmax"))
  @sql.PgTxSnapshot(xmin~, xmax~) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="pgTxSnapshot",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.PgConnectionConfig` as camelCase JSON.
pub fn encode_pg_connection_config(config : @sql.PgConnectionConfig) -> Json {
  @wire.obj([
    ("host", Json::string(config.host())),
    ("port", @wire.encode_int32(config.port())),
    ("user", Json::string(config.user())),
    ("password", Json::string(config.password())),
    ("database", Json::string(config.database())),
  ])
}

///|
/// Decode a `@sql.PgConnectionConfig` from camelCase JSON.
pub fn decode_pg_connection_config(
  value : Json,
) -> @sql.PgConnectionConfig raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PgConnectionConfig")
  let host = @wire.expect_string(@wire.require_field(map, "host"), field="host")
  let port : Int32? = match map.get("port") {
    Some(v) => Some(@wire.expect_int32(v, field="port"))
    None => None
  }
  let user = @wire.expect_string(@wire.require_field(map, "user"), field="user")
  let password : String? = match map.get("password") {
    Some(v) => Some(@wire.expect_string(v, field="password"))
    None => None
  }
  let database = @wire.expect_string(
    @wire.require_field(map, "database"),
    field="database",
  )
  @sql.PgConnectionConfig(host~, port?, user~, password?, database~) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="pgConnectionConfig",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `@sql.PoolConfig` as camelCase JSON.
pub fn encode_pool_config(config : @sql.PoolConfig) -> Json {
  @wire.obj([
    ("minConnections", @wire.encode_int32(config.min_connections())),
    ("maxConnections", @wire.encode_int32(config.max_connections())),
    ("acquireTimeoutMillis", encode_duration_millis(config.acquire_timeout())),
  ])
}

///|
/// Decode a `@sql.PoolConfig` from camelCase JSON.
pub fn decode_pool_config(
  value : Json,
) -> @sql.PoolConfig raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PoolConfig")
  let min_connections : Int32? = match map.get("minConnections") {
    Some(v) => Some(@wire.expect_int32(v, field="minConnections"))
    None => None
  }
  let max_connections : Int32? = match map.get("maxConnections") {
    Some(v) => Some(@wire.expect_int32(v, field="maxConnections"))
    None => None
  }
  let acquire_timeout : @sql.DurationMillis? = match
    map.get("acquireTimeoutMillis") {
    Some(v) => Some(decode_duration_millis(v))
    None => None
  }
  @sql.PoolConfig(min_connections?, max_connections?, acquire_timeout?) catch {
    err =>
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="poolConfig",
        reason=@debug.to_string(err),
      )
  }
}

///|
/// Encode a `ClockModeDto` as externally tagged camelCase JSON.
pub fn encode_clock_mode_dto(mode : ClockModeDto) -> Json {
  match mode {
    System => @wire.tag_unit("system")
    Fixed(ts) =>
      @wire.tag_value(
        "fixed",
        @wire.obj([("epochMillis", @wire.encode_int64(ts.epoch_millis()))]),
      )
    Custom(ts) =>
      @wire.tag_value(
        "custom",
        @wire.obj([("initialMillis", @wire.encode_int64(ts.epoch_millis()))]),
      )
  }
}

///|
/// Decode a `ClockModeDto` from externally tagged camelCase JSON.
pub fn decode_clock_mode_dto(
  value : Json,
) -> ClockModeDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="ClockModeDto")
  match tag {
    "system" => {
      @wire.expect_unit_payload(payload, context="ClockModeDto.system")
      ClockModeDto::System
    }
    "fixed" => {
      let map = @wire.expect_object(payload, context="ClockModeDto.fixed")
      let ts = @wire.decode_timestamp(@wire.require_field(map, "epochMillis"))
      ClockModeDto::Fixed(ts)
    }
    "custom" => {
      let map = @wire.expect_object(payload, context="ClockModeDto.custom")
      let ts = @wire.decode_timestamp(@wire.require_field(map, "initialMillis"))
      ClockModeDto::Custom(ts)
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="ClockModeDto", tag~)
  }
}

///|
/// Encode a `PgStoreConfigDto` as camelCase JSON.
pub fn encode_pg_store_config_dto(config : PgStoreConfigDto) -> Json {
  let fields : Array[(String, Json)] = [
    ("clockMode", encode_clock_mode_dto(config.clock_mode)),
    ("schema", encode_pg_schema_name(config.schema)),
    ("tablePrefix", encode_table_prefix(config.table_prefix)),
  ]
  if config.notify_channel is Some(ch) {
    fields.push(("notifyChannel", encode_pg_channel_name(ch)))
  }
  fields.push(("pool", encode_pool_config(config.pool)))
  @wire.obj(fields)
}

///|
/// Decode a `PgStoreConfigDto` from camelCase JSON.
pub fn decode_pg_store_config_dto(
  value : Json,
) -> PgStoreConfigDto raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PgStoreConfigDto")
  let clock_mode = decode_clock_mode_dto(@wire.require_field(map, "clockMode"))
  let schema = match map.get("schema") {
    Some(v) => decode_pg_schema_name(v)
    None => @sql.PgSchemaName::default()
  }
  let table_prefix = match map.get("tablePrefix") {
    Some(v) => decode_table_prefix(v)
    None => @sql.TablePrefix::default()
  }
  let notify_channel : @sql.PgChannelName? = match map.get("notifyChannel") {
    Some(v) => Some(decode_pg_channel_name(v))
    None => None
  }
  let pool = match map.get("pool") {
    Some(v) => decode_pool_config(v)
    None => @sql.PoolConfig::default()
  }
  { clock_mode, schema, table_prefix, notify_channel, pool, }
}

///|
/// Encode a `@sql.EventNotification` as camelCase JSON.
pub fn encode_event_notification(notification : @sql.EventNotification) -> Json {
  let fields : Array[(String, Json)] = [
    ("streamId", Json::string(notification.stream_id().as_string())),
  ]
  if notification.stream_type() is Some(st) {
    fields.push(("streamType", Json::string(st.as_string())))
  }
  fields.push(
    (
      "lastGlobalPosition",
      @wire.encode_int64(notification.last_global_position().to_int64()),
    ),
  )
  fields.push(
    ("eventCount", @wire.encode_int32(notification.event_count().to_int())),
  )
  @wire.obj(fields)
}

///|
/// Decode a `@sql.EventNotification` from camelCase JSON.
pub fn decode_event_notification(
  value : Json,
) -> @sql.EventNotification raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="EventNotification")
  let stream_id = @wire.decode_stream_id(@wire.require_field(map, "streamId"))
  let stream_type : @eventing.StreamType? = match map.get("streamType") {
    Some(v) => Some(@wire.decode_stream_type(v))
    None => None
  }
  let last_global_position = @wire.decode_global_position(
    @wire.require_field(map, "lastGlobalPosition"),
  )
  let event_count = @wire.decode_batch_size(
    @wire.require_field(map, "eventCount"),
  )
  @sql.EventNotification(
    stream_id~,
    stream_type~,
    last_global_position~,
    event_count~,
  )
}

///|
/// Encode a `@sql.GapPolicy` as camelCase JSON.
pub fn encode_gap_policy(policy : @sql.GapPolicy) -> Json {
  @wire.obj([
    (
      "stallWarningThresholdMillis",
      encode_duration_millis(policy.stall_warning_threshold()),
    ),
    ("maxGapSpan", @wire.encode_int32(policy.max_gap_span().to_int())),
  ])
}

///|
/// Decode a `@sql.GapPolicy` from camelCase JSON.
pub fn decode_gap_policy(
  value : Json,
) -> @sql.GapPolicy raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="GapPolicy")
  let stall_warning_threshold : @sql.DurationMillis? = match
    map.get("stallWarningThresholdMillis") {
    Some(v) => Some(decode_duration_millis(v))
    None => None
  }
  let max_gap_span : @eventing.BatchSize? = match map.get("maxGapSpan") {
    Some(v) => Some(@wire.decode_batch_size(v))
    None => None
  }
  @sql.GapPolicy(stall_warning_threshold?, max_gap_span?)
}

///|
/// Encode a `@sql.PendingGap` as camelCase JSON.
pub fn encode_pending_gap(gap : @sql.PendingGap) -> Json {
  @wire.obj([
    ("missingFrom", @wire.encode_int64(gap.missing_from().to_int64())),
    ("observedAt", @wire.encode_int64(gap.observed_at().epoch_millis())),
    ("observedXmax", encode_pg_xid8(gap.observed_xmax())),
  ])
}

///|
/// Decode a `@sql.PendingGap` from camelCase JSON.
pub fn decode_pending_gap(
  value : Json,
) -> @sql.PendingGap raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PendingGap")
  let missing_from = @wire.decode_global_position(
    @wire.require_field(map, "missingFrom"),
  )
  let observed_at = @wire.decode_timestamp(
    @wire.require_field(map, "observedAt"),
  )
  let observed_xmax = decode_pg_xid8(@wire.require_field(map, "observedXmax"))
  @sql.PendingGap(missing_from~, observed_at~, observed_xmax~)
}

///|
/// Encode a `SkippedGapDto` as camelCase JSON.
pub fn encode_skipped_gap_dto(gap : SkippedGapDto) -> Json {
  @wire.obj([
    ("from", @wire.encode_int64(gap.from().to_int64())),
    ("through", @wire.encode_int64(gap.through().to_int64())),
  ])
}

///|
/// Encode a domain `@sql.SkippedGap` as camelCase JSON.
pub fn encode_skipped_gap(gap : @sql.SkippedGap) -> Json {
  encode_skipped_gap_dto(SkippedGapDto::from_domain(gap))
}

///|
/// Decode a `SkippedGapDto` from camelCase JSON.
pub fn decode_skipped_gap_dto(
  value : Json,
) -> SkippedGapDto raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="SkippedGap")
  let from = @wire.decode_global_position(@wire.require_field(map, "from"))
  let through = @wire.decode_global_position(
    @wire.require_field(map, "through"),
  )
  SkippedGapDto(from~, through~)
}

///|
/// Encode a `CatchUpStatusDto` as externally tagged camelCase JSON.
pub fn encode_catch_up_status_dto(status : CatchUpStatusDto) -> Json {
  match status {
    CaughtUp => @wire.tag_unit("caughtUp")
    Delivered => @wire.tag_unit("delivered")
    AdvancedPastPermanentGap(skipped~) =>
      @wire.tag_value(
        "advancedPastPermanentGap",
        @wire.obj([("skipped", encode_skipped_gap_dto(skipped))]),
      )
    HoldingGap(missing_from~, observed_xmax~) =>
      @wire.tag_value(
        "holdingGap",
        @wire.obj([
          ("missingFrom", @wire.encode_int64(missing_from.to_int64())),
          ("observedXmax", encode_pg_xid8(observed_xmax)),
        ]),
      )
    WaitingForActiveWriters(missing_from~, elapsed_ms~) =>
      @wire.tag_value(
        "waitingForActiveWriters",
        @wire.obj([
          ("missingFrom", @wire.encode_int64(missing_from.to_int64())),
          ("elapsedMs", encode_duration_millis(elapsed_ms)),
        ]),
      )
  }
}

///|
/// Encode a domain `@sql.CatchUpStatus` as externally tagged camelCase JSON.
pub fn encode_catch_up_status(status : @sql.CatchUpStatus) -> Json {
  encode_catch_up_status_dto(CatchUpStatusDto::from_domain(status))
}

///|
/// Decode a `CatchUpStatusDto` from externally tagged camelCase JSON.
pub fn decode_catch_up_status_dto(
  value : Json,
) -> CatchUpStatusDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="CatchUpStatus")
  match tag {
    "caughtUp" => {
      @wire.expect_unit_payload(payload, context="CatchUpStatus.caughtUp")
      CatchUpStatusDto::CaughtUp
    }
    "delivered" => {
      @wire.expect_unit_payload(payload, context="CatchUpStatus.delivered")
      CatchUpStatusDto::Delivered
    }
    "advancedPastPermanentGap" => {
      let map = @wire.expect_object(
        payload,
        context="CatchUpStatus.advancedPastPermanentGap",
      )
      let skipped = decode_skipped_gap_dto(@wire.require_field(map, "skipped"))
      CatchUpStatusDto::AdvancedPastPermanentGap(skipped~)
    }
    "holdingGap" => {
      let map = @wire.expect_object(payload, context="CatchUpStatus.holdingGap")
      let missing_from = @wire.decode_global_position(
        @wire.require_field(map, "missingFrom"),
      )
      let observed_xmax = decode_pg_xid8(
        @wire.require_field(map, "observedXmax"),
      )
      CatchUpStatusDto::HoldingGap(missing_from~, observed_xmax~)
    }
    "waitingForActiveWriters" => {
      let map = @wire.expect_object(
        payload,
        context="CatchUpStatus.waitingForActiveWriters",
      )
      let missing_from = @wire.decode_global_position(
        @wire.require_field(map, "missingFrom"),
      )
      let elapsed_ms = decode_duration_millis(
        @wire.require_field(map, "elapsedMs"),
      )
      CatchUpStatusDto::WaitingForActiveWriters(missing_from~, elapsed_ms~)
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="CatchUpStatus", tag~)
  }
}

///|
/// Encode a `@sql.PgIdentifierField` as externally tagged camelCase JSON.
pub fn encode_pg_identifier_field(field : @sql.PgIdentifierField) -> Json {
  match field {
    Schema => @wire.tag_unit("schema")
    Prefix => @wire.tag_unit("prefix")
    Channel => @wire.tag_unit("channel")
  }
}

///|
/// Decode a `@sql.PgIdentifierField` from externally tagged camelCase JSON.
pub fn decode_pg_identifier_field(
  value : Json,
) -> @sql.PgIdentifierField raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="PgIdentifierField")
  @wire.expect_unit_payload(payload, context="PgIdentifierField.\{tag}")
  match tag {
    "schema" => @sql.PgIdentifierField::Schema
    "prefix" => @sql.PgIdentifierField::Prefix
    "channel" => @sql.PgIdentifierField::Channel
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="PgIdentifierField",
        tag~,
      )
  }
}

///|
/// Encode a `@sql.PgConnectionField` as externally tagged camelCase JSON.
pub fn encode_pg_connection_field(field : @sql.PgConnectionField) -> Json {
  match field {
    Host => @wire.tag_unit("host")
    User => @wire.tag_unit("user")
    Database => @wire.tag_unit("database")
  }
}

///|
/// Decode a `@sql.PgConnectionField` from externally tagged camelCase JSON.
pub fn decode_pg_connection_field(
  value : Json,
) -> @sql.PgConnectionField raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="PgConnectionField")
  @wire.expect_unit_payload(payload, context="PgConnectionField.\{tag}")
  match tag {
    "host" => @sql.PgConnectionField::Host
    "user" => @sql.PgConnectionField::User
    "database" => @sql.PgConnectionField::Database
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="PgConnectionField",
        tag~,
      )
  }
}

///|
/// Encode a `@sql.PgConfigError` as externally tagged camelCase JSON.
pub fn encode_pg_config_error(err : @sql.PgConfigError) -> Json {
  match err {
    EmptyIdentifier(field~, input~) =>
      @wire.tag_value(
        "emptyIdentifier",
        @wire.obj([
          ("field", encode_pg_identifier_field(field)),
          ("input", Json::string(input)),
        ]),
      )
    IdentifierTooLong(field~, input~, max_bytes~, actual_bytes~) =>
      @wire.tag_value(
        "identifierTooLong",
        @wire.obj([
          ("field", encode_pg_identifier_field(field)),
          ("input", Json::string(input)),
          ("maxBytes", @wire.encode_int32(max_bytes)),
          ("actualBytes", @wire.encode_int32(actual_bytes)),
        ]),
      )
    InvalidIdentifierStart(field~, input~) =>
      @wire.tag_value(
        "invalidIdentifierStart",
        @wire.obj([
          ("field", encode_pg_identifier_field(field)),
          ("input", Json::string(input)),
        ]),
      )
    InvalidIdentifierCharacter(field~, input~, ch~) =>
      @wire.tag_value(
        "invalidIdentifierCharacter",
        @wire.obj([
          ("field", encode_pg_identifier_field(field)),
          ("input", Json::string(input)),
          ("ch", Json::string(ch.to_string())),
        ]),
      )
    NonPositiveDuration(millis~) =>
      @wire.tag_value(
        "nonPositiveDuration",
        @wire.obj([("millis", @wire.encode_int64(millis))]),
      )
    NegativeMinConnections(min_connections~) =>
      @wire.tag_value(
        "negativeMinConnections",
        @wire.obj([("minConnections", @wire.encode_int32(min_connections))]),
      )
    NonPositiveMaxConnections(max_connections~) =>
      @wire.tag_value(
        "nonPositiveMaxConnections",
        @wire.obj([("maxConnections", @wire.encode_int32(max_connections))]),
      )
    MinExceedsMaxConnections(min_connections~, max_connections~) =>
      @wire.tag_value(
        "minExceedsMaxConnections",
        @wire.obj([
          ("minConnections", @wire.encode_int32(min_connections)),
          ("maxConnections", @wire.encode_int32(max_connections)),
        ]),
      )
  }
}

///|
/// Encode a `@sql.PgConnectionConfigError` as externally tagged camelCase JSON.
pub fn encode_pg_connection_config_error(
  err : @sql.PgConnectionConfigError,
) -> Json {
  match err {
    EmptyField(field~, input~) =>
      @wire.tag_value(
        "emptyField",
        @wire.obj([
          ("field", encode_pg_connection_field(field)),
          ("input", Json::string(input)),
        ]),
      )
    SurroundingWhitespace(field~, input~) =>
      @wire.tag_value(
        "surroundingWhitespace",
        @wire.obj([
          ("field", encode_pg_connection_field(field)),
          ("input", Json::string(input)),
        ]),
      )
    ControlCharacter(field~, input~, ch~) =>
      @wire.tag_value(
        "controlCharacter",
        @wire.obj([
          ("field", encode_pg_connection_field(field)),
          ("input", Json::string(input)),
          ("ch", Json::string(ch.to_string())),
        ]),
      )
    InvalidPort(port~) =>
      @wire.tag_value(
        "invalidPort",
        @wire.obj([("port", @wire.encode_int32(port))]),
      )
  }
}

///|
/// Encode an `EventNotificationErrorDto` as externally tagged camelCase JSON.
pub fn encode_event_notification_error_dto(
  err : EventNotificationErrorDto,
) -> Json {
  match err {
    InvalidJson(input~, reason~) =>
      @wire.tag_value(
        "invalidJson",
        @wire.obj([
          ("input", Json::string(input)),
          ("reason", Json::string(reason)),
        ]),
      )
    ExpectedJsonObject(input~) =>
      @wire.tag_value(
        "expectedJsonObject",
        @wire.obj([("input", Json::string(input))]),
      )
    MissingField(field~) =>
      @wire.tag_value(
        "missingField",
        @wire.obj([("field", Json::string(field))]),
      )
    InvalidFieldType(field~, expected~) =>
      @wire.tag_value(
        "invalidFieldType",
        @wire.obj([
          ("field", Json::string(field)),
          ("expected", Json::string(expected)),
        ]),
      )
    InvalidStreamId(input~, error~) =>
      @wire.tag_value(
        "invalidStreamId",
        @wire.obj([
          ("input", Json::string(input)),
          ("error", @wire.clone_json(error)),
        ]),
      )
    InvalidStreamType(input~, error~) =>
      @wire.tag_value(
        "invalidStreamType",
        @wire.obj([
          ("input", Json::string(input)),
          ("error", @wire.clone_json(error)),
        ]),
      )
    InvalidGlobalPosition(value~, error~) =>
      @wire.tag_value(
        "invalidGlobalPosition",
        @wire.obj([
          ("value", @wire.encode_int64(value)),
          ("error", @wire.clone_json(error)),
        ]),
      )
    InvalidEventCount(value~, error~) =>
      @wire.tag_value(
        "invalidEventCount",
        @wire.obj([
          ("value", @wire.encode_int32(value)),
          ("error", @wire.clone_json(error)),
        ]),
      )
  }
}

///|
/// Encode a domain `@sql.EventNotificationError` as externally tagged camelCase JSON.
pub fn encode_event_notification_error(
  err : @sql.EventNotificationError,
) -> Json {
  encode_event_notification_error_dto(
    EventNotificationErrorDto::from_domain(err),
  )
}

///|
/// Decode an `EventNotificationErrorDto` from externally tagged camelCase JSON.
pub fn decode_event_notification_error_dto(
  value : Json,
) -> EventNotificationErrorDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(
    value,
    context="EventNotificationError",
  )
  let map = @wire.expect_object(
    payload,
    context="EventNotificationError.\{tag}",
  )
  match tag {
    "invalidJson" =>
      EventNotificationErrorDto::InvalidJson(
        input=@wire.expect_string(
          @wire.require_field(map, "input"),
          field="input",
        ),
        reason=@wire.expect_string(
          @wire.require_field(map, "reason"),
          field="reason",
        ),
      )
    "expectedJsonObject" =>
      EventNotificationErrorDto::ExpectedJsonObject(
        input=@wire.expect_string(
          @wire.require_field(map, "input"),
          field="input",
        ),
      )
    "missingField" =>
      EventNotificationErrorDto::MissingField(
        field=@wire.expect_string(
          @wire.require_field(map, "field"),
          field="field",
        ),
      )
    "invalidFieldType" =>
      EventNotificationErrorDto::InvalidFieldType(
        field=@wire.expect_string(
          @wire.require_field(map, "field"),
          field="field",
        ),
        expected=@wire.expect_string(
          @wire.require_field(map, "expected"),
          field="expected",
        ),
      )
    "invalidStreamId" =>
      EventNotificationErrorDto::InvalidStreamId(
        input=@wire.expect_string(
          @wire.require_field(map, "input"),
          field="input",
        ),
        error=@wire.clone_json(@wire.require_field(map, "error")),
      )
    "invalidStreamType" =>
      EventNotificationErrorDto::InvalidStreamType(
        input=@wire.expect_string(
          @wire.require_field(map, "input"),
          field="input",
        ),
        error=@wire.clone_json(@wire.require_field(map, "error")),
      )
    "invalidGlobalPosition" =>
      EventNotificationErrorDto::InvalidGlobalPosition(
        value=@wire.expect_int64(
          @wire.require_field(map, "value"),
          field="value",
        ),
        error=@wire.clone_json(@wire.require_field(map, "error")),
      )
    "invalidEventCount" =>
      EventNotificationErrorDto::InvalidEventCount(
        value=@wire.expect_int32(
          @wire.require_field(map, "value"),
          field="value",
        ),
        error=@wire.clone_json(@wire.require_field(map, "error")),
      )
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="EventNotificationError",
        tag~,
      )
  }
}

///|
/// Encode a `@sql.PgSnapshotError` as externally tagged camelCase JSON.
pub fn encode_pg_snapshot_error(err : @sql.PgSnapshotError) -> Json {
  match err {
    EmptyXid(input~) =>
      @wire.tag_value("emptyXid", @wire.obj([("input", Json::string(input))]))
    InvalidXid(input~) =>
      @wire.tag_value("invalidXid", @wire.obj([("input", Json::string(input))]))
    ZeroXid => @wire.tag_unit("zeroXid")
    XminExceedsXmax(xmin~, xmax~) =>
      @wire.tag_value(
        "xminExceedsXmax",
        @wire.obj([
          ("xmin", encode_pg_xid8(xmin)),
          ("xmax", encode_pg_xid8(xmax)),
        ]),
      )
  }
}

///|
/// Encode a `@sql.SqlStateError` as externally tagged camelCase JSON.
pub fn encode_sql_state_error(err : @sql.SqlStateError) -> Json {
  match err {
    InvalidLength(input~, actual_length~) =>
      @wire.tag_value(
        "invalidLength",
        @wire.obj([
          ("input", Json::string(input)),
          ("actualLength", @wire.encode_int32(actual_length)),
        ]),
      )
    InvalidCharacter(input~, ch~) =>
      @wire.tag_value(
        "invalidCharacter",
        @wire.obj([
          ("input", Json::string(input)),
          ("ch", Json::string(ch.to_string())),
        ]),
      )
  }
}

///|
/// Encode all 12 `@moondb.Value` variants as externally tagged camelCase JSON + binary sidecar.
pub fn encode_db_value(value : @moondb.Value, blobs : @wire.BlobTable) -> Json {
  match value {
    Null => @wire.tag_unit("null")
    Bool(b) => @wire.tag_value("bool", Json::boolean(b))
    Int(i) => @wire.tag_value("int", @wire.encode_int32(i))
    Int64(n) => @wire.tag_value("int64", @wire.encode_int64(n))
    Double(d) => @wire.tag_value("double", @wire.encode_double(d))
    Text(s) => @wire.tag_value("text", Json::string(s))
    Blob(bytes) => {
      let idx = blobs.push(bytes)
      @wire.tag_value(
        "blob",
        @wire.obj([("blobIndex", @wire.encode_int32(idx))]),
      )
    }
    Time(t) => @wire.tag_value("time", Json::string(t))
    Numeric(n) => @wire.tag_value("numeric", Json::string(n))
    Uuid(bytes) => {
      let idx = blobs.push(bytes)
      @wire.tag_value(
        "uuid",
        @wire.obj([("blobIndex", @wire.encode_int32(idx))]),
      )
    }
    Json(j) => @wire.tag_value("json", Json::string(j))
    Array(items) => {
      let encoded : Array[Json] = []
      for item in items {
        encoded.push(encode_db_value(item, blobs))
      }
      @wire.tag_value("array", Json::array(encoded))
    }
  }
}

///|
/// Decode all 12 `@moondb.Value` variants from externally tagged camelCase JSON + binary sidecar.
pub fn decode_db_value(
  value : Json,
  blobs : @wire.BlobTable,
) -> @moondb.Value raise @wire.WireDecodeError {
  let (tag, inner) = @wire.expect_tagged(value, context="DbValue")
  match tag {
    "null" => {
      @wire.expect_unit_payload(inner, context="DbValue.null")
      @moondb.Value::Null
    }
    "bool" => @moondb.Value::Bool(@wire.expect_bool(inner, field="bool"))
    "int" => @moondb.Value::Int(@wire.expect_int32(inner, field="int"))
    "int64" => @moondb.Value::Int64(@wire.expect_int64(inner, field="int64"))
    "double" =>
      @moondb.Value::Double(@wire.expect_double(inner, field="double"))
    "text" => @moondb.Value::Text(@wire.expect_string(inner, field="text"))
    "blob" => {
      let map = @wire.expect_object(inner, context="DbValue.blob")
      let idx = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @moondb.Value::Blob(blobs.get(idx))
    }
    "time" => @moondb.Value::Time(@wire.expect_string(inner, field="time"))
    "numeric" =>
      @moondb.Value::Numeric(@wire.expect_string(inner, field="numeric"))
    "uuid" => {
      let map = @wire.expect_object(inner, context="DbValue.uuid")
      let idx = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @moondb.Value::Uuid(blobs.get(idx))
    }
    "json" => @moondb.Value::Json(@wire.expect_string(inner, field="json"))
    "array" => {
      let arr = @wire.expect_array(inner, field="array")
      let items : Array[@moondb.Value] = []
      for item in arr {
        items.push(decode_db_value(item, blobs))
      }
      @moondb.Value::Array(items)
    }
    _ => raise @wire.WireDecodeError::InvalidVariant(context="DbValue", tag~)
  }
}

///|
/// Encode a `@moondb.Row` as `{"columns": [...], "values": [...]}`.
pub fn encode_db_row(row : @moondb.Row, blobs : @wire.BlobTable) -> Json {
  let cols : Array[Json] = []
  for c in row.columns {
    cols.push(Json::string(c))
  }
  let vals : Array[Json] = []
  for v in row.values {
    vals.push(encode_db_value(v, blobs))
  }
  @wire.obj([("columns", Json::array(cols)), ("values", Json::array(vals))])
}

///|
/// Decode a `@moondb.Row` from `{"columns": [...], "values": [...]}`.
pub fn decode_db_row(
  value : Json,
  blobs : @wire.BlobTable,
) -> @moondb.Row raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="DbRow")
  let raw_cols = @wire.expect_array(
    @wire.require_field(map, "columns"),
    field="columns",
  )
  let raw_vals = @wire.expect_array(
    @wire.require_field(map, "values"),
    field="values",
  )
  if raw_cols.length() != raw_vals.length() {
    raise @wire.WireDecodeError::InvalidDomainValue(
      field="row",
      reason="column count (\{raw_cols.length()}) does not match value count (\{raw_vals.length()})",
    )
  }
  let columns : Array[String] = []
  for c in raw_cols {
    columns.push(@wire.expect_string(c, field="columns[]"))
  }
  let values : Array[@moondb.Value] = []
  for v in raw_vals {
    values.push(decode_db_value(v, blobs))
  }
  @moondb.Row::{ columns, values, }
}

///|
/// Encode a `@moondb.ExecResult` as `{"rowsAffected": "<int64>", "lastInsertId": "<int64>"}`.
pub fn encode_exec_result(result : @moondb.ExecResult) -> Json {
  @wire.obj([
    ("rowsAffected", @wire.encode_int64(result.rows_affected)),
    ("lastInsertId", @wire.encode_int64(result.last_insert_id)),
  ])
}

///|
/// Decode a `@moondb.ExecResult` from `{"rowsAffected": "<int64>", "lastInsertId": "<int64>"}`.
pub fn decode_exec_result(
  value : Json,
) -> @moondb.ExecResult raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="ExecResult")
  let rows_affected = @wire.expect_int64(
    @wire.require_field(map, "rowsAffected"),
    field="rowsAffected",
  )
  let last_insert_id = match map.get("lastInsertId") {
    Some(v) => @wire.expect_int64(v, field="lastInsertId")
    None => 0L
  }
  @moondb.ExecResult::{ rows_affected, last_insert_id, }
}

///|
/// Encode a `LeaseAcquisitionDto` as externally tagged camelCase JSON.
pub fn encode_lease_acquisition_dto(dto : LeaseAcquisitionDto) -> Json {
  match dto {
    Acquired(handle_id~, backend_pid~, lock_key~) =>
      @wire.tag_value(
        "acquired",
        @wire.obj([
          ("handleId", encode_uint64(handle_id)),
          ("backendPid", @wire.encode_int32(backend_pid)),
          ("lockKey", encode_advisory_lock_key(lock_key)),
        ]),
      )
    AlreadyHeld => @wire.tag_unit("alreadyHeld")
  }
}

///|
/// Decode a `LeaseAcquisitionDto` from externally tagged camelCase JSON.
pub fn decode_lease_acquisition_dto(
  value : Json,
) -> LeaseAcquisitionDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="LeaseAcquisitionDto")
  match tag {
    "acquired" => {
      let map = @wire.expect_object(
        payload,
        context="LeaseAcquisitionDto.acquired",
      )
      let handle_id = expect_uint64(
        @wire.require_field(map, "handleId"),
        field="handleId",
      )
      let backend_pid = @wire.expect_int32(
        @wire.require_field(map, "backendPid"),
        field="backendPid",
      )
      let lock_key = decode_advisory_lock_key(
        @wire.require_field(map, "lockKey"),
      )
      LeaseAcquisitionDto::Acquired(handle_id~, backend_pid~, lock_key~)
    }
    "alreadyHeld" => {
      @wire.expect_unit_payload(
        payload,
        context="LeaseAcquisitionDto.alreadyHeld",
      )
      LeaseAcquisitionDto::AlreadyHeld
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="LeaseAcquisitionDto",
        tag~,
      )
  }
}

///|
/// Encode a `NotificationPollResultDto` as externally tagged camelCase JSON.
pub fn encode_notification_poll_result_dto(
  dto : NotificationPollResultDto,
) -> Json {
  match dto {
    Received(notification) =>
      @wire.tag_value("received", encode_event_notification(notification))
    TimedOut => @wire.tag_unit("timedOut")
    Closed => @wire.tag_unit("closed")
  }
}

///|
/// Decode a `NotificationPollResultDto` from externally tagged camelCase JSON.
pub fn decode_notification_poll_result_dto(
  value : Json,
) -> NotificationPollResultDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(
    value,
    context="NotificationPollResultDto",
  )
  match tag {
    "received" =>
      NotificationPollResultDto::Received(decode_event_notification(payload))
    "timedOut" => {
      @wire.expect_unit_payload(
        payload,
        context="NotificationPollResultDto.timedOut",
      )
      NotificationPollResultDto::TimedOut
    }
    "closed" => {
      @wire.expect_unit_payload(
        payload,
        context="NotificationPollResultDto.closed",
      )
      NotificationPollResultDto::Closed
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="NotificationPollResultDto",
        tag~,
      )
  }
}

///|
/// Encode a `GapCatchUpSummaryDto` as camelCase JSON.
pub fn encode_gap_catch_up_summary_dto(dto : GapCatchUpSummaryDto) -> Json {
  let fields : Array[(String, Json)] = [
    ("eventsProcessed", @wire.encode_int32(dto.events_processed)),
  ]
  if dto.last_position is Some(pos) {
    fields.push(("lastPosition", @wire.encode_int64(pos.to_int64())))
  }
  fields.push(("status", encode_catch_up_status_dto(dto.status)))
  @wire.obj(fields)
}

///|
/// Decode a `GapCatchUpSummaryDto` from camelCase JSON.
pub fn decode_gap_catch_up_summary_dto(
  value : Json,
) -> GapCatchUpSummaryDto raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="GapCatchUpSummaryDto")
  let events_processed = @wire.expect_int32(
    @wire.require_field(map, "eventsProcessed"),
    field="eventsProcessed",
  )
  let last_position : @eventing.GlobalPosition? = match
    map.get("lastPosition") {
    Some(v) => Some(@wire.decode_global_position(v))
    None => None
  }
  let status = decode_catch_up_status_dto(@wire.require_field(map, "status"))
  { events_processed, last_position, status, }
}

///|
/// Encode a `PgCoordinatorErrorDto` as externally tagged camelCase JSON.
pub fn encode_pg_coordinator_error_dto(dto : PgCoordinatorErrorDto) -> Json {
  match dto {
    ConnectionError(reason~) =>
      @wire.tag_value(
        "connectionError",
        @wire.obj([("reason", Json::string(reason))]),
      )
    ServerError(sqlstate~, reason~) => {
      let fields : Array[(String, Json)] = []
      if sqlstate is Some(state) {
        fields.push(("sqlstate", encode_sql_state(state)))
      }
      fields.push(("reason", Json::string(reason)))
      @wire.tag_value("serverError", @wire.obj(fields))
    }
    ProtocolError(reason~) =>
      @wire.tag_value(
        "protocolError",
        @wire.obj([("reason", Json::string(reason))]),
      )
    LeaseAlreadyReleased(lock_key~) =>
      @wire.tag_value(
        "leaseAlreadyReleased",
        @wire.obj([("lockKey", encode_advisory_lock_key(lock_key))]),
      )
  }
}

///|
/// Decode a `PgCoordinatorErrorDto` from externally tagged camelCase JSON.
pub fn decode_pg_coordinator_error_dto(
  value : Json,
) -> PgCoordinatorErrorDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(
    value,
    context="PgCoordinatorErrorDto",
  )
  let map = @wire.expect_object(payload, context="PgCoordinatorErrorDto.\{tag}")
  match tag {
    "connectionError" =>
      PgCoordinatorErrorDto::ConnectionError(
        reason=@wire.expect_string(
          @wire.require_field(map, "reason"),
          field="reason",
        ),
      )
    "serverError" => {
      let sqlstate : @sql.SqlState? = match map.get("sqlstate") {
        Some(v) => Some(decode_sql_state(v))
        None => None
      }
      let reason = @wire.expect_string(
        @wire.require_field(map, "reason"),
        field="reason",
      )
      PgCoordinatorErrorDto::ServerError(sqlstate~, reason~)
    }
    "protocolError" =>
      PgCoordinatorErrorDto::ProtocolError(
        reason=@wire.expect_string(
          @wire.require_field(map, "reason"),
          field="reason",
        ),
      )
    "leaseAlreadyReleased" =>
      PgCoordinatorErrorDto::LeaseAlreadyReleased(
        lock_key=decode_advisory_lock_key(@wire.require_field(map, "lockKey")),
      )
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="PgCoordinatorErrorDto",
        tag~,
      )
  }
}

///|
/// Encode a `PgListenerErrorDto` as externally tagged camelCase JSON.
pub fn encode_pg_listener_error_dto(dto : PgListenerErrorDto) -> Json {
  match dto {
    ConnectionError(reason~) =>
      @wire.tag_value(
        "connectionError",
        @wire.obj([("reason", Json::string(reason))]),
      )
    ServerError(sqlstate~, reason~) => {
      let fields : Array[(String, Json)] = []
      if sqlstate is Some(state) {
        fields.push(("sqlstate", encode_sql_state(state)))
      }
      fields.push(("reason", Json::string(reason)))
      @wire.tag_value("serverError", @wire.obj(fields))
    }
    ProtocolError(reason~) =>
      @wire.tag_value(
        "protocolError",
        @wire.obj([("reason", Json::string(reason))]),
      )
    InvalidPayload(channel~, payload~, error~) =>
      @wire.tag_value(
        "invalidPayload",
        @wire.obj([
          ("channel", encode_pg_channel_name(channel)),
          ("payload", Json::string(payload)),
          ("error", encode_event_notification_error_dto(error)),
        ]),
      )
    ConcurrentWait => @wire.tag_unit("concurrentWait")
  }
}

///|
/// Decode a `PgListenerErrorDto` from externally tagged camelCase JSON.
pub fn decode_pg_listener_error_dto(
  value : Json,
) -> PgListenerErrorDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="PgListenerErrorDto")
  match tag {
    "connectionError" => {
      let map = @wire.expect_object(
        payload,
        context="PgListenerErrorDto.connectionError",
      )
      PgListenerErrorDto::ConnectionError(
        reason=@wire.expect_string(
          @wire.require_field(map, "reason"),
          field="reason",
        ),
      )
    }
    "serverError" => {
      let map = @wire.expect_object(
        payload,
        context="PgListenerErrorDto.serverError",
      )
      let sqlstate : @sql.SqlState? = match map.get("sqlstate") {
        Some(v) => Some(decode_sql_state(v))
        None => None
      }
      let reason = @wire.expect_string(
        @wire.require_field(map, "reason"),
        field="reason",
      )
      PgListenerErrorDto::ServerError(sqlstate~, reason~)
    }
    "protocolError" => {
      let map = @wire.expect_object(
        payload,
        context="PgListenerErrorDto.protocolError",
      )
      PgListenerErrorDto::ProtocolError(
        reason=@wire.expect_string(
          @wire.require_field(map, "reason"),
          field="reason",
        ),
      )
    }
    "invalidPayload" => {
      let map = @wire.expect_object(
        payload,
        context="PgListenerErrorDto.invalidPayload",
      )
      let channel = decode_pg_channel_name(@wire.require_field(map, "channel"))
      let raw_payload = @wire.expect_string(
        @wire.require_field(map, "payload"),
        field="payload",
      )
      let error = decode_event_notification_error_dto(
        @wire.require_field(map, "error"),
      )
      PgListenerErrorDto::InvalidPayload(channel~, payload=raw_payload, error~)
    }
    "concurrentWait" => {
      @wire.expect_unit_payload(
        payload,
        context="PgListenerErrorDto.concurrentWait",
      )
      PgListenerErrorDto::ConcurrentWait
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="PgListenerErrorDto",
        tag~,
      )
  }
}

///|
/// Encode a `BridgeErrorCode` as its camelCase string tag.
pub fn encode_bridge_error_code(code : BridgeErrorCode) -> String {
  match code {
    InvalidHandle => "invalidHandle"
    WrongHandleKind => "wrongHandleKind"
    HandleClosed => "handleClosed"
    WireMismatch => "wireMismatch"
    SessionClosed => "sessionClosed"
    InvalidUtf8 => "invalidUtf8"
    Internal => "internal"
  }
}

///|
/// Decode a `BridgeErrorCode` from its camelCase string tag.
pub fn decode_bridge_error_code(
  raw : String,
) -> BridgeErrorCode raise @wire.WireDecodeError {
  match raw {
    "invalidHandle" => BridgeErrorCode::InvalidHandle
    "wrongHandleKind" => BridgeErrorCode::WrongHandleKind
    "handleClosed" => BridgeErrorCode::HandleClosed
    "wireMismatch" => BridgeErrorCode::WireMismatch
    "sessionClosed" => BridgeErrorCode::SessionClosed
    "invalidUtf8" => BridgeErrorCode::InvalidUtf8
    "internal" => BridgeErrorCode::Internal
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="BridgeErrorCode",
        tag=raw,
      )
  }
}

///|
/// Encode a distinct bridge-level fault envelope `{"bridgeErr": {"code": "...", "reason": "..."}}`.
pub fn encode_bridge_error_envelope(err : BridgeErrorDto) -> Json {
  @wire.tag_value(
    "bridgeErr",
    @wire.obj([
      ("code", Json::string(encode_bridge_error_code(err.code))),
      ("reason", Json::string(err.reason)),
    ]),
  )
}

///|
/// Decode a distinct bridge-level fault envelope `{"bridgeErr": {"code": "...", "reason": "..."}}`.
pub fn decode_bridge_error_envelope(
  value : Json,
) -> BridgeErrorDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="BridgeErrorEnvelope")
  if tag != "bridgeErr" {
    raise @wire.WireDecodeError::InvalidVariant(
      context="BridgeErrorEnvelope",
      tag~,
    )
  }
  let map = @wire.expect_object(payload, context="BridgeErrorDto")
  let code = decode_bridge_error_code(
    @wire.expect_string(@wire.require_field(map, "code"), field="code"),
  )
  let reason = @wire.expect_string(
    @wire.require_field(map, "reason"),
    field="reason",
  )
  { code, reason, }
}
