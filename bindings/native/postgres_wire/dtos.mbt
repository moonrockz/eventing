///|
/// Pure four-target wire DTOs for PostgreSQL configuration, root `+native+wasm` types,
/// SQL statement variants, and bridge-level error envelopes.

///|
/// Serializable representation of `@eventing.Clock` mode across the wire boundary.
#derive(Eq, Debug)
pub(all) enum ClockModeDto {
  /// Use the host/runtime system clock.
  System
  /// Use a fixed immutable timestamp.
  Fixed(@eventing.Timestamp)
  /// Use a caller-driven clock initialized at `initial_millis` and stamped per write.
  Custom(@eventing.Timestamp)
}

///|
/// Serializable wire DTO for `@sql.PgStoreConfig` paired with an explicit `ClockModeDto`.
#derive(Eq, Debug)
pub(all) struct PgStoreConfigDto {
  clock_mode : ClockModeDto
  schema : @sql.PgSchemaName
  table_prefix : @sql.TablePrefix
  notify_channel : @sql.PgChannelName?
  pool : @sql.PoolConfig
}

///|
/// Construct a domain `@sql.PgStoreConfig` from this DTO and an explicit `@eventing.Clock`.
pub fn PgStoreConfigDto::to_config(
  self : PgStoreConfigDto,
  clock : @eventing.Clock,
) -> @sql.PgStoreConfig {
  @sql.PgStoreConfig(
    clock~,
    schema=self.schema,
    table_prefix=self.table_prefix,
    notify_channel=self.notify_channel,
    pool=self.pool,
  )
}

///|
/// Construct a `PgStoreConfigDto` from a domain `@sql.PgStoreConfig` and its `ClockModeDto`.
pub fn PgStoreConfigDto::from_config(
  config : @sql.PgStoreConfig,
  clock_mode : ClockModeDto,
) -> PgStoreConfigDto {
  {
    clock_mode,
    schema: config.schema(),
    table_prefix: config.table_prefix(),
    notify_channel: config.notify_channel(),
    pool: config.pool(),
  }
}

///|
/// Discriminated union of SQL statement forms accepted by `OP_PG_TX_EXECUTE`, `OP_PG_TX_QUERY`,
/// and `OP_PG_TX_QUERY_ONE`.
#derive(Eq, Debug)
pub(all) enum PgStatementDto {
  /// Typed `@sql.PgQuery` carrying escaped SQL and ordered bind parameters.
  Query(@sql.PgQuery)
  /// Caller-authored `@sql.RawSql` plus bind parameters (prepared via `RawSql::prepare`).
  RawSql(sql~ : @sql.RawSql, params~ : ReadOnlyArray[@sql.PgParam])
  /// Pre-escaped `@sql.PgSql` plus bind parameters.
  Prepared(sql~ : @sql.PgSql, params~ : ReadOnlyArray[@sql.PgParam])
}

///|
/// Validated four-target DTO mirroring `@sql.SkippedGap` (`from <= through`).
#derive(Eq, Debug)
pub struct SkippedGapDto {
  priv from_pos : @eventing.GlobalPosition
  priv through_pos : @eventing.GlobalPosition
}

///|
/// Construct a `SkippedGapDto`, rejecting `from > through`.
pub fn SkippedGapDto::SkippedGapDto(
  from~ : @eventing.GlobalPosition,
  through~ : @eventing.GlobalPosition,
) -> SkippedGapDto raise @wire.WireDecodeError {
  if from > through {
    raise @wire.WireDecodeError::InvalidDomainValue(
      field="skippedGap",
      reason="from (\{from.to_int64()}) exceeds through (\{through.to_int64()})",
    )
  }
  { from_pos: from, through_pos: through, }
}

///|
/// Convert a domain `@sql.SkippedGap` into a `SkippedGapDto`.
pub fn SkippedGapDto::from_domain(gap : @sql.SkippedGap) -> SkippedGapDto {
  { from_pos: gap.from(), through_pos: gap.through(), }
}

///|
/// Return the first skipped `@eventing.GlobalPosition` (inclusive).
pub fn SkippedGapDto::from(self : SkippedGapDto) -> @eventing.GlobalPosition {
  self.from_pos
}

///|
/// Return the last skipped `@eventing.GlobalPosition` (inclusive).
pub fn SkippedGapDto::through(self : SkippedGapDto) -> @eventing.GlobalPosition {
  self.through_pos
}

///|
/// Pure four-target DTO mirroring `@sql.CatchUpStatus` with lossless round-trip decoding.
#derive(Eq, Debug)
pub(all) enum CatchUpStatusDto {
  CaughtUp
  Delivered
  AdvancedPastPermanentGap(skipped~ : SkippedGapDto)
  HoldingGap(
    missing_from~ : @eventing.GlobalPosition,
    observed_xmax~ : @sql.PgXid8,
  )
  WaitingForActiveWriters(
    missing_from~ : @eventing.GlobalPosition,
    elapsed_ms~ : @sql.DurationMillis,
  )
}

///|
/// Convert a domain `@sql.CatchUpStatus` into a `CatchUpStatusDto`.
pub fn CatchUpStatusDto::from_domain(
  status : @sql.CatchUpStatus,
) -> CatchUpStatusDto {
  match status {
    CaughtUp => CaughtUp
    Delivered => Delivered
    AdvancedPastPermanentGap(skipped~) =>
      AdvancedPastPermanentGap(skipped=SkippedGapDto::from_domain(skipped))
    HoldingGap(missing_from~, observed_xmax~) =>
      HoldingGap(missing_from~, observed_xmax~)
    WaitingForActiveWriters(missing_from~, elapsed_ms~) =>
      WaitingForActiveWriters(missing_from~, elapsed_ms~)
  }
}

///|
/// Pure four-target DTO mirroring `@sql.EventNotificationError` with lossless round-trip decoding.
#derive(Eq, Debug)
pub(all) enum EventNotificationErrorDto {
  InvalidJson(input~ : String, reason~ : String)
  ExpectedJsonObject(input~ : String)
  MissingField(field~ : String)
  InvalidFieldType(field~ : String, expected~ : String)
  InvalidStreamId(input~ : String, error~ : Json)
  InvalidStreamType(input~ : String, error~ : Json)
  InvalidGlobalPosition(value~ : Int64, error~ : Json)
  InvalidEventCount(value~ : Int32, error~ : Json)
}

///|
/// Convert a domain `@sql.EventNotificationError` into an `EventNotificationErrorDto`.
pub fn EventNotificationErrorDto::from_domain(
  err : @sql.EventNotificationError,
) -> EventNotificationErrorDto {
  match err {
    InvalidJson(input~, reason~) => InvalidJson(input~, reason~)
    ExpectedJsonObject(input~) => ExpectedJsonObject(input~)
    MissingField(field~) => MissingField(field~)
    InvalidFieldType(field~, expected~) => InvalidFieldType(field~, expected~)
    InvalidStreamId(input~, error~) =>
      InvalidStreamId(input~, error=@wire.encode_stream_id_error(error))
    InvalidStreamType(input~, error~) =>
      InvalidStreamType(input~, error=@wire.encode_stream_type_error(error))
    InvalidGlobalPosition(value~, error~) =>
      InvalidGlobalPosition(
        value~,
        error=@wire.encode_global_position_error(error),
      )
    InvalidEventCount(value~, error~) =>
      InvalidEventCount(value~, error=@wire.encode_batch_size_error(error))
  }
}

///|
/// Pure four-target DTO mirroring root `moonrockz/eventing-postgres`'s `LeaseAcquisition`.
#derive(Eq, Debug)
pub(all) enum LeaseAcquisitionDto {
  Acquired(
    handle_id~ : UInt64,
    backend_pid~ : Int32,
    lock_key~ : @sql.AdvisoryLockKey,
  )
  AlreadyHeld
}

///|
/// Pure four-target DTO mirroring root `moonrockz/eventing-postgres`'s `NotificationPollResult`.
#derive(Eq, Debug)
pub(all) enum NotificationPollResultDto {
  Received(@sql.EventNotification)
  TimedOut
  Closed
}

///|
/// Pure four-target DTO mirroring root `moonrockz/eventing-postgres`'s `GapCatchUpSummary`.
#derive(Eq, Debug)
pub(all) struct GapCatchUpSummaryDto {
  events_processed : Int32
  last_position : @eventing.GlobalPosition?
  status : CatchUpStatusDto
}

///|
/// Pure four-target DTO mirroring root `moonrockz/eventing-postgres`'s `PgCoordinatorError`.
#derive(Eq, Debug)
pub(all) enum PgCoordinatorErrorDto {
  ConnectionError(reason~ : String)
  ServerError(sqlstate~ : @sql.SqlState?, reason~ : String)
  ProtocolError(reason~ : String)
  LeaseAlreadyReleased(lock_key~ : @sql.AdvisoryLockKey)
}

///|
/// Pure four-target DTO mirroring root `moonrockz/eventing-postgres`'s `PgListenerError`.
#derive(Eq, Debug)
pub(all) enum PgListenerErrorDto {
  ConnectionError(reason~ : String)
  ServerError(sqlstate~ : @sql.SqlState?, reason~ : String)
  ProtocolError(reason~ : String)
  InvalidPayload(
    channel~ : @sql.PgChannelName,
    payload~ : String,
    error~ : EventNotificationErrorDto,
  )
  ConcurrentWait
}

///|
/// Structured infrastructure error codes returned in the distinct `{"bridgeErr": ...}` envelope.
#derive(Eq, Debug)
pub(all) enum BridgeErrorCode {
  InvalidHandle
  WrongHandleKind
  HandleClosed
  WireMismatch
  SessionClosed
  InvalidUtf8
  Internal
}

///|
/// Structured bridge-level fault distinct from domain `{"err": ...}` replies.
#derive(Eq, Debug)
pub(all) struct BridgeErrorDto {
  code : BridgeErrorCode
  reason : String
}
