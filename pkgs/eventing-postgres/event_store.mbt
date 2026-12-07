///|
/// Maximum number of retries on concurrent stream-creation `SQLSTATE 23505` races.
let max_unique_violation_retries : Int32 = 8

///|
/// Durable PostgreSQL implementation of `@eventing.EventStore` backed by a `PgPool`.
///
/// Uses the idempotent single-roundtrip `append_events` PL/pgSQL routine with
/// `pg_current_xact_id()` before `BIGSERIAL` allocation, `ON CONFLICT DO NOTHING` + `FOR UPDATE`
/// stream locking, structured `SQLSTATE 23505` defense-in-depth normalization without message
/// parsing, lossless `'jsonb' | 'json_raw' | 'binary'` payloads, explicit `@eventing.Clock`
/// timestamps, optional transactional `PgInlineProjection` hooks, and `with_transaction` support.
pub struct PgEventStore {
  priv pool : PgPool
  priv config : @sql.PgStoreConfig
  priv layout : @sql.PgSchemaLayout
  priv inline_projections : ReadOnlyArray[&PgInlineProjection]
}

///|
/// Construct a `PgEventStore` over an already-initialized `PgPool`, `@sql.PgStoreConfig`, and
/// optional registered `PgInlineProjection` hooks.
pub fn PgEventStore::PgEventStore(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
  inline_projections~ : ReadOnlyArray[&PgInlineProjection] = [],
) -> PgEventStore {
  PgEventStore::{
    pool,
    config,
    layout: @sql.PgSchemaLayout::from_config(config),
    inline_projections,
  }
}

///|
/// Idempotently bootstrap the configured PostgreSQL schema via `PgSchemaBootstrap::ensure_schema`
/// and return a ready `PgEventStore`.
pub async fn PgEventStore::open(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
  inline_projections~ : ReadOnlyArray[&PgInlineProjection] = [],
) -> PgEventStore raise @eventing.EventStoreError {
  PgSchemaBootstrap::ensure_schema(pool, config)
  PgEventStore::PgEventStore(pool~, config~, inline_projections~)
}

///|
/// Return a new `PgEventStore` with `projection` appended to the end of its inline projection
/// hook list, leaving `self` unchanged.
///
/// Registered inline projections execute in registration order inside the exact same PostgreSQL
/// transaction as `append` for newly inserted non-empty event batches.
pub fn PgEventStore::with_inline_projection(
  self : PgEventStore,
  projection : &PgInlineProjection,
) -> PgEventStore {
  let next : Array[&PgInlineProjection] = Array(
    capacity=self.inline_projections.length() + 1,
  )
  for existing in self.inline_projections {
    next.push(existing)
  }
  next.push(projection)
  PgEventStore::{
    pool: self.pool,
    config: self.config,
    layout: self.layout,
    inline_projections: ReadOnlyArray::from_array(next),
  }
}

///|
/// Return the `@eventing.ProjectionName` list of all registered inline projections in execution
/// order.
pub fn PgEventStore::inline_projection_names(
  self : PgEventStore,
) -> ReadOnlyArray[@eventing.ProjectionName] {
  let names : Array[@eventing.ProjectionName] = Array(
    capacity=self.inline_projections.length(),
  )
  for proj in self.inline_projections {
    names.push(proj.name())
  }
  ReadOnlyArray::from_array(names)
}

///|
/// Execute `action` inside a single PostgreSQL transaction using a scoped `PgTx` handle.
///
/// Commits atomically when `action` returns, rolls back on any raised `EventStoreError`, and
/// invalidates the `PgTx` handle immediately when `action` completes so escaped handles cannot
/// execute queries outside the transaction. If the task is cancelled mid-query, `PgTx` is
/// invalidated immediately and `PgPool::with_conn` closes the interrupted connection without
/// sending `ROLLBACK` over half-read wire frames (PostgreSQL aborts the transaction on disconnect).
pub async fn[R] PgEventStore::with_transaction(
  self : PgEventStore,
  action : async (PgTx) -> R raise @eventing.EventStoreError,
) -> R raise @eventing.EventStoreError {
  self.pool.with_conn(conn => {
    conn.begin() catch {
      err => raise db_error_to_storage_error(err)
    }
    let tx = PgTx::create(conn, self, allow_append=true)
    defer tx.invalidate()
    let outcome : Result[R, @eventing.EventStoreError] = Ok(action(tx)) catch {
      err => Err(err)
    }
    tx.invalidate()
    match outcome {
      Ok(result) => {
        conn.commit() catch {
          err => {
            rollback_quietly(conn)
            raise db_error_to_storage_error(err)
          }
        }
        result
      }
      Err(err) => {
        rollback_quietly(conn)
        raise err
      }
    }
  })
}

///|
/// Return the immutable `@sql.PgStoreConfig` of this store.
pub fn PgEventStore::config(self : PgEventStore) -> @sql.PgStoreConfig {
  self.config
}

///|
/// Return the derived `@sql.PgSchemaLayout` of this store.
pub fn PgEventStore::layout(self : PgEventStore) -> @sql.PgSchemaLayout {
  self.layout
}

///|
/// Return the underlying `PgPool` backing this store.
pub fn PgEventStore::pool(self : PgEventStore) -> PgPool {
  self.pool
}

///|
fn optional_text_db_value(value : String?) -> @moondb.Value {
  match value {
    Some(text) => @moondb.Value::Text(text)
    None => @moondb.Value::Null
  }
}

///|
fn optional_int64_db_value(value : Int64?) -> @moondb.Value {
  match value {
    Some(n) => @moondb.Value::Int64(n)
    None => @moondb.Value::Null
  }
}

///|
fn optional_json_db_value(value : String?) -> @moondb.Value {
  match value {
    Some(text) => @moondb.Value::Json(text)
    None => @moondb.Value::Null
  }
}

///|
fn optional_blob_db_value(value : Bytes?) -> @moondb.Value {
  match value {
    Some(bytes) => @moondb.Value::Blob(bytes)
    None => @moondb.Value::Null
  }
}

///|
fn read_optional_text_cell(
  row : @moondb.Row,
  index : Int32,
) -> String? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.text(index))
  }
}

///|
fn read_optional_int64_cell(
  row : @moondb.Row,
  index : Int32,
) -> Int64? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.int64(index))
  }
}

///|
fn read_optional_json_cell(
  row : @moondb.Row,
  index : Int32,
) -> String? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.json(index))
  }
}

///|
fn read_optional_blob_cell(
  row : @moondb.Row,
  index : Int32,
) -> Bytes? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.blob(index))
  }
}

///|
fn parse_optional_stream_version(
  raw : Int64?,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  match raw {
    None => None
    Some(n) =>
      if n <= 0L {
        None
      } else {
        Some(
          @eventing.StreamVersion(n) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt stream_version in PostgreSQL row: \{@debug.to_string(err)}",
              )
          },
        )
      }
  }
}

///|
fn parse_optional_global_position(
  raw : Int64?,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  match raw {
    None => None
    Some(n) =>
      Some(
        @eventing.GlobalPosition(n) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt seq_id in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
  }
}

///|
fn parse_optional_stream_type(
  raw : String?,
) -> @eventing.StreamType? raise @eventing.EventStoreError {
  match raw {
    None => None
    Some(text) =>
      Some(
        @eventing.StreamType(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt stream_type in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
  }
}

///|
/// Verify that an existing stream's `StreamType` is compatible with `supplied`.
fn verify_existing_stream_type(
  stream_id : @eventing.StreamId,
  existing : @eventing.StreamType?,
  supplied : @eventing.StreamType?,
) -> Unit raise @eventing.EventStoreError {
  match (existing, supplied) {
    (_, None) => ()
    (Some(ex), Some(sup)) =>
      if ex != sup {
        raise @eventing.EventStoreError::InvalidStream(
          stream_id~,
          reason="stream already exists with a different StreamType",
        )
      }
    (None, Some(_)) =>
      raise @eventing.EventStoreError::InvalidStream(
        stream_id~,
        reason="stream already exists without a StreamType",
      )
  }
}

///|
/// Build the canonical 16-column `SELECT` clause joining `events` and `streams`.
fn PgEventStore::select_events_prefix_sql(self : PgEventStore) -> String {
  "SELECT e.seq_id, e.event_id, e.stream_id, s.stream_type, e.stream_version, " +
  "e.event_type, e.schema_version, e.payload_kind, e.data, e.data_binary, " +
  "e.content_type, e.correlation_id, e.causation_id, e.metadata, e.metadata_raw, " +
  "CAST(ROUND(EXTRACT(EPOCH FROM e.timestamp) * 1000) AS BIGINT) AS recorded_at_ms " +
  "FROM " +
  self.layout.events_table() +
  " e JOIN " +
  self.layout.streams_table() +
  " s ON s.stream_id = e.stream_id"
}

///|
/// Build the single-roundtrip `SELECT ... FROM append_events(...)` SQL string with explicit
/// parameter type casts.
fn PgEventStore::append_events_call_sql(self : PgEventStore) -> String {
  "SELECT status, actual_version, colliding_event_id, out_seq_id, " +
  "out_stream_version, out_recorded_at_ms, out_stream_type FROM " +
  self.layout.append_events_function() +
  "($1::text, $2::text, $3::text, $4::bigint, $5::bigint, " +
  "$6::text[], $7::text[], $8::integer[], $9::text[], " +
  "$10::jsonb[], $11::bytea[], $12::text[], $13::text[], " +
  "$14::text[], $15::jsonb[], $16::bytea[], $17::text)"
}

///|
/// Decode one canonical 16-column event row starting at `col_offset` into a domain
/// `@eventing.StoredEvent[@eventing.Payload]`.
fn decode_stored_event_row_at(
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
    read_optional_text_cell(row, col_offset + 3),
    row.int64(col_offset + 4),
    row.text(col_offset + 5),
    row.int(col_offset + 6),
    row.text(col_offset + 7),
    read_optional_json_cell(row, col_offset + 8),
    read_optional_blob_cell(row, col_offset + 9),
    read_optional_text_cell(row, col_offset + 10),
    read_optional_text_cell(row, col_offset + 11),
    read_optional_text_cell(row, col_offset + 12),
    row.json(col_offset + 13),
    read_optional_blob_cell(row, col_offset + 14),
    row.int64(col_offset + 15),
  ) catch {
    err => raise db_error_to_storage_error(err)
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
  let stream_type = parse_optional_stream_type(raw_stream_type)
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
/// Decode one canonical 16-column event row into a domain `@eventing.StoredEvent[@eventing.Payload]`.
fn decode_stored_event_row(
  row : @moondb.Row,
) -> @eventing.StoredEvent[@eventing.Payload] raise @eventing.EventStoreError {
  decode_stored_event_row_at(row, 0)
}

///|
fn decode_stored_event_rows(
  rows : Array[@moondb.Row],
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let out : Array[@eventing.StoredEvent[@eventing.Payload]] = Array(
    capacity=rows.length(),
  )
  for row in rows {
    out.push(decode_stored_event_row(row))
  }
  ReadOnlyArray::from_array(out)
}

///|
/// Build the 17 ordered bind parameters for `append_events(...)`.
fn build_append_params(
  stream_id : @eventing.StreamId,
  stream_type : @eventing.StreamType?,
  expected_version : @eventing.ExpectedVersion,
  recorded_at : @eventing.Timestamp,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  notify_channel : @sql.PgChannelName?,
) -> (Array[@moondb.Value], Array[@moondb.Value]) {
  let (expected_kind, expected_version_num) = @sql.encode_expected_version(
    expected_version,
  )
  let count = events.length()
  let event_ids : Array[@moondb.Value] = Array(capacity=count)
  let event_types : Array[@moondb.Value] = Array(capacity=count)
  let schema_versions : Array[@moondb.Value] = Array(capacity=count)
  let payload_kinds : Array[@moondb.Value] = Array(capacity=count)
  let data_jsons : Array[@moondb.Value] = Array(capacity=count)
  let data_binaries : Array[@moondb.Value] = Array(capacity=count)
  let content_types : Array[@moondb.Value] = Array(capacity=count)
  let correlation_ids : Array[@moondb.Value] = Array(capacity=count)
  let causation_ids : Array[@moondb.Value] = Array(capacity=count)
  let metadatas : Array[@moondb.Value] = Array(capacity=count)
  let metadata_raws : Array[@moondb.Value] = Array(capacity=count)
  for event in events {
    event_ids.push(@moondb.Value::Text(event.event_id().as_string()))
    event_types.push(@moondb.Value::Text(event.event_type().as_string()))
    schema_versions.push(@moondb.Value::Int(event.schema_version().to_int()))
    let encoded_payload = @sql.PgEncodedPayload::from_payload(event.payload())
    payload_kinds.push(@moondb.Value::Text(encoded_payload.kind().as_string()))
    data_jsons.push(optional_json_db_value(encoded_payload.data_json()))
    data_binaries.push(optional_blob_db_value(encoded_payload.data_binary()))
    content_types.push(optional_text_db_value(encoded_payload.content_type()))
    let encoded_meta = @sql.PgEncodedMetadata::from_metadata(event.metadata())
    correlation_ids.push(optional_text_db_value(encoded_meta.correlation_id()))
    causation_ids.push(optional_text_db_value(encoded_meta.causation_id()))
    metadatas.push(@moondb.Value::Json(encoded_meta.metadata_json()))
    metadata_raws.push(optional_blob_db_value(encoded_meta.metadata_raw()))
  }
  let params : Array[@moondb.Value] = [
    @moondb.Value::Text(stream_id.as_string()),
    optional_text_db_value(stream_type.map(st => st.as_string())),
    @moondb.Value::Text(expected_kind),
    optional_int64_db_value(expected_version_num),
    @moondb.Value::Int64(recorded_at.epoch_millis()),
    @moondb.Value::Array(event_ids),
    @moondb.Value::Array(event_types),
    @moondb.Value::Array(schema_versions),
    @moondb.Value::Array(payload_kinds),
    @moondb.Value::Array(data_jsons),
    @moondb.Value::Array(data_binaries),
    @moondb.Value::Array(content_types),
    @moondb.Value::Array(correlation_ids),
    @moondb.Value::Array(causation_ids),
    @moondb.Value::Array(metadatas),
    @moondb.Value::Array(metadata_raws),
    optional_text_db_value(notify_channel.map(ch => ch.as_string())),
  ]
  (params, event_ids)
}

///|
/// Compute the starting `StreamVersion` for an idempotent retry slice under `expected_version`.
fn idempotent_start_version(
  expected_version : @eventing.ExpectedVersion,
) -> @eventing.StreamVersion? {
  match expected_version {
    NoStream => Some(@eventing.StreamVersion::first())
    Exact(ver) => Some(ver.next()) catch { _ => None }
    Any | StreamExists => None
  }
}

///|
/// Read the originally committed slice of `count` events starting at `start_version` to
/// reconstruct an exact idempotent `AppendResult`.
async fn PgEventStore::read_committed_idempotent_result(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  count : Int32,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  guard idempotent_start_version(expected_version) is Some(start_ver) else {
    raise @eventing.EventStoreError::StorageError(
      reason="idempotent status returned for non-idempotent ExpectedVersion",
    )
  }
  let sql = self.select_events_prefix_sql() +
    " WHERE e.stream_id = $1 AND e.stream_version >= $2 ORDER BY e.stream_version ASC LIMIT $3"
  let rows = conn.query(sql, [
    @moondb.Value::Text(stream_id.as_string()),
    @moondb.Value::Int64(start_ver.to_int64()),
    @moondb.Value::Int(count),
  ]) catch {
    err => raise db_error_to_storage_error(err)
  }
  let stored = decode_stored_event_rows(rows)
  if stored.length() != count || stored.is_empty() {
    raise @eventing.EventStoreError::StorageError(
      reason="idempotent retry slice length mismatch in PostgreSQL",
    )
  }
  let last = stored[stored.length() - 1]
  @eventing.AppendResult(
    stream_id~,
    next_expected_version=Some(last.stream_version()),
    last_global_position=Some(last.global_position()),
    recorded_events=stored,
  )
}

///|
/// Execute a sequence of control SQL statements (such as `SAVEPOINT` / `RELEASE SAVEPOINT` /
/// `BEGIN`) on `conn`.
async fn execute_control_sql(
  conn : @moonpostgres.PgConn,
  statements : ReadOnlyArray[String],
) -> Unit raise @eventing.EventStoreError {
  for stmt in statements {
    ignore(
      conn.execute(stmt, []) catch {
        err => raise db_error_to_storage_error(err)
      },
    )
  }
}

///|
/// Best-effort transaction/savepoint recovery that never masks the primary error if the socket
/// has already closed.
async fn recover_tx_quietly(
  conn : @moonpostgres.PgConn,
  tx_context : @sql.PgTxContext,
) -> Unit noraise {
  @async.protect_from_cancel(() => {
    match tx_context {
      Autocommit => ()
      StoreOwnedTx => rollback_quietly(conn)
      CallerOwnedTxSavepoint =>
        for stmt in tx_context.on_error_recovery_sql() {
          ignore(conn.execute(stmt, []) catch { _ => return })
        }
    }
  }) catch {
    _ => ()
  }
}

///|
/// Outcome classification of `append_on_conn_with_outcome` distinguishing newly inserted non-empty
/// batches (which trigger inline projections and deferred `pg_notify`) from empty batches and
/// idempotent retries (which skip inline projections and `pg_notify`).
priv enum AppendExecutionOutcome {
  Inserted
  EmptyBatch
  Idempotent(tx_open~ : Bool)
}

///|
/// Execute transaction recovery SQL statements cleanly after a `SQLSTATE 23505` error so
/// PostgreSQL exits any aborted transaction/savepoint state before post-conflict inspection.
async fn recover_tx_after_unique_violation(
  conn : @moonpostgres.PgConn,
  tx_context : @sql.PgTxContext,
) -> Unit raise @eventing.EventStoreError {
  match tx_context {
    Autocommit => ()
    StoreOwnedTx | CallerOwnedTxSavepoint =>
      execute_control_sql(conn, tx_context.on_error_recovery_sql())
  }
}

///|
/// Inspect committed stream metadata and colliding `EventId`s on a healthy (post-recovery)
/// connection to normalize a `SQLSTATE 23505` violation deterministically without parsing messages.
async fn PgEventStore::inspect_conflict_snapshot(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  event_count : Int32,
  event_id_values : Array[@moondb.Value],
) -> (@sql.StreamConflictSnapshot, @eventing.StreamType?, Bool) raise @eventing.EventStoreError {
  let stream_rows = conn.query(
    "SELECT version, is_archived, stream_type FROM " +
    self.layout.streams_table() +
    " WHERE stream_id = $1 AND version > 0",
    [@moondb.Value::Text(stream_id.as_string())],
  ) catch {
    err => raise db_error_to_storage_error(err)
  }
  let (actual_version, is_archived, existing_stream_type) : (
    @eventing.StreamVersion?,
    Bool,
    @eventing.StreamType?,
  ) = if stream_rows.is_empty() {
    (None, false, None)
  } else {
    let row = stream_rows[0]
    let (raw_ver, archived, raw_type) = (
      row.int64(0),
      row.bool(1),
      read_optional_text_cell(row, 2),
    ) catch {
      err => raise db_error_to_storage_error(err)
    }
    (
      parse_optional_stream_version(Some(raw_ver)),
      archived,
      parse_optional_stream_type(raw_type),
    )
  }
  let committed_prefix : Array[@eventing.EventId] = []
  if actual_version is Some(_) && event_count > 0 {
    if idempotent_start_version(expected_version) is Some(start_ver) {
      let end_ver = start_ver.to_int64() + event_count.to_int64() - 1L
      let prefix_rows = conn.query(
        "SELECT event_id FROM " +
        self.layout.events_table() +
        " WHERE stream_id = $1 AND stream_version BETWEEN $2 AND $3 ORDER BY stream_version ASC",
        [
          @moondb.Value::Text(stream_id.as_string()),
          @moondb.Value::Int64(start_ver.to_int64()),
          @moondb.Value::Int64(end_ver),
        ],
      ) catch {
        err => raise db_error_to_storage_error(err)
      }
      for row in prefix_rows {
        let raw_id = row.text(0) catch {
          err => raise db_error_to_storage_error(err)
        }
        let eid = @eventing.EventId(raw_id) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt event_id in PostgreSQL row: \{@debug.to_string(err)}",
            )
        }
        committed_prefix.push(eid)
      }
    }
  }
  let colliding_event_id : @eventing.EventId? = if event_id_values.is_empty() {
    None
  } else {
    let dup_rows = conn.query(
      "SELECT event_id FROM " +
      self.layout.events_table() +
      " WHERE event_id = ANY($1::text[]) ORDER BY seq_id ASC LIMIT 1",
      [@moondb.Value::Array(event_id_values)],
    ) catch {
      err => raise db_error_to_storage_error(err)
    }
    if dup_rows.is_empty() {
      None
    } else {
      let raw_id = dup_rows[0].text(0) catch {
        err => raise db_error_to_storage_error(err)
      }
      Some(
        @eventing.EventId(raw_id) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt colliding event_id in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
    }
  }
  let snapshot = @sql.StreamConflictSnapshot(
    actual_version~,
    committed_prefix_event_ids=ReadOnlyArray::from_array(committed_prefix),
    colliding_event_id~,
  )
  (snapshot, existing_stream_type, is_archived)
}

///|
/// Pre-flight pure scan rejecting duplicate `EventId` values inside a single batch before
/// borrowing a connection or touching PostgreSQL.
fn collect_unique_batch_event_ids(
  stream_id : @eventing.StreamId,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> ReadOnlyArray[@eventing.EventId] raise @eventing.EventStoreError {
  let incoming_ids : Array[@eventing.EventId] = Array(capacity=events.length())
  for event in events {
    incoming_ids.push(event.event_id())
  }
  let incoming_event_ids = ReadOnlyArray::from_array(incoming_ids)
  if @sql.find_duplicate_event_id(incoming_event_ids) is Some(dup_id) {
    raise @eventing.EventStoreError::DuplicateEventId(
      stream_id~,
      event_id=dup_id,
    )
  }
  incoming_event_ids
}

///|
/// Execute an atomic append against `conn` using the configured transaction recovery strategy,
/// returning both the `@eventing.AppendResult` and whether new rows were inserted.
///
/// On the normal non-conflicting autocommit path this performs a single PostgreSQL roundtrip to
/// `<schema>.<prefix>append_events(...)`.
async fn PgEventStore::append_on_conn_with_outcome(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
  notify_channel : @sql.PgChannelName?,
  tx_context : @sql.PgTxContext,
) -> (@eventing.AppendResult, AppendExecutionOutcome) raise @eventing.EventStoreError {
  let incoming_event_ids = collect_unique_batch_event_ids(stream_id, events)
  let recorded_at = self.config.clock().now()
  let (params, event_id_values) = build_append_params(
    stream_id, stream_type, expected_version, recorded_at, events, notify_channel,
  )
  let call_sql = self.append_events_call_sql()
  for attempt in 0..<max_unique_violation_retries {
    execute_control_sql(conn, tx_context.before_attempt_sql())
    let query_result : Result[Array[@moondb.Row], @moondb.DbError] = Ok(
      conn.query(call_sql, params),
    ) catch {
      err => Err(err)
    }
    match query_result {
      Ok(rows) => {
        execute_control_sql(conn, tx_context.on_success_sql())
        return self.interpret_append_rows(
          conn, stream_id, expected_version, events, rows,
        )
      }
      Err(db_err) => {
        // Recover aborted transaction state before any inspection or retry so SQLSTATE 25P02
        // never occurs. Preserve the original error on non-23505 failures even if the socket died.
        if !is_pg_unique_violation(db_err) {
          recover_tx_quietly(conn, tx_context)
          raise db_error_to_storage_error(db_err)
        }
        recover_tx_after_unique_violation(conn, tx_context)
        let (snapshot, existing_stream_type, is_archived) = self.inspect_conflict_snapshot(
          conn,
          stream_id,
          expected_version,
          events.length(),
          event_id_values,
        )
        if is_archived {
          raise @eventing.EventStoreError::InvalidStream(
            stream_id~,
            reason="stream is archived",
          )
        }
        match
          @sql.resolve_unique_violation(
            stream_id~,
            expected=expected_version,
            incoming_event_ids~,
            snapshot~,
          ) {
          @sql.UniqueViolationResolution::RetryAppend => {
            if attempt + 1 >= max_unique_violation_retries {
              raise @eventing.EventStoreError::StorageError(
                reason="exceeded concurrent stream-creation retry limit after SQLSTATE 23505",
              )
            }
            execute_control_sql(conn, tx_context.on_retry_prepare_sql())
            continue
          }
          @sql.UniqueViolationResolution::IdempotentRetry => {
            verify_existing_stream_type(
              stream_id, existing_stream_type, stream_type,
            )
            let result = self.read_committed_idempotent_result(
              conn,
              stream_id,
              expected_version,
              events.length(),
            )
            // Under StoreOwnedTx, recovery already executed ROLLBACK so no transaction remains open.
            let tx_open = match tx_context {
              StoreOwnedTx => false
              Autocommit | CallerOwnedTxSavepoint => true
            }
            return (result, AppendExecutionOutcome::Idempotent(tx_open~))
          }
          @sql.UniqueViolationResolution::Fail(store_err) => raise store_err
        }
      }
    }
  }
  raise @eventing.EventStoreError::StorageError(
    reason="exceeded concurrent stream-creation retry limit",
  )
}

///|
/// Interpret the row set returned by `<schema>.<prefix>append_events(...)`.
async fn PgEventStore::interpret_append_rows(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  rows : Array[@moondb.Row],
) -> (@eventing.AppendResult, AppendExecutionOutcome) raise @eventing.EventStoreError {
  if rows.is_empty() {
    raise @eventing.EventStoreError::StorageError(
      reason="append_events returned no rows",
    )
  }
  let status_raw = rows[0].text(0) catch {
    err => raise db_error_to_storage_error(err)
  }
  match @sql.PgAppendStatus::parse(status_raw) {
    Some(Ok) => {
      if events.is_empty() {
        let (raw_ver, raw_seq) = (
          read_optional_int64_cell(rows[0], 1),
          read_optional_int64_cell(rows[0], 3),
        ) catch {
          err => raise db_error_to_storage_error(err)
        }
        return (
          @eventing.AppendResult(
            stream_id~,
            next_expected_version=parse_optional_stream_version(raw_ver),
            last_global_position=parse_optional_global_position(raw_seq),
            recorded_events=[],
          ),
          AppendExecutionOutcome::EmptyBatch,
        )
      }
      if rows.length() != events.length() {
        raise @eventing.EventStoreError::StorageError(
          reason="append_events row count (\{rows.length()}) did not match batch length (\{events.length()})",
        )
      }
      let raw_effective_type = read_optional_text_cell(rows[0], 6) catch {
        err => raise db_error_to_storage_error(err)
      }
      let effective_stream_type = parse_optional_stream_type(raw_effective_type)
      let recorded : Array[@eventing.StoredEvent[@eventing.Payload]] = Array(
        capacity=events.length(),
      )
      for i in 0..<events.length() {
        let row = rows[i]
        let (raw_seq_id, raw_ver, raw_ts_ms) = (
          row.int64(3),
          row.int64(4),
          row.int64(5),
        ) catch {
          err => raise db_error_to_storage_error(err)
        }
        let global_position = @eventing.GlobalPosition(raw_seq_id) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt seq_id returned by append_events: \{@debug.to_string(err)}",
            )
        }
        let stream_version = @eventing.StreamVersion(raw_ver) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt stream_version returned by append_events: \{@debug.to_string(err)}",
            )
        }
        let recorded_at = @eventing.Timestamp(raw_ts_ms) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt timestamp returned by append_events: \{@debug.to_string(err)}",
            )
        }
        let event = events[i]
        recorded.push(
          @eventing.StoredEvent(
            event_id=event.event_id(),
            stream_id~,
            stream_type?=effective_stream_type,
            stream_version~,
            global_position~,
            event_type=event.event_type(),
            schema_version=event.schema_version(),
            recorded_at~,
            metadata=event.metadata(),
            data=event.payload().clone(),
          ),
        )
      }
      let last = recorded[recorded.length() - 1]
      (
        @eventing.AppendResult(
          stream_id~,
          next_expected_version=Some(last.stream_version()),
          last_global_position=Some(last.global_position()),
          recorded_events=ReadOnlyArray::from_array(recorded),
        ),
        AppendExecutionOutcome::Inserted,
      )
    }
    Some(Idempotent) => {
      let result = self.read_committed_idempotent_result(
        conn,
        stream_id,
        expected_version,
        events.length(),
      )
      (result, AppendExecutionOutcome::Idempotent(tx_open=true))
    }
    Some(Conflict) => {
      let raw_actual = read_optional_int64_cell(rows[0], 1) catch {
        err => raise db_error_to_storage_error(err)
      }
      let actual = parse_optional_stream_version(raw_actual)
      raise @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=expected_version,
        actual~,
      )
    }
    Some(Archived) =>
      raise @eventing.EventStoreError::InvalidStream(
        stream_id~,
        reason="stream is archived",
      )
    Some(InvalidStreamType) =>
      raise @eventing.EventStoreError::InvalidStream(
        stream_id~,
        reason="stream already exists with a different or missing StreamType",
      )
    Some(DuplicateEventId) => {
      let raw_colliding = rows[0].text(2) catch {
        err => raise db_error_to_storage_error(err)
      }
      let event_id = @eventing.EventId(raw_colliding) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(
            reason="corrupt colliding_event_id returned by append_events: \{@debug.to_string(err)}",
          )
      }
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~)
    }
    None =>
      raise @eventing.EventStoreError::StorageError(
        reason="unknown status returned by append_events: \{status_raw}",
      )
  }
}

///|
/// Mark an existing stream as archived (`is_archived = TRUE`), rejecting subsequent appends to
/// `stream_id` with `EventStoreError::InvalidStream` while keeping historical events readable.
///
/// Raises `EventStoreError::InvalidStream` if `stream_id` does not exist. Archiving an
/// already-archived stream is idempotent.
pub async fn PgEventStore::archive_stream(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
) -> Unit raise @eventing.EventStoreError {
  let updated_at_ms = self.config.clock().now().epoch_millis()
  let sql = "UPDATE " +
    self.layout.streams_table() +
    " SET is_archived = TRUE, updated_at = to_timestamp(($1::bigint / 1000)::double precision) + (($1::bigint % 1000) * INTERVAL '1 millisecond')" +
    " WHERE stream_id = $2::text AND version > 0"
  let result = self.pool.with_conn(conn => {
    conn.execute(sql, [
      @moondb.Value::Int64(updated_at_ms),
      @moondb.Value::Text(stream_id.as_string()),
    ]) catch {
      err => raise db_error_to_storage_error(err)
    }
  })
  if result.rows_affected == 0L {
    raise @eventing.EventStoreError::InvalidStream(
      stream_id~,
      reason="cannot archive absent stream",
    )
  }
}

///|
/// Return whether `stream_id` exists and is currently marked as archived.
pub async fn PgEventStore::is_stream_archived(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
) -> Bool raise @eventing.EventStoreError {
  let sql = "SELECT is_archived FROM " +
    self.layout.streams_table() +
    " WHERE stream_id = $1::text AND version > 0"
  self.pool.with_conn(conn => {
    let rows = conn.query(sql, [@moondb.Value::Text(stream_id.as_string())]) catch {
      err => raise db_error_to_storage_error(err)
    }
    if rows.is_empty() {
      false
    } else {
      rows[0].bool(0) catch {
        err => raise db_error_to_storage_error(err)
      }
    }
  })
}

///|
/// Build the 5 ordered bind parameters for emitting a deferred transactional `pg_notify` matching
/// the exact JSON payload emitted by `<schema>.<prefix>append_events(...)`.
fn build_pg_notify_params(
  channel : @sql.PgChannelName,
  result : @eventing.AppendResult,
) -> Array[@moondb.Value]? {
  let events = result.recorded_events()
  if events.is_empty() {
    return None
  }
  match result.last_global_position() {
    None => None
    Some(last_pos) =>
      Some([
        @moondb.Value::Text(channel.as_string()),
        @moondb.Value::Text(result.stream_id().as_string()),
        optional_text_db_value(
          events[0].stream_type().map(st => st.as_string()),
        ),
        @moondb.Value::Int64(last_pos.to_int64()),
        @moondb.Value::Int(events.length()),
      ])
  }
}

///|
let deferred_pg_notify_sql : String = "SELECT pg_notify($1::text, jsonb_build_object('stream_id', $2::text, 'stream_type', $3::text, 'last_seq_id', $4::bigint, 'event_count', $5::integer)::text)"

///|
/// Emit a transactional `pg_notify` on `conn` after all registered inline projections succeed.
async fn emit_pg_notify_on_conn(
  conn : @moonpostgres.PgConn,
  channel : @sql.PgChannelName,
  result : @eventing.AppendResult,
) -> Unit raise @eventing.EventStoreError {
  if build_pg_notify_params(channel, result) is Some(params) {
    ignore(
      conn.query(deferred_pg_notify_sql, params) catch {
        err => raise db_error_to_storage_error(err)
      },
    )
  }
}

///|
/// Execute all registered `PgInlineProjection` hooks in registration order on `conn` inside an
/// already-active transaction, invalidating each scoped `PgTx` handle immediately after `apply`
/// returns or raises.
async fn PgEventStore::run_inline_projections_on_conn(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  result : @eventing.AppendResult,
) -> Unit raise @eventing.EventStoreError {
  let recorded = result.recorded_events()
  for proj in self.inline_projections {
    let tx = PgTx::create(conn, self, allow_append=false)
    defer tx.invalidate()
    proj.apply(tx, recorded)
  }
}

///|
/// Roll back and release the outer `append_in_tx` savepoint quietly after a normal
/// `EventStoreError` without masking the primary error.
async fn rollback_append_tx_savepoint_quietly(
  conn : @moonpostgres.PgConn,
) -> Unit noraise {
  @async.protect_from_cancel(() => {
    for
      stmt in [
        "ROLLBACK TO SAVEPOINT eventing_append_tx_sp", "RELEASE SAVEPOINT eventing_append_tx_sp",
      ] {
      ignore(conn.execute(stmt, []) catch { _ => return })
    }
  }) catch {
    _ => ()
  }
}

///|
/// Execute an append inside a caller-owned transaction (`PgEventStore::with_transaction`) using
/// `SAVEPOINT` recovery on `SQLSTATE 23505` so the outer transaction never enters `25P02`.
///
/// On normal `EventStoreError` when inline projections are registered, rolls back to the outer
/// `eventing_append_tx_sp` savepoint so the caller's outer transaction stays healthy. On task
/// cancellation mid-query, unwinds directly to `PgPool::with_conn`, which closes the interrupted
/// connection immediately without blocking on savepoint SQL over half-read wire frames.
async fn PgEventStore::append_in_tx_on_conn(
  self : PgEventStore,
  conn : @moonpostgres.PgConn,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  ignore(collect_unique_batch_event_ids(stream_id, events))
  if self.inline_projections.is_empty() {
    let (result, _outcome) = self.append_on_conn_with_outcome(
      conn,
      stream_id,
      expected_version,
      events,
      stream_type,
      self.config.notify_channel(),
      @sql.PgTxContext::CallerOwnedTxSavepoint,
    )
    return result
  }
  execute_control_sql(conn, ["SAVEPOINT eventing_append_tx_sp"])
  let step_result : Result[@eventing.AppendResult, @eventing.EventStoreError] = try {
    let (result, outcome) = self.append_on_conn_with_outcome(
      conn,
      stream_id,
      expected_version,
      events,
      stream_type,
      None,
      @sql.PgTxContext::CallerOwnedTxSavepoint,
    )
    match outcome {
      Inserted => {
        self.run_inline_projections_on_conn(conn, result)
        if self.config.notify_channel() is Some(channel) {
          emit_pg_notify_on_conn(conn, channel, result)
        }
      }
      EmptyBatch | Idempotent(_) => ()
    }
    execute_control_sql(conn, ["RELEASE SAVEPOINT eventing_append_tx_sp"])
    Ok(result)
  } catch {
    err => Err(err)
  }
  match step_result {
    Ok(result) => result
    Err(err) => {
      rollback_append_tx_savepoint_quietly(conn)
      raise err
    }
  }
}

///|
/// Execute an append inside a store-owned transaction when one or more `PgInlineProjection` hooks
/// are registered, running hooks in registration order, deferring `pg_notify` until hooks succeed,
/// rolling back atomically on any failure, and skipping hooks on idempotent retries or empty batches.
///
/// On task cancellation mid-query, unwinds directly to `PgPool::with_conn`, which closes the
/// interrupted connection immediately so PostgreSQL aborts the uncommitted transaction on disconnect.
async fn PgEventStore::append_with_inline_projections(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.pool.with_conn(conn => {
    conn.begin() catch {
      err => raise db_error_to_storage_error(err)
    }
    let step_result : Result[@eventing.AppendResult, @eventing.EventStoreError] = try {
      let (result, outcome) = self.append_on_conn_with_outcome(
        conn,
        stream_id,
        expected_version,
        events,
        stream_type,
        None,
        @sql.PgTxContext::StoreOwnedTx,
      )
      match outcome {
        Inserted => {
          self.run_inline_projections_on_conn(conn, result)
          if self.config.notify_channel() is Some(channel) {
            emit_pg_notify_on_conn(conn, channel, result)
          }
          conn.commit() catch {
            err => raise db_error_to_storage_error(err)
          }
          Ok(result)
        }
        EmptyBatch => {
          conn.commit() catch {
            err => raise db_error_to_storage_error(err)
          }
          Ok(result)
        }
        Idempotent(tx_open=still_open) => {
          if still_open {
            conn.commit() catch {
              err => raise db_error_to_storage_error(err)
            }
          }
          Ok(result)
        }
      }
    } catch {
      err => Err(err)
    }
    match step_result {
      Ok(result) => result
      Err(err) => {
        rollback_quietly(conn)
        raise err
      }
    }
  })
}

///|
/// Append a batch of `ProposedEvent` values to `stream_id` atomically in a single database
/// roundtrip on the non-conflicting autocommit path, or inside a store-owned transaction when
/// inline projections are registered.
async fn PgEventStore::append_impl(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  ignore(collect_unique_batch_event_ids(stream_id, events))
  if !self.inline_projections.is_empty() {
    return self.append_with_inline_projections(
      stream_id, expected_version, events, stream_type,
    )
  }
  self.pool.with_conn(conn => {
    let (result, _outcome) = self.append_on_conn_with_outcome(
      conn,
      stream_id,
      expected_version,
      events,
      stream_type,
      self.config.notify_channel(),
      @sql.PgTxContext::Autocommit,
    )
    result
  })
}

///|
/// Read events from `stream_id` in `Forward` or `Backward` order with optional inclusive
/// `from_version` and `batch_size`.
async fn PgEventStore::read_stream_impl(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let params : Array[@moondb.Value] = [
    @moondb.Value::Text(stream_id.as_string()),
  ]
  let sb = StringBuilder()
  sb.write_string(self.select_events_prefix_sql())
  sb.write_string(" WHERE e.stream_id = $1")
  let mut next_param = 2
  match (options.direction(), options.from_version()) {
    (Forward, Some(from_ver)) => {
      sb.write_string(" AND e.stream_version >= $")
      sb.write_string(next_param.to_string())
      params.push(@moondb.Value::Int64(from_ver.to_int64()))
      next_param += 1
    }
    (Backward, Some(from_ver)) => {
      sb.write_string(" AND e.stream_version <= $")
      sb.write_string(next_param.to_string())
      params.push(@moondb.Value::Int64(from_ver.to_int64()))
      next_param += 1
    }
    (_, None) => ()
  }
  match options.direction() {
    Forward => sb.write_string(" ORDER BY e.stream_version ASC")
    Backward => sb.write_string(" ORDER BY e.stream_version DESC")
  }
  if options.batch_size() is Some(batch_size) {
    sb.write_string(" LIMIT $")
    sb.write_string(next_param.to_string())
    params.push(@moondb.Value::Int(batch_size.to_int()))
  }
  let sql = sb.to_string()
  self.pool.with_conn(conn => {
    let rows = conn.query(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    }
    decode_stored_event_rows(rows)
  })
}

///|
/// Read committed events across all streams in strictly increasing `seq_id` order with optional
/// exclusive `after_position`, `stream_type` filter, and `batch_size`.
async fn PgEventStore::read_all_impl(
  self : PgEventStore,
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let params : Array[@moondb.Value] = []
  let clauses : Array[String] = []
  let mut next_param = 1
  if options.after_position() is Some(pos) {
    clauses.push("e.seq_id > $" + next_param.to_string())
    params.push(@moondb.Value::Int64(pos.to_int64()))
    next_param += 1
  }
  if options.stream_type() is Some(st) {
    clauses.push("s.stream_type = $" + next_param.to_string())
    params.push(@moondb.Value::Text(st.as_string()))
    next_param += 1
  }
  let sb = StringBuilder()
  sb.write_string(self.select_events_prefix_sql())
  if !clauses.is_empty() {
    sb.write_string(" WHERE ")
    sb.write_string(clauses.join(" AND "))
  }
  sb.write_string(" ORDER BY e.seq_id ASC")
  if options.batch_size() is Some(batch_size) {
    sb.write_string(" LIMIT $")
    sb.write_string(next_param.to_string())
    params.push(@moondb.Value::Int(batch_size.to_int()))
  }
  let sql = sb.to_string()
  self.pool.with_conn(conn => {
    let rows = conn.query(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    }
    decode_stored_event_rows(rows)
  })
}

///|
/// Return the latest committed `StreamVersion` of `stream_id`, or `None` if the stream is absent.
async fn PgEventStore::stream_version_impl(
  self : PgEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  let sql = "SELECT version FROM " +
    self.layout.streams_table() +
    " WHERE stream_id = $1::text AND version > 0"
  self.pool.with_conn(conn => {
    let rows = conn.query(sql, [@moondb.Value::Text(stream_id.as_string())]) catch {
      err => raise db_error_to_storage_error(err)
    }
    if rows.is_empty() {
      None
    } else {
      let raw_ver = rows[0].int64(0) catch {
        err => raise db_error_to_storage_error(err)
      }
      parse_optional_stream_version(Some(raw_ver))
    }
  })
}

///|
pub impl @eventing.EventStore for PgEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
pub impl @eventing.EventStore for PgEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_stream_impl(stream_id, options)
}

///|
pub impl @eventing.EventStore for PgEventStore with fn read_all(self, options~) {
  self.read_all_impl(options)
}

///|
pub impl @eventing.EventStore for PgEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_impl(stream_id)
}
