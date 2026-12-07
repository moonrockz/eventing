///|
/// SQLite extended error code for `SQLITE_CONSTRAINT_UNIQUE`.
let sqlite_constraint_unique_code : Int32 = 2067

///|
/// Canonical column list for reading `eventing_events` rows into `EventRow`.
let select_event_columns_sql : String = "global_position, event_id, stream_id, stream_type, stream_version, event_type, schema_version, recorded_at, correlation_id, causation_id, metadata_json, payload_kind, content_type, payload_json, payload_blob"

///|
/// Durable SQLite implementation of `@eventing.EventStore` backed by a `SqliteDatabase`.
///
/// Optionally executes registered `SqliteInlineProjection` hooks inside the exact same
/// `BEGIN IMMEDIATE` transaction as `append`.
pub struct SqliteEventStore {
  priv db : SqliteDatabase
  priv inline_projections : ReadOnlyArray[&SqliteInlineProjection]
}

///|
/// Return a new `SqliteEventStore` with `projection` appended to the end of its inline projection
/// hook list, leaving `self` unchanged.
pub fn SqliteEventStore::with_inline_projection(
  self : SqliteEventStore,
  projection : &SqliteInlineProjection,
) -> SqliteEventStore {
  let next : Array[&SqliteInlineProjection] = []
  for existing in self.inline_projections {
    next.push(existing)
  }
  next.push(projection)
  SqliteEventStore::{
    db: self.db,
    inline_projections: ReadOnlyArray::from_array(next),
  }
}

///|
/// Check for duplicate `EventId` values within an incoming batch before opening a transaction.
fn check_batch_unique_event_ids(
  stream_id : @eventing.StreamId,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> Unit raise @eventing.EventStoreError {
  let seen : Map[@eventing.EventId, Unit] = Map([])
  for event in events {
    let id = event.event_id()
    if seen.contains(id) {
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=id)
    }
    seen[id] = ()
  }
}

///|
/// Return whether a `@moondb.DbError` is a structured SQLite `UNIQUE` integrity violation (`code 2067`).
fn is_sqlite_unique_violation(err : @moondb.DbError) -> Bool {
  match err {
    @moondb.DbError::Server(detail) =>
      detail.kind == @moondb.ErrorKind::Integrity &&
      detail.code == Some(sqlite_constraint_unique_code) &&
      detail.sqlstate is None
    _ => false
  }
}

///|
fn query_stream_head(
  driver : @moonsqlite.SqliteDriver,
  stream_id : @eventing.StreamId,
) -> (
  @eventing.StreamVersion?,
  @eventing.GlobalPosition?,
  @eventing.StreamType?,
) raise @eventing.EventStoreError {
  let rows = driver.query(
    "SELECT stream_version, global_position, stream_type FROM eventing_events WHERE stream_id = ? ORDER BY stream_version DESC LIMIT 1",
    [@moondb.Value::Text(stream_id.as_string())],
  ) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  if rows.is_empty() {
    return (None, None, None)
  }
  let row = rows[0]
  let raw_version = row.int64(0) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  let raw_position = row.int64(1) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  let raw_type = read_optional_text(row, 2) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  let version = @eventing.StreamVersion(raw_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_version in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let position = @eventing.GlobalPosition(raw_position) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt global_position in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let stream_type : @eventing.StreamType? = match raw_type {
    Some(text) =>
      Some(
        @eventing.StreamType(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt stream_type in SQLite row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  (Some(version), Some(position), stream_type)
}

///|
fn resolve_stream_type(
  stream_id : @eventing.StreamId,
  existing_version : @eventing.StreamVersion?,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
) -> @eventing.StreamType? raise @eventing.EventStoreError {
  match existing_version {
    None => supplied_type
    Some(_) =>
      match (existing_type, supplied_type) {
        (existing, None) => existing
        (Some(existing), Some(supplied)) =>
          if existing == supplied {
            Some(existing)
          } else {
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
}

///|
fn event_id_exists(
  driver : @moonsqlite.SqliteDriver,
  event_id : @eventing.EventId,
) -> Bool raise @eventing.EventStoreError {
  let rows = driver.query(
    "SELECT 1 FROM eventing_events WHERE event_id = ? LIMIT 1",
    [@moondb.Value::Text(event_id.as_string())],
  ) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  !rows.is_empty()
}

///|
fn decode_rows(
  rows : Array[@moondb.Row],
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  for row in rows {
    out.push(decode_event_row(extract_event_row(row)))
  }
  ReadOnlyArray::from_array(out)
}

///|
/// Classify an `INSERT` `@moondb.DbError` using structured metadata (`code == Some(2067)`,
/// `kind == Integrity`, `sqlstate == None`) and committed database state without parsing error
/// message text.
fn normalize_insert_error(
  driver : @moonsqlite.SqliteDriver,
  err : @moondb.DbError,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  event_id : @eventing.EventId,
) -> @eventing.EventStoreError raise @eventing.EventStoreError {
  if is_sqlite_unique_violation(err) {
    if event_id_exists(driver, event_id) {
      return @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~)
    }
    let (current_actual, _, _) = query_stream_head(driver, stream_id)
    return @eventing.EventStoreError::ConcurrencyConflict(
      stream_id~,
      expected=expected_version,
      actual=current_actual,
    )
  }
  @eventing.EventStoreError::StorageError(reason=err.to_string())
}

///|
/// Check whether a mismatched `NoStream` or `Exact(v)` append matches an already-committed exact
/// ordered `EventId` slice on `stream_id`, returning the reconstructed original `AppendResult`.
fn try_match_idempotent_retry(
  driver : @moonsqlite.SqliteDriver,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  actual_version : @eventing.StreamVersion?,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> @eventing.AppendResult? raise @eventing.EventStoreError {
  if events.is_empty() || actual_version is None {
    return None
  }
  let expected_start : @eventing.StreamVersion? = match expected_version {
    NoStream => Some(@eventing.StreamVersion::first())
    Exact(v) => Some(v.next()) catch { _ => None }
    Any | StreamExists => None
  }
  guard expected_start is Some(start_ver) else { return None }
  let rows = driver.query(
    "SELECT \{select_event_columns_sql} FROM eventing_events WHERE stream_id = ? AND stream_version >= ? ORDER BY stream_version ASC LIMIT ?",
    [
      @moondb.Value::Text(stream_id.as_string()),
      @moondb.Value::Int64(start_ver.to_int64()),
      @moondb.Value::Int(events.length()),
    ],
  ) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  if rows.length() != events.length() {
    return None
  }
  let start_64 = start_ver.to_int64()
  for i in 0..<events.length() {
    let row_event_id = rows[i].text(1) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="failed to read SQLite event_id: \{err}",
        )
    }
    let row_version = rows[i].int64(4) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="failed to read SQLite stream_version: \{err}",
        )
    }
    if row_event_id != events[i].event_id().as_string() ||
      row_version < start_64 ||
      row_version - start_64 != i.to_int64() {
      return None
    }
  }
  ignore(
    resolve_stream_type(stream_id, actual_version, existing_type, supplied_type),
  )
  let stored = decode_rows(rows)
  let last = stored[stored.length() - 1]
  Some(
    @eventing.AppendResult(
      stream_id~,
      next_expected_version=Some(last.stream_version()),
      last_global_position=Some(last.global_position()),
      recorded_events=stored,
    ),
  )
}

///|
async fn SqliteEventStore::append_impl(
  self : SqliteEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  check_batch_unique_event_ids(stream_id, events)
  self.db.with_immediate_transaction_async(driver => {
    let (actual_version, last_stream_position, existing_type) = query_stream_head(
      driver, stream_id,
    )
    if !expected_version.matches(actual_version) {
      if try_match_idempotent_retry(
          driver, stream_id, expected_version, actual_version, existing_type, stream_type,
          events,
        )
        is Some(reconstructed) {
        return ImmediateTxOutcome::Rollback(reconstructed)
      }
      raise @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=expected_version,
        actual=actual_version,
      )
    }
    let effective_stream_type = resolve_stream_type(
      stream_id, actual_version, existing_type, stream_type,
    )
    if events.is_empty() {
      return ImmediateTxOutcome::Rollback(
        @eventing.AppendResult(
          stream_id~,
          next_expected_version=actual_version,
          last_global_position=last_stream_position,
          recorded_events=[],
        ),
      )
    }
    let recorded_at = self.db.clock.now()
    let recorded : Array[@eventing.StoredEvent[@eventing.Payload]] = []
    let mut next_ver = actual_version
    let mut last_pos = last_stream_position
    for event in events {
      let ver = match next_ver {
        None => @eventing.StreamVersion::first()
        Some(v) =>
          v.next() catch {
            _ =>
              raise @eventing.EventStoreError::StorageError(
                reason="stream version overflow",
              )
          }
      }
      let row_dto = encode_proposed_row(
        stream_id~,
        stream_type=effective_stream_type,
        stream_version=ver,
        recorded_at~,
        event~,
      )
      let insert_rows = driver.query(
        "INSERT INTO eventing_events (event_id, stream_id, stream_type, stream_version, event_type, schema_version, recorded_at, correlation_id, causation_id, metadata_json, payload_kind, content_type, payload_json, payload_blob) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING global_position",
        row_dto.to_insert_params(),
      ) catch {
        err =>
          raise normalize_insert_error(
            driver,
            err,
            stream_id,
            expected_version,
            event.event_id(),
          )
      }
      if insert_rows.is_empty() {
        raise @eventing.EventStoreError::StorageError(
          reason="INSERT RETURNING global_position produced no row",
        )
      }
      let raw_global_pos = insert_rows[0].int64(0) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.to_string())
      }
      let global_position = @eventing.GlobalPosition(raw_global_pos) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(
            reason="invalid global_position returned by SQLite: \{@debug.to_string(err)}",
          )
      }
      recorded.push(
        @eventing.StoredEvent(
          event_id=event.event_id(),
          stream_id~,
          stream_type?=effective_stream_type,
          stream_version=ver,
          global_position~,
          event_type=event.event_type(),
          schema_version=event.schema_version(),
          recorded_at~,
          metadata=event.metadata(),
          data=event.payload(),
        ),
      )
      next_ver = Some(ver)
      last_pos = Some(global_position)
    }
    let recorded_events = ReadOnlyArray::from_array(recorded)
    for projection in self.inline_projections {
      let tx = SqliteTransaction::create(driver)
      defer tx.invalidate()
      projection.apply(tx, recorded_events)
    }
    ImmediateTxOutcome::Commit(
      @eventing.AppendResult(
        stream_id~,
        next_expected_version=next_ver,
        last_global_position=last_pos,
        recorded_events~,
      ),
    )
  })
}

///|
async fn SqliteEventStore::read_stream_impl(
  self : SqliteEventStore,
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.db.with_connection_sync(driver => {
    let params : Array[@moondb.Value] = [
      @moondb.Value::Text(stream_id.as_string()),
    ]
    let sql = StringBuilder()
    sql.write_string(
      "SELECT \{select_event_columns_sql} FROM eventing_events WHERE stream_id = ?",
    )
    match (options.direction(), options.from_version()) {
      (Forward, Some(from_ver)) => {
        sql.write_string(" AND stream_version >= ?")
        params.push(@moondb.Value::Int64(from_ver.to_int64()))
      }
      (Backward, Some(from_ver)) => {
        sql.write_string(" AND stream_version <= ?")
        params.push(@moondb.Value::Int64(from_ver.to_int64()))
      }
      (_, None) => ()
    }
    match options.direction() {
      Forward => sql.write_string(" ORDER BY stream_version ASC")
      Backward => sql.write_string(" ORDER BY stream_version DESC")
    }
    if options.batch_size() is Some(batch_size) {
      sql.write_string(" LIMIT ?")
      params.push(@moondb.Value::Int(batch_size.to_int()))
    }
    let rows = driver.query(sql.to_string(), params) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    decode_rows(rows)
  })
}

///|
async fn SqliteEventStore::read_all_impl(
  self : SqliteEventStore,
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.db.with_connection_sync(driver => {
    let params : Array[@moondb.Value] = []
    let clauses : Array[String] = []
    if options.after_position() is Some(pos) {
      clauses.push("global_position > ?")
      params.push(@moondb.Value::Int64(pos.to_int64()))
    }
    if options.stream_type() is Some(st) {
      clauses.push("stream_type = ?")
      params.push(@moondb.Value::Text(st.as_string()))
    }
    let sql = StringBuilder()
    sql.write_string("SELECT \{select_event_columns_sql} FROM eventing_events")
    if !clauses.is_empty() {
      sql.write_string(" WHERE ")
      sql.write_string(clauses.join(" AND "))
    }
    sql.write_string(" ORDER BY global_position ASC")
    if options.batch_size() is Some(batch_size) {
      sql.write_string(" LIMIT ?")
      params.push(@moondb.Value::Int(batch_size.to_int()))
    }
    let rows = driver.query(sql.to_string(), params) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    decode_rows(rows)
  })
}

///|
async fn SqliteEventStore::stream_version_impl(
  self : SqliteEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  self.db.with_connection_sync(driver => {
    let (version, _, _) = query_stream_head(driver, stream_id)
    version
  })
}

///|
pub impl @eventing.EventStore for SqliteEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
pub impl @eventing.EventStore for SqliteEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_stream_impl(stream_id, options)
}

///|
pub impl @eventing.EventStore for SqliteEventStore with fn read_all(
  self,
  options~,
) {
  self.read_all_impl(options)
}

///|
pub impl @eventing.EventStore for SqliteEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_impl(stream_id)
}
