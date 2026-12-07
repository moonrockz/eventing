///|
async test "open initializes pragmas, user_version, and all STRICT schema objects" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let timeout = BusyTimeout(2500)
  let db = SqliteDatabase::open(
    SqliteConfig::in_memory(clock=clock.clock()).with_busy_timeout(timeout),
  )
  defer db.close()
  let fk_rows = db.driver.query("PRAGMA foreign_keys", [])
  assert_eq(fk_rows.length(), 1)
  assert_eq(fk_rows[0].int(0), 1)
  let bt_rows = db.driver.query("PRAGMA busy_timeout", [])
  assert_eq(bt_rows.length(), 1)
  assert_eq(bt_rows[0].int(0), 2500)
  let uv_rows = db.driver.query("PRAGMA user_version", [])
  assert_eq(uv_rows.length(), 1)
  assert_eq(uv_rows[0].int(0), 1)

  let tables = db.driver.query(
    "SELECT name, sql FROM sqlite_master WHERE type = 'table' AND name IN ('eventing_events', 'eventing_checkpoints', 'eventing_snapshots') ORDER BY name ASC",
    [],
  )
  assert_eq(tables.length(), 3)
  assert_eq(tables[0].text(0), "eventing_checkpoints")
  assert_true(tables[0].text(1).contains("STRICT"))
  assert_eq(tables[1].text(0), "eventing_events")
  assert_true(tables[1].text(1).contains("STRICT"))
  assert_eq(tables[2].text(0), "eventing_snapshots")
  assert_true(tables[2].text(1).contains("STRICT"))

  let indexes = db.driver.query(
    "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_eventing_events_stream_type_global_pos'",
    [],
  )
  assert_eq(indexes.length(), 1)

  // Verify STRICT typing and CHECK constraints reject invalid rows on all three tables.
  let bad_event_type = try {
    db.driver.execute(
      "INSERT INTO eventing_events (event_id, stream_id, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('e1', 's1', 'not-an-int', 't', 1, 0, '{}', 'json', '{}')",
      [],
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(bad_event_type)

  let bad_checkpoint_pos = try {
    db.driver.execute(
      "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('p1', 0, 10)",
      [],
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(bad_checkpoint_pos)

  let bad_snapshot_payload = try {
    db.driver.execute(
      "INSERT INTO eventing_snapshots (stream_id, stream_version, schema_version, payload_kind, content_type, payload_json, payload_blob, recorded_at) VALUES ('s1', 1, 1, 'binary', NULL, NULL, X'01', 10)",
      [],
    )
    |> ignore
    false
  } catch {
    _ => true
  }
  assert_true(bad_snapshot_payload)
}

///|
async test "bootstrap_schema is idempotent and preserves existing data" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(2_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let store : &@eventing.EventStore = db.event_store()
  ignore(
    store.append(
      @eventing.StreamId("account-1"),
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("evt-1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 100 }),
        ),
      ],
      stream_type=None,
    ),
  )
  db.driver.execute(
    "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('balances', 1, 2000)",
    [],
  )
  |> ignore
  db.driver.execute(
    "INSERT INTO eventing_snapshots (stream_id, stream_version, schema_version, payload_kind, payload_json, recorded_at) VALUES ('account-1', 1, 1, 'json', '{\"balance\":100}', 2000)",
    [],
  )
  |> ignore

  bootstrap_schema(db.driver)

  assert_eq(read_user_version(db.driver), 1)
  assert_eq(
    db.driver.query("SELECT COUNT(*) FROM eventing_events", [])[0].int(0),
    1,
  )
  assert_eq(
    db.driver.query("SELECT COUNT(*) FROM eventing_checkpoints", [])[0].int(0),
    1,
  )
  assert_eq(
    db.driver.query("SELECT COUNT(*) FROM eventing_snapshots", [])[0].int(0),
    1,
  )
}

///|
async test "initialize_connection rejects newer and negative user_version without modifying tables" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(3_000L))
  let cfg = SqliteConfig::in_memory(clock=clock.clock())

  let future_driver = @moonsqlite.SqliteDriver::open(":memory:")
  future_driver.execute(
    "CREATE TABLE sentinel (id INTEGER PRIMARY KEY) STRICT",
    [],
  )
  |> ignore
  future_driver.execute("PRAGMA user_version = 2", []) |> ignore
  let future_err : SqliteOpenError? = try {
    ignore(initialize_connection(future_driver, cfg))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    future_err,
    Some(UnsupportedSchemaVersion(found=2, max_supported=1)),
  )
  assert_true(future_driver.is_closed())

  let neg_driver = @moonsqlite.SqliteDriver::open(":memory:")
  neg_driver.execute("PRAGMA user_version = -1", []) |> ignore
  let neg_err : SqliteOpenError? = try {
    ignore(initialize_connection(neg_driver, cfg))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(neg_err, Some(UnsupportedSchemaVersion(found=-1, max_supported=1)))
  assert_true(neg_driver.is_closed())
}

///|
async test "FIFO exclusive connection gate serializes concurrent operations and close()" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(4_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  let store : &@eventing.EventStore = db.event_store()
  let stream = @eventing.StreamId("account-fifo")
  let order : Array[String] = []

  @async.with_task_group(group => {
    // Task 1 acquires the exclusive gate, opens a write transaction, yields, then commits.
    group.spawn_bg(() => {
      db.gate.acquire()
      defer db.gate.release()
      order.push("tx1:start")
      db.driver.execute("BEGIN IMMEDIATE", []) |> ignore
      @async.sleep(30)
      db.driver.execute("COMMIT", []) |> ignore
      order.push("tx1:end")
    })
    // Let task 1 acquire the gate first.
    @async.pause()

    // Task 2 (append), Task 3 (read_stream), and Task 4 (close) queue in FIFO order behind Task 1.
    group.spawn_bg(() => {
      let res = store.append(
        stream,
        NoStream,
        [
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("evt-fifo-1"),
            event_type=@eventing.EventType("account.opened.v1"),
            payload=@eventing.Payload::Json({ "balance": 10 }),
          ),
        ],
        stream_type=None,
      )
      assert_eq(res.recorded_events().length(), 1)
      order.push("append2:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      let rows = store.read_stream(
        stream,
        options=@eventing.ReadStreamOptions(),
      )
      assert_eq(rows.length(), 1)
      order.push("read3:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      db.close()
      order.push("close4:done")
    })
  })

  assert_eq(order, [
    "tx1:start", "tx1:end", "append2:done", "read3:done", "close4:done",
  ])
  assert_true(db.is_closed())

  let after_close = try {
    ignore(store.stream_version(stream))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(after_close)
}

///|
fn valid_sample_event_row() -> EventRow {
  EventRow::{
    global_position: 1L,
    event_id: "evt-row-1",
    stream_id: "account-42",
    stream_type: Some("account"),
    stream_version: 1L,
    event_type: "account.opened.v1",
    schema_version: 1,
    recorded_at: 1_700_000_000_000L,
    correlation_id: Some("corr-1"),
    causation_id: Some("caus-1"),
    metadata_json: "{\"tenant\":\"acme\"}",
    payload_kind: "json",
    content_type: None,
    payload_json: Some("{\"balance\":100}"),
    payload_blob: None,
  }
}

///|
fn assert_decode_row_storage_error(
  row : EventRow,
  label : String,
) -> Unit raise {
  let err : @eventing.EventStoreError? = try {
    ignore(decode_event_row(row))
    None
  } catch {
    e => Some(e)
  }
  match err {
    Some(@eventing.EventStoreError::StorageError(reason~)) =>
      assert_true(!reason.is_empty())
    _ => fail("expected StorageError for corrupt row case: \{label}")
  }
}

///|
test "row DTO codec round-trips JSON, Binary, empty Binary, and EventMetadata losslessly" {
  let stream_id = @eventing.StreamId("account-codec")
  let stream_type = @eventing.StreamType("account")
  let recorded_at = @eventing.Timestamp(1_700_000_000_123L)
  let metadata = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(@eventing.CorrelationId("corr-99")))
    .with_causation_id(Some(@eventing.CausationId("caus-88")))
    .with_custom("actor", "teller-1")
    .with_custom("note", "line1\n\"quoted\"\\slash")
  let json_payload = @eventing.Payload::Json({
    "amount": 42.5,
    "active": true,
    "note": null,
    "tags": ["vip", "eu"],
    "nested": { "k": "v" },
  })
  let json_evt = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-json"),
    event_type=@eventing.EventType("account.opened.v1"),
    schema_version=@eventing.SchemaVersion(2),
    payload=json_payload,
    metadata~,
  )
  let encoded_json = encode_proposed_row(
    stream_id~,
    stream_type=Some(stream_type),
    stream_version=@eventing.StreamVersion::first(),
    recorded_at~,
    event=json_evt,
  )
  assert_eq(encoded_json.payload_kind, "json")
  assert_eq(encoded_json.content_type, None)
  assert_eq(encoded_json.payload_blob, None)
  assert_eq(encoded_json.to_insert_params().length(), 14)

  let decoded_json = decode_event_row(EventRow::{
    global_position: 7L,
    event_id: encoded_json.event_id,
    stream_id: encoded_json.stream_id,
    stream_type: encoded_json.stream_type,
    stream_version: encoded_json.stream_version,
    event_type: encoded_json.event_type,
    schema_version: encoded_json.schema_version,
    recorded_at: encoded_json.recorded_at,
    correlation_id: encoded_json.correlation_id,
    causation_id: encoded_json.causation_id,
    metadata_json: encoded_json.metadata_json,
    payload_kind: encoded_json.payload_kind,
    content_type: encoded_json.content_type,
    payload_json: encoded_json.payload_json,
    payload_blob: encoded_json.payload_blob,
  })
  assert_eq(decoded_json.global_position(), @eventing.GlobalPosition(7L))
  assert_eq(decoded_json.event_id(), @eventing.EventId("evt-json"))
  assert_eq(decoded_json.stream_id(), stream_id)
  assert_eq(decoded_json.stream_type(), Some(stream_type))
  assert_eq(decoded_json.stream_version(), @eventing.StreamVersion::first())
  assert_eq(decoded_json.schema_version(), @eventing.SchemaVersion(2))
  assert_eq(decoded_json.recorded_at(), recorded_at)
  assert_eq(decoded_json.metadata(), metadata)
  assert_eq(decoded_json.data(), json_payload)

  // Binary payload with NUL and high bytes, plus empty binary payload.
  let bin_ct = @eventing.ContentType("application/octet-stream")
  let bin_cases : ReadOnlyArray[Bytes] = [
    Bytes::from_array([b'\x00', b'\x01', b'\x7F', b'\xFF']),
    Bytes::from_array([]),
  ]
  for i in 0..<bin_cases.length() {
    let bytes = bin_cases[i]
    let bin_payload = @eventing.Payload::Binary(bytes, content_type=bin_ct)
    let bin_evt = @eventing.ProposedEvent(
      event_id=@eventing.EventId("evt-bin-\{i}"),
      event_type=@eventing.EventType("account.raw.v1"),
      payload=bin_payload,
    )
    let encoded_bin = encode_proposed_row(
      stream_id~,
      stream_type=None,
      stream_version=@eventing.StreamVersion((i + 2).to_int64()),
      recorded_at~,
      event=bin_evt,
    )
    assert_eq(encoded_bin.payload_kind, "binary")
    assert_eq(encoded_bin.payload_json, None)
    let decoded_bin = decode_event_row(EventRow::{
      global_position: (i + 8).to_int64(),
      event_id: encoded_bin.event_id,
      stream_id: encoded_bin.stream_id,
      stream_type: encoded_bin.stream_type,
      stream_version: encoded_bin.stream_version,
      event_type: encoded_bin.event_type,
      schema_version: encoded_bin.schema_version,
      recorded_at: encoded_bin.recorded_at,
      correlation_id: encoded_bin.correlation_id,
      causation_id: encoded_bin.causation_id,
      metadata_json: encoded_bin.metadata_json,
      payload_kind: encoded_bin.payload_kind,
      content_type: encoded_bin.content_type,
      payload_json: encoded_bin.payload_json,
      payload_blob: encoded_bin.payload_blob,
    })
    assert_eq(decoded_bin.stream_type(), None)
    assert_eq(decoded_bin.metadata(), @eventing.EventMetadata::empty())
    assert_eq(decoded_bin.data(), bin_payload)
  }
}

///|
test "decode_event_row raises StorageError for every corrupt column invariant" {
  let base = valid_sample_event_row()
  assert_decode_row_storage_error(
    EventRow::{ ..base, global_position: 0L, },
    "global_position=0",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, event_id: "", },
    "empty event_id",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, stream_id: " bad ", },
    "whitespace stream_id",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, stream_type: Some(""), },
    "empty stream_type",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, stream_version: 0L, },
    "stream_version=0",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, event_type: "", },
    "empty event_type",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, schema_version: 0, },
    "schema_version=0",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, recorded_at: -1L, },
    "negative recorded_at",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, correlation_id: Some(""), },
    "empty correlation_id",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, causation_id: Some(""), },
    "empty causation_id",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, metadata_json: "{not-json", },
    "malformed metadata_json",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, metadata_json: "[]", },
    "array metadata_json",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, metadata_json: "{\"count\": 1}", },
    "non-string metadata value",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, payload_kind: "xml", },
    "unknown payload_kind",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, payload_json: None, },
    "json missing payload_json",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, payload_json: Some("{bad"), },
    "json malformed payload_json",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, content_type: Some("application/json"), },
    "json unexpected content_type",
  )
  assert_decode_row_storage_error(
    EventRow::{ ..base, payload_blob: Some(b"\x01"), },
    "json unexpected payload_blob",
  )
  assert_decode_row_storage_error(
    EventRow::{
      ..base,
      payload_kind: "binary",
      content_type: None,
      payload_json: None,
      payload_blob: Some(b"\x01"),
    },
    "binary missing content_type",
  )
  assert_decode_row_storage_error(
    EventRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some(""),
      payload_json: None,
      payload_blob: Some(b"\x01"),
    },
    "binary invalid content_type",
  )
  assert_decode_row_storage_error(
    EventRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some("application/octet-stream"),
      payload_json: None,
      payload_blob: None,
    },
    "binary missing payload_blob",
  )
  assert_decode_row_storage_error(
    EventRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some("application/octet-stream"),
      payload_json: Some("{}"),
      payload_blob: Some(b"\x01"),
    },
    "binary unexpected payload_json",
  )
}

///|
async test "live SQLite corrupt rows raise EventStoreError::StorageError instead of panicking" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(5_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let store : &@eventing.EventStore = db.event_store()

  // Insert a row that satisfies SQLite STRICT types but has invalid metadata_json and payload_json.
  db.driver.execute(
    "INSERT INTO eventing_events (event_id, stream_id, stream_type, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('evt-corrupt-1', 'corrupt-stream', 'account', 1, 'account.opened.v1', 1, 5000, '{not-json', 'json', '{\"ok\":true}')",
    [],
  )
  |> ignore

  let read_stream_err = try {
    ignore(
      store.read_stream(
        @eventing.StreamId("corrupt-stream"),
        options=@eventing.ReadStreamOptions(),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(read_stream_err)

  let read_all_err = try {
    ignore(store.read_all(options=@eventing.ReadAllOptions()))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(read_all_err)

  // Insert a row with an empty stream_type so query_stream_head also catches corrupt domain text.
  db.driver.execute(
    "INSERT INTO eventing_events (event_id, stream_id, stream_type, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('evt-corrupt-2', 'corrupt-head', '', 1, 'account.opened.v1', 1, 5000, '{}', 'json', '{}')",
    [],
  )
  |> ignore

  let head_err = try {
    ignore(store.stream_version(@eventing.StreamId("corrupt-head")))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(head_err)
}

///|
test "is_sqlite_unique_violation inspects structured DbError metadata without parsing messages" {
  let detail_2067 = @moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Integrity,
    sqlstate: None,
    code: Some(2067),
    message: "",
    detail: None,
    hint: None,
    severity: None,
  }
  assert_true(is_sqlite_unique_violation(@moondb.DbError::Server(detail_2067)))

  // Unrelated message still classifies as true from structured fields alone.
  assert_true(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        message: "completely unrelated text",
      }),
    ),
  )

  // Other error codes, ErrorKinds, non-None sqlstate, or non-Server variants must not match.
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        code: Some(19),
        message: "UNIQUE constraint failed: eventing_events.event_id",
      }),
    ),
  )
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        code: Some(275),
      }),
    ),
  )
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        code: None,
      }),
    ),
  )
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        kind: @moondb.ErrorKind::Operational,
      }),
    ),
  )
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::Server(@moondb.ServerDetail::{
        ..detail_2067,
        sqlstate: Some("23505"),
      }),
    ),
  )
  assert_false(
    is_sqlite_unique_violation(
      @moondb.DbError::QueryError(
        "UNIQUE constraint failed: eventing_events.event_id",
      ),
    ),
  )
  assert_false(is_sqlite_unique_violation(@moondb.DbError::Closed))
}

///|
async test "live SQLite code 2067 normalizes to DuplicateEventId vs ConcurrencyConflict" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(6_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let store : &@eventing.EventStore = db.event_store()
  let stream = @eventing.StreamId("account-2067")
  ignore(
    store.append(
      stream,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("evt-existing"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 10 }),
        ),
      ],
      stream_type=None,
    ),
  )

  // 1. Trigger a real SQLite UNIQUE (stream_id, stream_version) code 2067 error with a fresh event_id.
  let version_db_err : @moondb.DbError? = try {
    db.driver.execute(
      "INSERT INTO eventing_events (event_id, stream_id, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('evt-fresh-collision', 'account-2067', 1, 'account.opened.v1', 1, 6000, '{}', 'json', '{}')",
      [],
    )
    |> ignore
    None
  } catch {
    err => Some(err)
  }
  guard version_db_err is Some(ver_err) else {
    fail("expected SQLite UNIQUE (stream_id, stream_version) DbError")
  }
  assert_true(is_sqlite_unique_violation(ver_err))
  let normalized_conflict = normalize_insert_error(
    db.driver,
    ver_err,
    stream,
    NoStream,
    @eventing.EventId("evt-fresh-collision"),
  )
  assert_eq(
    normalized_conflict,
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id=stream,
      expected=NoStream,
      actual=Some(@eventing.StreamVersion::first()),
    ),
  )

  // 2. Trigger a real SQLite UNIQUE (event_id) code 2067 error at a non-colliding stream version.
  let id_db_err : @moondb.DbError? = try {
    db.driver.execute(
      "INSERT INTO eventing_events (event_id, stream_id, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('evt-existing', 'account-2067', 2, 'account.deposited.v1', 1, 6000, '{}', 'json', '{}')",
      [],
    )
    |> ignore
    None
  } catch {
    err => Some(err)
  }
  guard id_db_err is Some(dup_err) else {
    fail("expected SQLite UNIQUE (event_id) DbError")
  }
  assert_true(is_sqlite_unique_violation(dup_err))
  let normalized_dup = normalize_insert_error(
    db.driver,
    dup_err,
    stream,
    Exact(@eventing.StreamVersion::first()),
    @eventing.EventId("evt-existing"),
  )
  assert_eq(
    normalized_dup,
    @eventing.EventStoreError::DuplicateEventId(
      stream_id=stream,
      event_id=@eventing.EventId("evt-existing"),
    ),
  )

  // 3. Trigger a non-2067 CHECK constraint error -> normalizes to StorageError.
  let check_db_err : @moondb.DbError? = try {
    db.driver.execute(
      "INSERT INTO eventing_events (event_id, stream_id, stream_version, event_type, schema_version, recorded_at, metadata_json, payload_kind, payload_json) VALUES ('evt-bad-check', 'account-2067', 0, 'account.opened.v1', 1, 6000, '{}', 'json', '{}')",
      [],
    )
    |> ignore
    None
  } catch {
    err => Some(err)
  }
  guard check_db_err is Some(chk_err) else {
    fail("expected SQLite CHECK constraint DbError")
  }
  assert_false(is_sqlite_unique_violation(chk_err))
  let normalized_storage = normalize_insert_error(
    db.driver,
    chk_err,
    stream,
    Exact(@eventing.StreamVersion::first()),
    @eventing.EventId("evt-bad-check"),
  )
  assert_true(normalized_storage is @eventing.EventStoreError::StorageError(_))
}

///|
async test "with_immediate_transaction commits, rolls back on error/Rollback, and avoids stray rollback if BEGIN fails" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(7_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()

  // Rollback outcome leaves zero writes.
  let rolled = db.with_immediate_transaction(driver => {
    ignore(
      driver.execute(
        "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('p-rollback', 1, 7000)",
        [],
      ) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.to_string())
      },
    )
    ImmediateTxOutcome::Rollback(42)
  })
  assert_eq(rolled, 42)
  assert_eq(
    db.driver.query("SELECT COUNT(*) FROM eventing_checkpoints", [])[0].int(0),
    0,
  )

  // Raised EventStoreError rolls back partial writes cleanly.
  let raised : @eventing.EventStoreError? = try {
    let _ : Unit = db.with_immediate_transaction(driver => {
      ignore(
        driver.execute(
          "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('p-err', 1, 7000)",
          [],
        ) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        },
      )
      raise @eventing.EventStoreError::StorageError(reason="simulated abort")
    })
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    raised,
    Some(@eventing.EventStoreError::StorageError(reason="simulated abort")),
  )
  assert_eq(
    db.driver.query("SELECT COUNT(*) FROM eventing_checkpoints", [])[0].int(0),
    0,
  )

  // If a raw transaction is already active so BEGIN IMMEDIATE fails, with_immediate_transaction
  // raises StorageError WITHOUT issuing a stray ROLLBACK against the outer raw transaction.
  db.driver.execute("BEGIN IMMEDIATE", []) |> ignore
  db.driver.execute(
    "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('p-outer', 1, 7000)",
    [],
  )
  |> ignore
  let nested_err = try {
    ignore(
      db.with_immediate_transaction(_driver => ImmediateTxOutcome::Commit(())),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(nested_err)
  // Outer raw transaction must still be open and committable because no stray ROLLBACK ran.
  db.driver.execute("COMMIT", []) |> ignore
  assert_eq(
    db.driver.query(
      "SELECT COUNT(*) FROM eventing_checkpoints WHERE projection_name = 'p-outer'",
      [],
    )[0].int(0),
    1,
  )
}
