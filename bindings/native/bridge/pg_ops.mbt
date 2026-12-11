///|
/// Native bridge operation handlers for `moonrockz/eventing-postgres` (ops 300..354),
/// including root-type DTO mappers, per-request `Clock::fixed(ts)` views, unified non-blocking
/// `@aqueue.Queue` inline projections / `withTransaction`, `OP_PG_READ_ALL_WITH_SNAPSHOT`,
/// `OP_PG_GAP_STEP`, `PgNotificationListener`, and `PgLeaderCoordinator` / `PgLeaderLease`.

///|
const OP_PG_POOL_OPEN : UInt32 = 300U

///|
const OP_PG_POOL_CLOSE : UInt32 = 301U

///|
const OP_PG_POOL_STATS : UInt32 = 302U

///|
const OP_PG_POOL_EXECUTE : UInt32 = 303U

///|
const OP_PG_POOL_QUERY : UInt32 = 304U

///|
const OP_PG_ENSURE_SCHEMA : UInt32 = 305U

///|
const OP_PG_ENSURE_LAYOUT : UInt32 = 306U

///|
const OP_PG_STORE_OPEN : UInt32 = 310U

///|
const OP_PG_APPEND : UInt32 = 311U

///|
const OP_PG_READ_STREAM : UInt32 = 312U

///|
const OP_PG_READ_ALL : UInt32 = 313U

///|
const OP_PG_STREAM_VERSION : UInt32 = 314U

///|
const OP_PG_ARCHIVE_STREAM : UInt32 = 315U

///|
const OP_PG_IS_STREAM_ARCHIVED : UInt32 = 316U

///|
const OP_PG_WITH_TRANSACTION : UInt32 = 317U

///|
const OP_PG_READ_ALL_WITH_SNAPSHOT : UInt32 = 318U

///|
const OP_PG_GAP_STEP : UInt32 = 319U

///|
const OP_PG_CHECKPOINT_LOAD : UInt32 = 320U

///|
const OP_PG_CHECKPOINT_SAVE : UInt32 = 321U

///|
const OP_PG_SNAPSHOT_LOAD : UInt32 = 322U

///|
const OP_PG_SNAPSHOT_SAVE : UInt32 = 323U

///|
const OP_PG_LISTENER_CONNECT : UInt32 = 340U

///|
const OP_PG_LISTENER_NEXT : UInt32 = 341U

///|
const OP_PG_LISTENER_IS_CLOSED : UInt32 = 342U

///|
const OP_PG_LISTENER_CLOSE : UInt32 = 343U

///|
const OP_PG_LEADER_TRY_ACQUIRE : UInt32 = 350U

///|
const OP_PG_LEASE_VERIFY_HELD : UInt32 = 351U

///|
const OP_PG_LEASE_RELEASE : UInt32 = 352U

///|
const OP_PG_LEASE_IS_RELEASED : UInt32 = 353U

///|
const OP_PG_LEASE_CLOSE : UInt32 = 354U

///|
/// Map a root `@eventing_postgres.PgCoordinatorError` to its four-target wire DTO.
fn map_pg_coordinator_error(
  err : @eventing_postgres.PgCoordinatorError,
) -> @pg_wire.PgCoordinatorErrorDto {
  match err {
    ConnectionError(reason~) => ConnectionError(reason~)
    ServerError(sqlstate~, reason~) => ServerError(sqlstate~, reason~)
    ProtocolError(reason~) => ProtocolError(reason~)
    LeaseAlreadyReleased(lock_key~) => LeaseAlreadyReleased(lock_key~)
  }
}

///|
/// Map a root `@eventing_postgres.PgListenerError` to its four-target wire DTO.
fn map_pg_listener_error(
  err : @eventing_postgres.PgListenerError,
) -> @pg_wire.PgListenerErrorDto {
  match err {
    ConnectionError(reason~) => ConnectionError(reason~)
    ServerError(sqlstate~, reason~) => ServerError(sqlstate~, reason~)
    ProtocolError(reason~) => ProtocolError(reason~)
    InvalidPayload(channel~, payload~, error~) =>
      InvalidPayload(
        channel~,
        payload~,
        error=@pg_wire.EventNotificationErrorDto::from_domain(error),
      )
    ConcurrentWait => ConcurrentWait
  }
}

///|
/// Map a root `@eventing_postgres.NotificationPollResult` to its four-target wire DTO.
fn map_notification_poll_result(
  res : @eventing_postgres.NotificationPollResult,
) -> @pg_wire.NotificationPollResultDto {
  match res {
    Received(notification) => Received(notification)
    TimedOut => TimedOut
    Closed => Closed
  }
}

///|
/// Construct a per-request `@sql.PgStoreConfig` plus a per-transaction clock slot.
///
/// When `timestamp_opt` is `Some(ts)`, stamps an isolated per-request `Clock::fixed(ts)` (or
/// slot-backed clock for `withTransaction`) without locking or mutating shared store state.
fn effective_pg_store_config(
  dto : @pg_wire.PgStoreConfigDto,
  timestamp_opt : @eventing.Timestamp?,
) -> (@sql.PgStoreConfig, Ref[@eventing.Timestamp], Bool) {
  match timestamp_opt {
    Some(ts) => {
      let slot = Ref(ts)
      let clock = @eventing.Clock(fn() { slot.val })
      (dto.to_config(clock), slot, true)
    }
    None =>
      match dto.clock_mode {
        System => {
          let slot = Ref(@eventing.Timestamp::zero())
          let clock = @eventing.Clock(fn() { system_now_timestamp() })
          (dto.to_config(clock), slot, false)
        }
        Fixed(ts) => {
          let slot = Ref(ts)
          (dto.to_config(@eventing.Clock::fixed(ts)), slot, false)
        }
        Custom(ts) => {
          let slot = Ref(ts)
          let clock = @eventing.Clock(fn() { slot.val })
          (dto.to_config(clock), slot, true)
        }
      }
  }
}

///|
fn parse_optional_timestamp(
  map : Map[String, Json],
) -> @eventing.Timestamp? raise @wire.WireDecodeError {
  match map.get("timestamp") {
    Some(v) => Some(@wire.decode_timestamp(v))
    None => None
  }
}

///|
fn parse_optional_callback_timeout(
  map : Map[String, Json],
  fallback : Int32,
) -> Int32 raise @wire.WireDecodeError {
  match map.get("callbackTimeoutMs") {
    Some(v) => {
      let n = @wire.expect_int32(v, field="callbackTimeoutMs")
      if n <= 0 {
        raise @wire.WireDecodeError::InvalidDomainValue(
          field="callbackTimeoutMs",
          reason="must be positive",
        )
      }
      n
    }
    None => fallback
  }
}

///|
/// Execute one PostgreSQL transaction loop (`PgInlineProjection::apply` or `PgEventStore::with_transaction`)
/// via non-blocking `@aqueue.Queue` coroutine suspension bounded by `timeout_ms`.
///
/// Guarantees strict FIFO command serialization on `tx` without stalling the MoonBit event loop.
async fn run_pg_tx_loop(
  tx_registry : TxRegistry,
  session_id : UInt64,
  tx : @eventing_postgres.PgTx,
  tx_clock_slot : Ref[@eventing.Timestamp],
  is_custom_clock : Bool,
  invoke_json : String,
  invoke_blobs : ReadOnlyArray[Bytes],
  timeout_ms : Int32,
) -> Json raise @eventing.EventStoreError {
  let (tx_id, invoke_id, tx_queue) = tx_registry.begin(session_id, TxKind::PgTx)
  defer tx_registry.finish(tx_id, session_id)
  emit_event(
    session_id,
    invoke_id,
    tx_id,
    EVENT_KIND_PG_PROJ_INVOKE,
    invoke_json,
    invoke_blobs,
  )
  let outcome : Result[Json, @eventing.EventStoreError] = @async.with_timeout(
    timeout_ms,
    async fn() {
      for ;; {
        let cmd = tx_queue.get()
        tx_registry.mark_in_flight(tx_id, cmd.session_id, cmd.req_id)
        match cmd.op {
          OP_PG_TX_EXECUTE => {
            let blob_table = @wire.BlobTable::from_blobs(cmd.blobs)
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              Ok(@pg_wire.decode_pg_statement_dto(root, blob_table))
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok(stmt) => {
                let exec_res = try {
                  let r = match stmt {
                    Query(q) => tx.execute(q)
                    RawSql(sql~, params~) => tx.execute_sql(sql, params)
                    Prepared(sql~, params~) => tx.execute_prepared(sql, params)
                  }
                  Ok(r)
                } catch {
                  err => Err(err)
                }
                match exec_res {
                  Ok(r) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok(@pg_wire.encode_exec_result(r)),
                    )
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_TX_QUERY => {
            let blob_table = @wire.BlobTable::from_blobs(cmd.blobs)
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              Ok(@pg_wire.decode_pg_statement_dto(root, blob_table))
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok(stmt) => {
                let query_res = try {
                  let rows = match stmt {
                    Query(q) => tx.query(q)
                    RawSql(sql~, params~) => tx.query_sql(sql, params)
                    Prepared(sql~, params~) => tx.query_prepared(sql, params)
                  }
                  Ok(rows)
                } catch {
                  err => Err(err)
                }
                match query_res {
                  Ok(rows) => {
                    let row_blobs = @wire.BlobTable::new()
                    let encoded : Array[Json] = []
                    for row in rows {
                      encoded.push(@pg_wire.encode_db_row(row, row_blobs))
                    }
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok(
                        Json::array(encoded),
                        blobs=row_blobs.to_readonly_array(),
                      ),
                    )
                  }
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_TX_QUERY_ONE => {
            let blob_table = @wire.BlobTable::from_blobs(cmd.blobs)
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              Ok(@pg_wire.decode_pg_statement_dto(root, blob_table))
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok(stmt) => {
                let query_res = try {
                  let row_opt = match stmt {
                    Query(q) => tx.query_one(q)
                    RawSql(sql~, params~) => tx.query_one_sql(sql, params)
                    Prepared(sql~, params~) =>
                      tx.query_one_prepared(sql, params)
                  }
                  Ok(row_opt)
                } catch {
                  err => Err(err)
                }
                match query_res {
                  Ok(Some(row)) => {
                    let row_blobs = @wire.BlobTable::new()
                    let encoded = @pg_wire.encode_db_row(row, row_blobs)
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok(
                        encoded,
                        blobs=row_blobs.to_readonly_array(),
                      ),
                    )
                  }
                  Ok(None) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok_unit(),
                    )
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_TX_APPEND => {
            let blob_table = @wire.BlobTable::from_blobs(cmd.blobs)
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              let map = @wire.expect_object(root, context="PgTxAppendRequest")
              maybe_stamp_clock(map, tx_clock_slot, is_custom_clock)
              let stream_id = @wire.decode_stream_id(
                @wire.require_field(map, "streamId"),
              )
              let expected = @wire.decode_expected_version(
                @wire.require_field(map, "expectedVersion"),
              )
              let stream_type : @eventing.StreamType? = match
                map.get("streamType") {
                Some(v) => Some(@wire.decode_stream_type(v))
                None => None
              }
              let raw_events = @wire.expect_array(
                @wire.require_field(map, "events"),
                field="events",
              )
              let proposed : Array[@eventing.ProposedEvent] = []
              for item in raw_events {
                proposed.push(@wire.decode_proposed_event(item, blob_table))
              }
              Ok(
                (
                  stream_id,
                  expected,
                  ReadOnlyArray::from_array(proposed),
                  stream_type,
                ),
              )
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok((stream_id, expected, proposed, stream_type)) => {
                let res = Ok(
                  tx.append_in_tx(stream_id, expected, proposed, stream_type~),
                ) catch {
                  err => Err(err)
                }
                match res {
                  Ok(ar) => {
                    let out_blobs = @wire.BlobTable::new()
                    let encoded = @wire.encode_append_result(ar, out_blobs)
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok(
                        encoded,
                        blobs=out_blobs.to_readonly_array(),
                      ),
                    )
                  }
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_TX_LOAD_CHECKPOINT => {
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              let map = @wire.expect_object(
                root,
                context="PgTxLoadCheckpointRequest",
              )
              Ok(
                @wire.decode_projection_name(
                  @wire.require_field(map, "projectionName"),
                ),
              )
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok(name) => {
                let res = Ok(tx.load_checkpoint(name)) catch { err => Err(err) }
                match res {
                  Ok(Some(pos)) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok(@wire.encode_int64(pos.to_int64())),
                    )
                  Ok(None) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok_unit(),
                    )
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_TX_SAVE_CHECKPOINT => {
            let parsed = try {
              let root = @wire.parse_json(cmd.json_text)
              let map = @wire.expect_object(
                root,
                context="PgTxSaveCheckpointRequest",
              )
              maybe_stamp_clock(map, tx_clock_slot, is_custom_clock)
              let name = @wire.decode_projection_name(
                @wire.require_field(map, "projectionName"),
              )
              let pos = @wire.decode_global_position(
                @wire.require_field(map, "globalPosition"),
              )
              Ok((name, pos))
            } catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => send_wire_decode_err(cmd.session_id, cmd.req_id, err)
              Ok((name, pos)) => {
                let res = Ok(tx.save_checkpoint(name, pos)) catch {
                  err => Err(err)
                }
                match res {
                  Ok(_) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::ok_unit(),
                    )
                  Err(err) =>
                    send_wire_reply(
                      cmd.session_id,
                      cmd.req_id,
                      @wire.WireReply::err(@wire.encode_event_store_error(err)),
                    )
                }
              }
            }
          }
          OP_PG_PROJ_COMPLETE => {
            let parsed = Ok(parse_tx_completion(cmd.json_text)) catch {
              err => Err(err)
            }
            match parsed {
              Err(err) => {
                send_wire_decode_err(cmd.session_id, cmd.req_id, err)
                tx_registry.clear_in_flight(tx_id)
                return Err(
                  @eventing.EventStoreError::StorageError(
                    reason="invalid PostgreSQL transaction completion payload: \{err.message()}",
                  ),
                )
              }
              Ok(CompleteOk(val)) => {
                send_wire_reply(
                  cmd.session_id,
                  cmd.req_id,
                  @wire.WireReply::ok_unit(),
                )
                tx_registry.clear_in_flight(tx_id)
                return Ok(val)
              }
              Ok(CompleteErr(store_err)) => {
                send_wire_reply(
                  cmd.session_id,
                  cmd.req_id,
                  @wire.WireReply::ok_unit(),
                )
                tx_registry.clear_in_flight(tx_id)
                return Err(store_err)
              }
            }
          }
          _ =>
            send_bridge_error(
              cmd.session_id,
              cmd.req_id,
              @pg_wire.BridgeErrorCode::Internal,
              "unexpected PostgreSQL tx op \{cmd.op}",
            )
        }
        tx_registry.clear_in_flight(tx_id)
      }
    },
  ) catch {
    @async.TimeoutError =>
      Err(
        @eventing.EventStoreError::StorageError(
          reason="PostgreSQL transaction callback timed out after \{timeout_ms}ms",
        ),
      )
    _ =>
      Err(
        @eventing.EventStoreError::StorageError(
          reason="PostgreSQL transaction callback aborted before completion",
        ),
      )
  }
  match outcome {
    Ok(v) => v
    Err(err) => raise err
  }
}

///|
fn row_opt_text(
  row : @moondb.Row,
  col : Int32,
) -> String? raise @moondb.DbError {
  if row.is_null(col) {
    None
  } else {
    Some(row.text(col))
  }
}

///|
fn row_opt_json(
  row : @moondb.Row,
  col : Int32,
) -> String? raise @moondb.DbError {
  if row.is_null(col) {
    None
  } else {
    Some(row.json(col))
  }
}

///|
fn row_opt_blob(row : @moondb.Row, col : Int32) -> Bytes? raise @moondb.DbError {
  if row.is_null(col) {
    None
  } else {
    Some(row.blob(col))
  }
}

///|
/// Decode the exact 16-column PostgreSQL event row starting at `col_offset` using public
/// `@sql.decode_pg_metadata`, `@sql.decode_pg_payload`, and `@eventing.*` constructors.
fn decode_pg_event_row_at(
  row : @moondb.Row,
  col_offset : Int32,
) -> @eventing.StoredEvent[@eventing.Payload] raise @eventing.EventStoreError {
  let (
    raw_seq_id,
    raw_event_id,
    raw_stream_id,
    raw_stream_type,
    raw_stream_version,
    raw_event_type,
    raw_schema_version,
    raw_payload_kind,
    raw_data_json,
    raw_data_binary,
    raw_content_type,
    raw_correlation_id,
    raw_causation_id,
    raw_metadata_json,
    raw_metadata_raw,
    raw_recorded_at_ms,
  ) = (
    row.int64(col_offset + 0),
    row.text(col_offset + 1),
    row.text(col_offset + 2),
    row_opt_text(row, col_offset + 3),
    row.int64(col_offset + 4),
    row.text(col_offset + 5),
    row.int(col_offset + 6),
    row.text(col_offset + 7),
    row_opt_json(row, col_offset + 8),
    row_opt_blob(row, col_offset + 9),
    row_opt_text(row, col_offset + 10),
    row_opt_text(row, col_offset + 11),
    row_opt_text(row, col_offset + 12),
    row.json(col_offset + 13),
    row_opt_blob(row, col_offset + 14),
    row.int64(col_offset + 15),
  ) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="PostgreSQL row decode error: \{err.to_string()}",
      )
  }
  let global_position = @eventing.GlobalPosition(raw_seq_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt seq_id in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let event_id = @eventing.EventId(raw_event_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt event_id in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let stream_id = @eventing.StreamId(raw_stream_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_id in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let stream_type : @eventing.StreamType? = match raw_stream_type {
    None => None
    Some(raw) =>
      Some(
        @eventing.StreamType(raw) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt stream_type in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
  }
  let stream_version = @eventing.StreamVersion(raw_stream_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_version in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let event_type = @eventing.EventType(raw_event_type) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt event_type in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let schema_version = @eventing.SchemaVersion(raw_schema_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt schema_version in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let recorded_at = @eventing.Timestamp(raw_recorded_at_ms) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt timestamp in PostgreSQL row: \{@debug.to_string(err)}",
      )
  }
  let metadata = @sql.decode_pg_metadata(
    correlation_id=raw_correlation_id,
    causation_id=raw_causation_id,
    metadata_json=raw_metadata_json,
    metadata_raw=raw_metadata_raw,
  )
  let data = @sql.decode_pg_payload(
    payload_kind=raw_payload_kind,
    data_json=raw_data_json,
    data_binary=raw_data_binary,
    content_type=raw_content_type,
  )
  @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_type?,
    stream_version~,
    global_position~,
    event_type~,
    schema_version~,
    recorded_at~,
    metadata~,
    data~,
  )
}

///|
/// Execute the exact 16-column MVCC `WITH snap` query over public `PgPool::query` + `@sql.PgSchemaLayout`.
async fn read_all_with_snapshot_via_pool(
  managed : ManagedPgStore,
  after_position : @eventing.GlobalPosition?,
  limit : Int32,
) -> (
  ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  @sql.PgTxSnapshot,
) raise @eventing.EventStoreError {
  let layout = @sql.PgSchemaLayout(
    schema=managed.config_dto.schema,
    table_prefix=managed.config_dto.table_prefix,
  )
  let select_prefix = "SELECT e.seq_id, e.event_id, e.stream_id, s.stream_type, e.stream_version, " +
    "e.event_type, e.schema_version, e.payload_kind, e.data, e.data_binary, " +
    "e.content_type, e.correlation_id, e.causation_id, e.metadata, e.metadata_raw, " +
    "CAST(ROUND(EXTRACT(EPOCH FROM e.timestamp) * 1000) AS BIGINT) AS recorded_at_ms " +
    "FROM " +
    layout.events_table() +
    " e JOIN " +
    layout.streams_table() +
    " s ON s.stream_id = e.stream_id"
  let head = "WITH snap AS (" +
    "SELECT pg_snapshot_xmin(pg_current_snapshot())::text AS snap_xmin, " +
    "pg_snapshot_xmax(pg_current_snapshot())::text AS snap_xmax" +
    "), batch AS (" +
    select_prefix
  let tail = ") SELECT snap.snap_xmin, snap.snap_xmax, " +
    "b.seq_id, b.event_id, b.stream_id, b.stream_type, b.stream_version, " +
    "b.event_type, b.schema_version, b.payload_kind, b.data, b.data_binary, " +
    "b.content_type, b.correlation_id, b.causation_id, b.metadata, b.metadata_raw, " +
    "b.recorded_at_ms " +
    "FROM snap LEFT JOIN batch b ON TRUE ORDER BY b.seq_id ASC"
  let pg_query = match after_position {
    Some(pos) =>
      @sql.PgQuery::from_sql(head + " WHERE e.seq_id > ")
      .param(@sql.PgParam::Int64(pos.to_int64()))
      .sql(" ORDER BY e.seq_id ASC LIMIT ")
      .param(@sql.PgParam::Int(limit))
      .sql(tail)
    None =>
      @sql.PgQuery::from_sql(head + " ORDER BY e.seq_id ASC LIMIT ")
      .param(@sql.PgParam::Int(limit))
      .sql(tail)
  }
  let rows = managed.pool.query(pg_query)
  if rows.is_empty() {
    raise @eventing.EventStoreError::StorageError(
      reason="pg_current_snapshot() query returned zero rows",
    )
  }
  let (xmin_text, xmax_text) = (rows[0].text(0), rows[0].text(1)) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="PostgreSQL snapshot row decode error: \{err.to_string()}",
      )
  }
  let snapshot = @sql.PgTxSnapshot::parse(xmin_text~, xmax_text~) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt PostgreSQL transaction snapshot bounds: \{@debug.to_string(err)}",
      )
  }
  let events : Array[@eventing.StoredEvent[@eventing.Payload]] = Array(
    capacity=rows.length(),
  )
  for row in rows {
    let is_empty = row.is_null(2) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="PostgreSQL row null-check error: \{err.to_string()}",
        )
    }
    if !is_empty {
      events.push(decode_pg_event_row_at(row, 2))
    }
  }
  (ReadOnlyArray::from_array(events), snapshot)
}

///|
/// Execute pure `@sql.SequenceGapTracker::advance` across one or more poll steps for Scala parity.
fn handle_pg_gap_step(
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> @wire.WireReply {
  let blob_table = @wire.BlobTable::from_blobs(blobs)
  let root = @wire.parse_json(json_text) catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let map = @wire.expect_object(root, context="PgGapStepRequest") catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let initial_now = @wire.decode_timestamp(
    @wire.require_field(map, "nowMillis") catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    },
  ) catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let policy : @sql.GapPolicy? = match map.get("policy") {
    Some(v) =>
      Some(
        @pg_wire.decode_gap_policy(v) catch {
          err =>
            return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
        },
      )
    None => None
  }
  let last_checkpoint : @eventing.GlobalPosition? = match
    map.get("lastCheckpoint") {
    Some(v) =>
      Some(
        @wire.decode_global_position(v) catch {
          err =>
            return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
        },
      )
    None => None
  }
  let raw_steps = @wire.expect_array(
    @wire.require_field(map, "steps") catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    },
    field="steps",
  ) catch {
    err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
  }
  let clock_slot = Ref(initial_now)
  let clock = @eventing.Clock(fn() { clock_slot.val })
  let mut tracker = @sql.SequenceGapTracker(clock~, policy?, last_checkpoint~)
  let out_blobs = @wire.BlobTable::new()
  let step_results : Array[Json] = []
  for raw_step in raw_steps {
    let smap = @wire.expect_object(raw_step, context="PgGapStep") catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    }
    if smap.get("nowMillis") is Some(v) {
      clock_slot.val = @wire.decode_timestamp(v) catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      }
    }
    let raw_events = @wire.expect_array(
      @wire.require_field(smap, "events") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      },
      field="events",
    ) catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    }
    let events : Array[@eventing.StoredEvent[@eventing.Payload]] = []
    for item in raw_events {
      events.push(
        @wire.decode_stored_event(item, blob_table) catch {
          err =>
            return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
        },
      )
    }
    let snapshot = @pg_wire.decode_pg_tx_snapshot(
      @wire.require_field(smap, "snapshot") catch {
        err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
      },
    ) catch {
      err => return @wire.WireReply::err(@wire.encode_wire_decode_error(err))
    }
    let (next_tracker, res) = tracker.advance(
      ReadOnlyArray::from_array(events),
      snapshot,
    )
    tracker = next_tracker
    let deliv_json : Array[Json] = []
    for ev in res.deliverable() {
      deliv_json.push(@wire.encode_stored_event(ev, out_blobs))
    }
    let fields : Array[(String, Json)] = [
      ("deliverable", Json::array(deliv_json)),
      ("status", @pg_wire.encode_catch_up_status(res.status())),
    ]
    if res.next_checkpoint() is Some(cp) {
      fields.push(("nextCheckpoint", @wire.encode_int64(cp.to_int64())))
    }
    if res.pending_gap() is Some(pg) {
      fields.push(("pendingGap", @pg_wire.encode_pending_gap(pg)))
    }
    step_results.push(@wire.obj(fields))
  }
  @wire.WireReply::ok(
    Json::array(step_results),
    blobs=out_blobs.to_readonly_array(),
  )
}

///|
async fn handle_pg_op(
  registry : HandleRegistry,
  tx_registry : TxRegistry,
  session_id : UInt64,
  req_id : UInt64,
  op : UInt32,
  handle_id : UInt64,
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> Unit {
  match op {
    OP_PG_POOL_OPEN => {
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgPoolOpenRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let connection = @pg_wire.decode_pg_connection_config(
        @wire.require_field(map, "connection") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let pool_cfg : @sql.PoolConfig? = match map.get("pool") {
        Some(v) =>
          Some(
            @pg_wire.decode_pool_config(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let pool = @eventing_postgres.PgPool(connection~, pool?=pool_cfg) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let hid = registry.insert(session_id, HandleValue::PgPool(pool))
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([("handleId", @pg_wire.encode_uint64(hid))]),
        ),
      )
    }
    OP_PG_POOL_CLOSE => {
      let _ = registry.get_pg_pool(session_id, handle_id) catch {
        err =>
          match err {
            AlreadyClosed(_) =>
              return send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok_unit(),
              )
            _ => {
              let (code, reason) = handle_lookup_error_to_bridge(err)
              return send_bridge_error(session_id, req_id, code, reason)
            }
          }
      }
      registry.close_handle(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_POOL_STATS =>
      match registry.entries.get(handle_id) {
        None =>
          send_bridge_error(
            session_id,
            req_id,
            @pg_wire.BridgeErrorCode::InvalidHandle,
            "handle \{handle_id} does not exist",
          )
        Some(rec) => {
          if rec.session_id != session_id {
            return send_bridge_error(
              session_id,
              req_id,
              @pg_wire.BridgeErrorCode::InvalidHandle,
              "handle \{handle_id} is not owned by session \{session_id}",
            )
          }
          match rec.value {
            PgPool(pool) =>
              send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok(
                  @wire.obj([
                    ("maxSize", @wire.encode_int32(pool.max_size())),
                    ("openCount", @wire.encode_int32(pool.open_count())),
                    ("idleCount", @wire.encode_int32(pool.idle_count())),
                    ("inUseCount", @wire.encode_int32(pool.in_use_count())),
                    ("isClosed", Json::boolean(rec.closed || pool.is_closed())),
                  ]),
                ),
              )
            other =>
              send_bridge_error(
                session_id,
                req_id,
                @pg_wire.BridgeErrorCode::WrongHandleKind,
                "expected PgPool for handle \{handle_id}, found \{other.kind_name()}",
              )
          }
        }
      }
    OP_PG_POOL_EXECUTE => {
      let pool = registry.get_pg_pool(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let query = @pg_wire.decode_pg_query(root, blob_table) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let res = pool.execute(query) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(@pg_wire.encode_exec_result(res)),
      )
    }
    OP_PG_POOL_QUERY => {
      let pool = registry.get_pg_pool(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let query = @pg_wire.decode_pg_query(root, blob_table) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let rows = pool.query(query) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for row in rows {
        encoded.push(@pg_wire.encode_db_row(row, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          Json::array(encoded),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_PG_ENSURE_SCHEMA => {
      let pool = registry.get_pg_pool(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let cfg_dto = @pg_wire.decode_pg_store_config_dto(root) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(cfg_dto, None)
      @eventing_postgres.PgSchemaBootstrap::ensure_schema(pool, cfg) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_ENSURE_LAYOUT => {
      let pool = registry.get_pg_pool(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgEnsureLayoutRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let schema = match map.get("schema") {
        Some(v) =>
          @pg_wire.decode_pg_schema_name(v) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
        None => @sql.PgSchemaName::default()
      }
      let table_prefix = match map.get("tablePrefix") {
        Some(v) =>
          @pg_wire.decode_table_prefix(v) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
        None => @sql.TablePrefix::default()
      }
      let layout = @sql.PgSchemaLayout(schema~, table_prefix~)
      @eventing_postgres.PgSchemaBootstrap::ensure_layout(pool, layout) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_STORE_OPEN => {
      let pool = registry.get_pg_pool(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgStoreOpenRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let config_dto = @pg_wire.decode_pg_store_config_dto(
        @wire.require_field(map, "config") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let callback_timeout_ms = parse_optional_callback_timeout(
        map,
        DEFAULT_CALLBACK_TIMEOUT_MS,
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(config_dto, None)
      let _ = @eventing_postgres.PgEventStore::open(pool~, config=cfg) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let hid = registry.insert(
        session_id,
        HandleValue::PgStore({ pool, config_dto, callback_timeout_ms, }),
      )
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([("handleId", @pg_wire.encode_uint64(hid))]),
        ),
      )
    }
    OP_PG_APPEND => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgAppendRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let ts_opt = parse_optional_timestamp(map) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let timeout_ms = parse_optional_callback_timeout(
        map,
        managed.callback_timeout_ms,
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let expected = @wire.decode_expected_version(
        @wire.require_field(map, "expectedVersion") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_type : @eventing.StreamType? = match map.get("streamType") {
        Some(v) =>
          Some(
            @wire.decode_stream_type(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let raw_events = @wire.expect_array(
        @wire.require_field(map, "events") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
        field="events",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let proposed : Array[@eventing.ProposedEvent] = []
      for item in raw_events {
        proposed.push(
          @wire.decode_proposed_event(item, blob_table) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          },
        )
      }
      let (cfg, tx_clock_slot, is_custom_clock) = effective_pg_store_config(
        managed.config_dto,
        ts_opt,
      )
      let proj_names : Array[@eventing.ProjectionName] = []
      if map.get("inlineProjectionNames") is Some(v) {
        let raw_names = @wire.expect_array(v, field="inlineProjectionNames") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        for raw_name in raw_names {
          proj_names.push(
            @wire.decode_projection_name(raw_name) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        }
      }
      let store = if proj_names.is_empty() {
        @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      } else {
        let projs : Array[&@eventing_postgres.PgInlineProjection] = []
        for idx in 0..<proj_names.length() {
          let proj_idx = idx
          let pname = proj_names[idx]
          projs.push(
            @eventing_postgres.inline_projection(name=pname, apply=(tx, events) => {
              let out_blobs = @wire.BlobTable::new()
              let encoded_events : Array[Json] = []
              for ev in events {
                encoded_events.push(@wire.encode_stored_event(ev, out_blobs))
              }
              let invoke_json = @wire.obj([
                ("parentReqId", @pg_wire.encode_uint64(req_id)),
                ("handleId", @pg_wire.encode_uint64(handle_id)),
                ("mode", Json::string("inlineProjection")),
                ("projectionIndex", @wire.encode_int32(proj_idx)),
                ("projectionName", Json::string(pname.as_string())),
                ("events", Json::array(encoded_events)),
              ]).stringify()
              ignore(
                run_pg_tx_loop(
                  tx_registry,
                  session_id,
                  tx,
                  tx_clock_slot,
                  is_custom_clock,
                  invoke_json,
                  out_blobs.to_readonly_array(),
                  timeout_ms,
                ),
              )
            }),
          )
        }
        @eventing_postgres.PgEventStore(
          pool=managed.pool,
          config=cfg,
          inline_projections=ReadOnlyArray::from_array(projs),
        )
      }
      let res = @eventing.EventStore::append(
        store,
        stream_id,
        expected,
        ReadOnlyArray::from_array(proposed),
        stream_type~,
      ) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded = @wire.encode_append_result(res, out_blobs)
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    }
    OP_PG_READ_STREAM => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="ReadStreamRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let options = match map.get("options") {
        Some(v) =>
          @wire.decode_read_stream_options(v) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
        None => @eventing.ReadStreamOptions::default()
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      let events = @eventing.EventStore::read_stream(store, stream_id, options~) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for ev in events {
        encoded.push(@wire.encode_stored_event(ev, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          Json::array(encoded),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_PG_READ_ALL => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let options = @wire.decode_read_all_options(root) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      let events = @eventing.EventStore::read_all(store, options~) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for ev in events {
        encoded.push(@wire.encode_stored_event(ev, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          Json::array(encoded),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_PG_STREAM_VERSION => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="StreamVersionRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      let version = @eventing.EventStore::stream_version(store, stream_id) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      match version {
        Some(v) =>
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(@wire.encode_int64(v.to_int64())),
          )
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_PG_ARCHIVE_STREAM => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="ArchiveStreamRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let ts_opt = parse_optional_timestamp(map) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, ts_opt)
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      store.archive_stream(stream_id) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_IS_STREAM_ARCHIVED => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="IsStreamArchivedRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      let archived = store.is_stream_archived(stream_id) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(Json::boolean(archived)),
      )
    }
    OP_PG_WITH_TRANSACTION => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="WithTransactionRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let ts_opt = parse_optional_timestamp(map) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let timeout_ms = parse_optional_callback_timeout(
        map,
        managed.callback_timeout_ms,
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, tx_clock_slot, is_custom_clock) = effective_pg_store_config(
        managed.config_dto,
        ts_opt,
      )
      let store = @eventing_postgres.PgEventStore(pool=managed.pool, config=cfg)
      let result_json = store.with_transaction(tx => {
        let invoke_json = @wire.obj([
          ("parentReqId", @pg_wire.encode_uint64(req_id)),
          ("handleId", @pg_wire.encode_uint64(handle_id)),
          ("mode", Json::string("transaction")),
          ("events", Json::array([])),
        ]).stringify()
        run_pg_tx_loop(
          tx_registry,
          session_id,
          tx,
          tx_clock_slot,
          is_custom_clock,
          invoke_json,
          [],
          timeout_ms,
        )
      }) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok(result_json))
    }
    OP_PG_READ_ALL_WITH_SNAPSHOT => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="ReadAllWithSnapshotRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let after_position : @eventing.GlobalPosition? = match
        map.get("afterPosition") {
        Some(v) =>
          Some(
            @wire.decode_global_position(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let limit = @wire.expect_int32(
        @wire.require_field(map, "limit") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
        field="limit",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      if limit <= 0 {
        return send_wire_decode_err(
          session_id,
          req_id,
          @wire.WireDecodeError::InvalidDomainValue(
            field="limit",
            reason="limit must be positive",
          ),
        )
      }
      let (events, snapshot) = read_all_with_snapshot_via_pool(
        managed, after_position, limit,
      ) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for ev in events {
        encoded.push(@wire.encode_stored_event(ev, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([
            ("events", Json::array(encoded)),
            ("snapshot", @pg_wire.encode_pg_tx_snapshot(snapshot)),
          ]),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_PG_GAP_STEP =>
      send_wire_reply(session_id, req_id, handle_pg_gap_step(json_text, blobs))
    OP_PG_CHECKPOINT_LOAD => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="CheckpointLoadRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let name = @wire.decode_projection_name(
        @wire.require_field(map, "projectionName") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let cp_store = @eventing_postgres.PgCheckpointStore(
        pool=managed.pool,
        config=cfg,
      )
      let pos = @eventing.CheckpointStore::load(cp_store, name) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      match pos {
        Some(p) =>
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(@wire.encode_int64(p.to_int64())),
          )
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_PG_CHECKPOINT_SAVE => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="CheckpointSaveRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let ts_opt = parse_optional_timestamp(map) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let name = @wire.decode_projection_name(
        @wire.require_field(map, "projectionName") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let pos = @wire.decode_global_position(
        @wire.require_field(map, "globalPosition") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, ts_opt)
      let cp_store = @eventing_postgres.PgCheckpointStore(
        pool=managed.pool,
        config=cfg,
      )
      @eventing.CheckpointStore::save(cp_store, name, pos) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_SNAPSHOT_LOAD => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="SnapshotLoadRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let snap_store = @eventing_postgres.PgSnapshotStore(
        pool=managed.pool,
        config=cfg,
      )
      let snap = @eventing.SnapshotStore::load(snap_store, stream_id) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      match snap {
        Some(s) => {
          let out_blobs = @wire.BlobTable::new()
          let encoded = @wire.encode_snapshot(s, out_blobs)
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
          )
        }
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_PG_SNAPSHOT_SAVE => {
      let managed = registry.get_pg_store(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let snap = @wire.decode_snapshot(root, blob_table) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (cfg, _, _) = effective_pg_store_config(managed.config_dto, None)
      let snap_store = @eventing_postgres.PgSnapshotStore(
        pool=managed.pool,
        config=cfg,
      )
      @eventing.SnapshotStore::save(snap_store, snap) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_LISTENER_CONNECT => {
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgListenerConnectRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let connection = @pg_wire.decode_pg_connection_config(
        @wire.require_field(map, "connection") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let channel = @pg_wire.decode_pg_channel_name(
        @wire.require_field(map, "channel") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let listener = @eventing_postgres.PgNotificationListener::connect(
        connection~,
        channel~,
      ) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(
              @pg_wire.encode_pg_listener_error_dto(map_pg_listener_error(err)),
            ),
          )
      }
      let backend_pid = listener.backend_pid()
      let chan_str = listener.channel().as_string()
      let hid = registry.insert(session_id, HandleValue::PgListener(listener))
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([
            ("handleId", @pg_wire.encode_uint64(hid)),
            ("backendPid", @wire.encode_int32(backend_pid)),
            ("channel", Json::string(chan_str)),
          ]),
        ),
      )
    }
    OP_PG_LISTENER_NEXT => {
      let listener = registry.get_pg_listener(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgListenerNextRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let timeout : @sql.DurationMillis? = match map.get("timeoutMillis") {
        Some(v) =>
          Some(
            @pg_wire.decode_duration_millis(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let poll_res = listener.next_notification(timeout~) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(
              @pg_wire.encode_pg_listener_error_dto(map_pg_listener_error(err)),
            ),
          )
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @pg_wire.encode_notification_poll_result_dto(
            map_notification_poll_result(poll_res),
          ),
        ),
      )
    }
    OP_PG_LISTENER_IS_CLOSED =>
      match registry.entries.get(handle_id) {
        None =>
          send_bridge_error(
            session_id,
            req_id,
            @pg_wire.BridgeErrorCode::InvalidHandle,
            "handle \{handle_id} does not exist",
          )
        Some(rec) => {
          if rec.session_id != session_id {
            return send_bridge_error(
              session_id,
              req_id,
              @pg_wire.BridgeErrorCode::InvalidHandle,
              "handle \{handle_id} is not owned by session \{session_id}",
            )
          }
          match rec.value {
            PgListener(l) =>
              send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok(Json::boolean(rec.closed || l.is_closed())),
              )
            other =>
              send_bridge_error(
                session_id,
                req_id,
                @pg_wire.BridgeErrorCode::WrongHandleKind,
                "expected PgNotificationListener for handle \{handle_id}, found \{other.kind_name()}",
              )
          }
        }
      }
    OP_PG_LISTENER_CLOSE => {
      let _ = registry.get_pg_listener(session_id, handle_id) catch {
        err =>
          match err {
            AlreadyClosed(_) =>
              return send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok_unit(),
              )
            _ => {
              let (code, reason) = handle_lookup_error_to_bridge(err)
              return send_bridge_error(session_id, req_id, code, reason)
            }
          }
      }
      registry.close_handle(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_LEADER_TRY_ACQUIRE => {
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="PgLeaderTryAcquireRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let connection = @pg_wire.decode_pg_connection_config(
        @wire.require_field(map, "connection") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let coord = @eventing_postgres.PgLeaderCoordinator(connection~)
      let acq = if map.get("lockKey") is Some(v) {
        let key = @pg_wire.decode_advisory_lock_key(v) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        coord.try_acquire(key) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(
                @pg_wire.encode_pg_coordinator_error_dto(
                  map_pg_coordinator_error(err),
                ),
              ),
            )
        }
      } else {
        let schema = @pg_wire.decode_pg_schema_name(
          @wire.require_field(map, "schema") catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          },
        ) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        let projection = @wire.decode_projection_name(
          @wire.require_field(map, "projectionName") catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          },
        ) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        coord.try_acquire_for_projection(schema~, projection~) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(
                @pg_wire.encode_pg_coordinator_error_dto(
                  map_pg_coordinator_error(err),
                ),
              ),
            )
        }
      }
      let dto : @pg_wire.LeaseAcquisitionDto = match acq {
        AlreadyHeld => AlreadyHeld
        Acquired(lease) => {
          let backend_pid = lease.backend_pid()
          let lock_key = lease.lock_key()
          let hid = registry.insert(session_id, HandleValue::PgLease(lease))
          Acquired(handle_id=hid, backend_pid~, lock_key~)
        }
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(@pg_wire.encode_lease_acquisition_dto(dto)),
      )
    }
    OP_PG_LEASE_VERIFY_HELD => {
      let lease = registry.get_pg_lease(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let held = lease.verify_held()
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(Json::boolean(held)),
      )
    }
    OP_PG_LEASE_RELEASE => {
      let lease = registry.get_pg_lease(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      lease.release() catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(
              @pg_wire.encode_pg_coordinator_error_dto(
                map_pg_coordinator_error(err),
              ),
            ),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_PG_LEASE_IS_RELEASED =>
      match registry.entries.get(handle_id) {
        None =>
          send_bridge_error(
            session_id,
            req_id,
            @pg_wire.BridgeErrorCode::InvalidHandle,
            "handle \{handle_id} does not exist",
          )
        Some(rec) => {
          if rec.session_id != session_id {
            return send_bridge_error(
              session_id,
              req_id,
              @pg_wire.BridgeErrorCode::InvalidHandle,
              "handle \{handle_id} is not owned by session \{session_id}",
            )
          }
          match rec.value {
            PgLease(l) =>
              send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok(
                  Json::boolean(rec.closed || l.is_released()),
                ),
              )
            other =>
              send_bridge_error(
                session_id,
                req_id,
                @pg_wire.BridgeErrorCode::WrongHandleKind,
                "expected PgLeaderLease for handle \{handle_id}, found \{other.kind_name()}",
              )
          }
        }
      }
    OP_PG_LEASE_CLOSE => {
      let _ = registry.get_pg_lease(session_id, handle_id) catch {
        err =>
          match err {
            AlreadyClosed(_) =>
              return send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok_unit(),
              )
            _ => {
              let (code, reason) = handle_lookup_error_to_bridge(err)
              return send_bridge_error(session_id, req_id, code, reason)
            }
          }
      }
      registry.close_handle(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    _ =>
      send_bridge_error(
        session_id,
        req_id,
        @pg_wire.BridgeErrorCode::Internal,
        "unknown PostgreSQL op code \{op}",
      )
  }
}
