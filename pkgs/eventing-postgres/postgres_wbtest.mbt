///|
test "classify_db_error classifies structured SQLSTATE 23505 without inspecting message text" {
  let pg_23505 = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Integrity,
    sqlstate: Some("23505"),
    code: None,
    message: "totally arbitrary text without constraint name",
    detail: None,
    hint: None,
    severity: Some("ERROR"),
  })
  assert_eq(
    classify_db_error(pg_23505),
    Some(@sql.PgErrorClass::UniqueViolation),
  )
  assert_true(is_pg_unique_violation(pg_23505))
  // Non-null vendor code or non-Integrity kind is NOT a PostgreSQL moonpostgres 23505.
  let sqlite_like = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Integrity,
    sqlstate: Some("23505"),
    code: Some(2067),
    message: "duplicate key value violates unique constraint",
    detail: None,
    hint: None,
    severity: None,
  })
  assert_false(is_pg_unique_violation(sqlite_like))
  let aborted = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Internal,
    sqlstate: Some("25P02"),
    code: None,
    message: "current transaction is aborted",
    detail: None,
    hint: None,
    severity: Some("ERROR"),
  })
  assert_eq(
    classify_db_error(aborted),
    Some(@sql.PgErrorClass::AbortedTransaction),
  )
  assert_false(is_pg_unique_violation(aborted))
  assert_eq(classify_db_error(@moondb.DbError::Closed), None)
  assert_false(is_pg_unique_violation(@moondb.DbError::ConnectError("refused")))
}

///|
test "prepare_pg_query_for_driver handles both 0-param simple queries and parameterized JSONB queries" {
  // 0-param query: moonpostgres sends simple query verbatim, so ?? must be unescaped back to ?.
  let zero_param = @sql.PgQuery::from_sql(
    "SELECT event_id FROM \"banking\".\"eventing_events\" WHERE metadata ? 'tenant' AND data ?| array['a','b'] AND data ?& array['c']",
  )
  let (sql0, params0) = prepare_pg_query_for_driver(zero_param)
  assert_eq(params0.length(), 0)
  assert_eq(
    sql0, "SELECT event_id FROM \"banking\".\"eventing_events\" WHERE metadata ? 'tenant' AND data ?| array['a','b'] AND data ?& array['c']",
  )
  // Parameterized query: moonpostgres runs translate_placeholders, so ?? stays doubled and $1 stays intact.
  let with_param = @sql.PgQuery::from_sql(
      "SELECT event_id FROM \"banking\".\"eventing_events\" WHERE metadata ? ",
    )
    .param(@sql.PgParam::Text("tenant"))
    .sql(" AND metadata ?| ")
    .param(
      @sql.PgParam::Array([@sql.PgParam::Text("a"), @sql.PgParam::Text("b")]),
    )
  let (sql1, params1) = prepare_pg_query_for_driver(with_param)
  assert_eq(params1.length(), 2)
  assert_eq(
    sql1, "SELECT event_id FROM \"banking\".\"eventing_events\" WHERE metadata ?? $1 AND metadata ??| $2",
  )
  assert_eq(
    @moonpostgres.translate_placeholders(sql1),
    "SELECT event_id FROM \"banking\".\"eventing_events\" WHERE metadata ? $1 AND metadata ?| $2",
  )
}

///|
test "build_append_params encodes jsonb, json_raw, binary, and metadata_raw into 17 parameters" {
  let stream_id = @eventing.StreamId("account-42")
  let stream_type = Some(@eventing.StreamType("account"))
  let ts = @eventing.Timestamp(1_700_000_000_123L)
  let bin = Bytes::from_array([b'\x00', b'\xFF'])
  let ct = @eventing.ContentType("application/octet-stream")
  let nul_meta = @eventing.EventMetadata::empty().with_custom("k", "v\u{00}1")
  let events : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("e1"),
      event_type=@eventing.EventType("account.opened.v1"),
      payload=@eventing.Payload::Json({ "balance": 100 }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("e2"),
      event_type=@eventing.EventType("account.note.v1"),
      payload=@eventing.Payload::Json({ "note": "a\u{00}b" }),
      metadata=nul_meta,
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("e3"),
      event_type=@eventing.EventType("account.blob.v1"),
      schema_version=@eventing.SchemaVersion(2),
      payload=@eventing.Payload::Binary(bin, content_type=ct),
    ),
  ]
  let (params, event_id_vals) = build_append_params(
    stream_id,
    stream_type,
    @eventing.ExpectedVersion::NoStream,
    ts,
    events,
    Some(@sql.PgChannelName("banking_events")),
  )
  assert_eq(params.length(), 17)
  assert_eq(event_id_vals.length(), 3)
  assert_eq(params[0], @moondb.Value::Text("account-42"))
  assert_eq(params[1], @moondb.Value::Text("account"))
  assert_eq(params[2], @moondb.Value::Text("no_stream"))
  assert_eq(params[3], @moondb.Value::Null)
  assert_eq(params[4], @moondb.Value::Int64(1_700_000_000_123L))
  assert_eq(
    params[8],
    @moondb.Value::Array([
      @moondb.Value::Text("jsonb"),
      @moondb.Value::Text("json_raw"),
      @moondb.Value::Text("binary"),
    ]),
  )
  assert_eq(params[16], @moondb.Value::Text("banking_events"))
}

///|
test "decode_stored_event_row decodes jsonb, json_raw, and binary PostgreSQL rows losslessly" {
  let cols : Array[String] = [
    "seq_id", "event_id", "stream_id", "stream_type", "stream_version", "event_type",
    "schema_version", "payload_kind", "data", "data_binary", "content_type", "correlation_id",
    "causation_id", "metadata", "metadata_raw", "recorded_at_ms",
  ]
  let raw_json_bytes = b"{\"note\":\"a\\u0000b\"}"
  let row = @moondb.Row::{
    columns: cols,
    values: [
      @moondb.Value::Int64(9L),
      @moondb.Value::Text("evt-raw"),
      @moondb.Value::Text("account-42"),
      @moondb.Value::Text("account"),
      @moondb.Value::Int64(2L),
      @moondb.Value::Text("account.note.v1"),
      @moondb.Value::Int(1),
      @moondb.Value::Text("json_raw"),
      @moondb.Value::Null,
      @moondb.Value::Blob(raw_json_bytes),
      @moondb.Value::Null,
      @moondb.Value::Text("corr-7"),
      @moondb.Value::Null,
      @moondb.Value::Json("{\"tenant\":\"acme\"}"),
      @moondb.Value::Null,
      @moondb.Value::Int64(1_700_000_000_555L),
    ],
  }
  let stored = decode_stored_event_row(row)
  assert_eq(stored.global_position(), @eventing.GlobalPosition(9L))
  assert_eq(stored.stream_version(), @eventing.StreamVersion(2L))
  assert_eq(stored.stream_type(), Some(@eventing.StreamType("account")))
  assert_eq(stored.recorded_at(), @eventing.Timestamp(1_700_000_000_555L))
  assert_eq(stored.data(), @eventing.Payload::Json({ "note": "a\u{00}b" }))
  assert_eq(
    stored.metadata().correlation_id(),
    Some(@eventing.CorrelationId("corr-7")),
  )
  assert_eq(stored.metadata().get("tenant"), Some("acme"))
}

///|
async test "PgPool lifecycle and PgEventStore pre-flight duplicate EventId check work without DB socket" {
  let conn_cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    database="postgres",
  )
  let pool_cfg = @sql.PoolConfig(
    min_connections=0,
    max_connections=4,
    acquire_timeout=@sql.DurationMillis(250L),
  )
  let pool = PgPool(connection=conn_cfg, pool=pool_cfg)
  assert_eq(pool.max_size(), 4)
  assert_false(pool.is_closed())
  let store_cfg = @sql.PgStoreConfig(
    clock=@eventing.Clock::fixed(@eventing.Timestamp(1_000L)),
    schema=@sql.PgSchemaName("banking"),
  )
  let store = PgEventStore(pool~, config=store_cfg)
  assert_eq(store.layout().streams_table(), "\"banking\".\"eventing_streams\"")
  // Pre-flight intra-batch duplicate EventId rejects before acquiring a connection or touching PG.
  let stream = @eventing.StreamId("account-dup")
  let dup = @eventing.EventId("dup-1")
  let ev = @eventing.ProposedEvent(
    event_id=dup,
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 10 }),
  )
  pool.close()
  assert_true(pool.is_closed())
  // Closing a second time is idempotent.
  pool.close()
  assert_true(pool.is_closed())
  // Pre-flight check rejects intra-batch duplicates BEFORE touching the pool or opening a socket.
  let caught_dup = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream,
        @eventing.ExpectedVersion::NoStream,
        [ev, ev],
        stream_type=None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) =>
      stream_id == stream && event_id == dup
    _ => false
  }
  assert_true(caught_dup)
  // Distinct EventIds on a closed pool fail with StorageError.
  let caught_closed = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream,
        @eventing.ExpectedVersion::NoStream,
        [ev],
        stream_type=None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(caught_closed)
}

///|
test "PgCheckpointStore parameter encoding, upsert SQL, and row decoding preserve GlobalPosition and Clock timestamps" {
  let layout = @sql.PgSchemaLayout(
    schema=@sql.PgSchemaName("banking"),
    table_prefix=@sql.TablePrefix("evt_"),
  )
  let sql = checkpoint_upsert_sql(layout)
  assert_true(sql.contains("\"banking\".\"evt_event_progression\""))
  assert_true(sql.contains("ON CONFLICT (projection_name) DO UPDATE"))
  let proj = @eventing.ProjectionName("audit-summary")
  let pos = @eventing.GlobalPosition(42L)
  let ts = @eventing.Timestamp(1_700_000_012_345L)
  let params = build_checkpoint_save_params(proj, pos, ts)
  assert_eq(params.length(), 3)
  assert_eq(params[0], @moondb.Value::Text("audit-summary"))
  assert_eq(params[1], @moondb.Value::Int64(42L))
  assert_eq(params[2], @moondb.Value::Int64(1_700_000_012_345L))
  let ok_row = @moondb.Row::{
    columns: ["last_seq_id"],
    values: [@moondb.Value::Int64(99L)],
  }
  assert_eq(decode_checkpoint_row(ok_row), @eventing.GlobalPosition(99L))
  let corrupt_row = @moondb.Row::{
    columns: ["last_seq_id"],
    values: [@moondb.Value::Int64(0L)],
  }
  let caught_corrupt = try {
    ignore(decode_checkpoint_row(corrupt_row))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(caught_corrupt)
}

///|
test "PgSnapshotStore encodes and decodes jsonb, json_raw (NUL), and binary snapshots losslessly" {
  let layout = @sql.PgSchemaLayout(
    schema=@sql.PgSchemaName("banking"),
    table_prefix=@sql.TablePrefix("evt_"),
  )
  let upsert = snapshot_upsert_sql(layout)
  assert_true(upsert.contains("\"banking\".\"evt_snapshots\""))
  assert_true(upsert.contains("ON CONFLICT (stream_id) DO UPDATE"))
  assert_true(upsert.contains("payload_kind = EXCLUDED.payload_kind"))
  let select_sql = snapshot_select_sql(layout)
  assert_true(select_sql.contains("\"banking\".\"evt_snapshots\""))

  let stream = @eventing.StreamId("account-42")
  let ts = @eventing.Timestamp(1_700_000_055_789L)
  // 1. Standard JSON snapshot -> payload_kind = 'jsonb'
  let snap_json = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion(5L),
    schema_version=@eventing.SchemaVersion(1),
    payload=@eventing.Payload::Json({ "balance": 250, "status": "open" }),
    recorded_at=ts,
  )
  let p_json = build_snapshot_save_params(snap_json)
  assert_eq(p_json.length(), 8)
  assert_eq(p_json[3], @moondb.Value::Text("jsonb"))
  assert_true(p_json[4] is @moondb.Value::Json(_))
  assert_eq(p_json[5], @moondb.Value::Null)
  assert_eq(p_json[6], @moondb.Value::Null)
  assert_eq(p_json[7], @moondb.Value::Int64(1_700_000_055_789L))

  // 2. JSON snapshot containing U+0000 -> payload_kind = 'json_raw'
  let snap_nul = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion(6L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Json({ "note": "before\u{00}after" }),
    recorded_at=ts,
  )
  let p_nul = build_snapshot_save_params(snap_nul)
  assert_eq(p_nul[3], @moondb.Value::Text("json_raw"))
  assert_eq(p_nul[4], @moondb.Value::Null)
  assert_true(p_nul[5] is @moondb.Value::Blob(_))
  assert_eq(p_nul[6], @moondb.Value::Null)

  // 3. Binary snapshot -> payload_kind = 'binary'
  let bin = Bytes::from_array([b'\x00', b'\x10', b'\xFF'])
  let ct = @eventing.ContentType("application/octet-stream")
  let snap_bin = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion(7L),
    schema_version=@eventing.SchemaVersion(3),
    payload=@eventing.Payload::Binary(bin, content_type=ct),
    recorded_at=ts,
  )
  let p_bin = build_snapshot_save_params(snap_bin)
  assert_eq(p_bin[3], @moondb.Value::Text("binary"))
  assert_eq(p_bin[4], @moondb.Value::Null)
  assert_eq(p_bin[5], @moondb.Value::Blob(bin))
  assert_eq(p_bin[6], @moondb.Value::Text("application/octet-stream"))

  // Round-trip decode_snapshot_row for all 3 payload_kind variants.
  let cols : Array[String] = [
    "stream_id", "stream_version", "schema_version", "payload_kind", "data", "data_binary",
    "content_type", "recorded_at_ms",
  ]
  assert_eq(
    decode_snapshot_row(@moondb.Row::{ columns: cols, values: p_json, }),
    snap_json,
  )
  assert_eq(
    decode_snapshot_row(@moondb.Row::{ columns: cols, values: p_nul, }),
    snap_nul,
  )
  assert_eq(
    decode_snapshot_row(@moondb.Row::{ columns: cols, values: p_bin, }),
    snap_bin,
  )

  // Corrupt payload columns raise EventStoreError::StorageError.
  let bad_row = @moondb.Row::{
    columns: cols,
    values: [
      @moondb.Value::Text("account-42"),
      @moondb.Value::Int64(1L),
      @moondb.Value::Int(1),
      @moondb.Value::Text("jsonb"),
      @moondb.Value::Null,
      @moondb.Value::Blob(bin),
      @moondb.Value::Null,
      @moondb.Value::Int64(1_700_000_055_789L),
    ],
  }
  let caught_bad = try {
    ignore(decode_snapshot_row(bad_row))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(caught_bad)
}

///|
async test "PgCheckpointStore and PgSnapshotStore expose accessors and map closed-pool errors to StorageError" {
  let conn_cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    database="postgres",
  )
  let pool = PgPool(
    connection=conn_cfg,
    pool=@sql.PoolConfig(
      min_connections=0,
      max_connections=2,
      acquire_timeout=@sql.DurationMillis(250L),
    ),
  )
  let store_cfg = @sql.PgStoreConfig(
    clock=@eventing.Clock::fixed(@eventing.Timestamp(2_000L)),
    schema=@sql.PgSchemaName("banking"),
  )
  let cp_store = PgCheckpointStore(pool~, config=store_cfg)
  let snap_store = PgSnapshotStore(pool~, config=store_cfg)
  assert_eq(
    cp_store.layout().event_progression_table(),
    "\"banking\".\"eventing_event_progression\"",
  )
  assert_eq(
    snap_store.layout().snapshots_table(),
    "\"banking\".\"eventing_snapshots\"",
  )
  assert_eq(cp_store.config().schema(), @sql.PgSchemaName("banking"))
  assert_eq(snap_store.config().schema(), @sql.PgSchemaName("banking"))
  assert_false(cp_store.pool().is_closed())
  assert_false(snap_store.pool().is_closed())
  pool.close()

  let proj = @eventing.ProjectionName("audit-summary")
  let stream = @eventing.StreamId("account-42")
  let snap = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion::first(),
    payload=@eventing.Payload::Json({ "balance": 10 }),
    recorded_at=@eventing.Timestamp(2_000L),
  )
  let cp_load_err = try {
    ignore(@eventing.CheckpointStore::load(cp_store, proj))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let cp_save_err = try {
    @eventing.CheckpointStore::save(
      cp_store,
      proj,
      @eventing.GlobalPosition::first(),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let snap_load_err = try {
    ignore(@eventing.SnapshotStore::load(snap_store, stream))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let snap_save_err = try {
    @eventing.SnapshotStore::save(snap_store, snap)
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(cp_load_err)
  assert_true(cp_save_err)
  assert_true(snap_load_err)
  assert_true(snap_save_err)
}

///|
test "prepare_raw_sql_for_driver escapes JSONB operators while preserving $1/$2 positional params" {
  let raw = @sql.RawSql(
    "UPDATE account_balances SET balance = $1 WHERE metadata ? $2 AND tags ?| $3 AND flags ?& $4 AND note = 'is valid?'",
  )
  let params : ReadOnlyArray[@sql.PgParam] = [
    @sql.PgParam::Int64(500L),
    @sql.PgParam::Text("vip"),
    @sql.PgParam::Array([@sql.PgParam::Text("a"), @sql.PgParam::Text("b")]),
    @sql.PgParam::Array([@sql.PgParam::Text("x")]),
  ]
  let (sql_params, values) = prepare_raw_sql_for_driver(raw, params)
  assert_eq(
    sql_params, "UPDATE account_balances SET balance = $1 WHERE metadata ?? $2 AND tags ??| $3 AND flags ??& $4 AND note = 'is valid?'",
  )
  assert_eq(values.length(), 4)
  assert_eq(values[0], @moondb.Value::Int64(500L))
  assert_eq(values[1], @moondb.Value::Text("vip"))
  assert_eq(
    @moonpostgres.translate_placeholders(sql_params),
    "UPDATE account_balances SET balance = $1 WHERE metadata ? $2 AND tags ?| $3 AND flags ?& $4 AND note = 'is valid?'",
  )

  // Pre-prepared PgSql passes straight through prepare_pg_sql_for_driver without double-escaping.
  let prepared = raw.prepare()
  let (sql_prepared, values_prepared) = prepare_pg_sql_for_driver(
    prepared, params,
  )
  assert_eq(sql_prepared, sql_params)
  assert_eq(values_prepared.length(), 4)

  // Parameterless SQL uses simple query protocol verbatim, so unquoted ? stays single ?.
  let (sql_zero, values_zero) = prepare_raw_sql_for_driver(
    @sql.RawSql(
      "SELECT id FROM account_balances WHERE metadata ? 'vip' AND note = 'why?'",
    ),
    [],
  )
  assert_eq(values_zero.length(), 0)
  assert_eq(
    sql_zero, "SELECT id FROM account_balances WHERE metadata ? 'vip' AND note = 'why?'",
  )
}

///|
test "build_pg_notify_params mirrors append_events notification payload shape" {
  let channel = @sql.PgChannelName("banking_events")
  let stream_id = @eventing.StreamId("account-42")
  let empty_result = @eventing.AppendResult(
    stream_id~,
    next_expected_version=None,
    last_global_position=None,
    recorded_events=[],
  )
  assert_eq(build_pg_notify_params(channel, empty_result), None)

  let recorded_1 = @eventing.StoredEvent(
    event_id=@eventing.EventId("ev-1"),
    stream_id~,
    stream_type=@eventing.StreamType("account"),
    stream_version=@eventing.StreamVersion(1L),
    global_position=@eventing.GlobalPosition(10L),
    event_type=@eventing.EventType("account.opened.v1"),
    schema_version=@eventing.SchemaVersion::first(),
    recorded_at=@eventing.Timestamp(1_000L),
    metadata=@eventing.EventMetadata::empty(),
    data=@eventing.Payload::Json({ "amount": 100 }),
  )
  let recorded_2 = @eventing.StoredEvent(
    event_id=@eventing.EventId("ev-2"),
    stream_id~,
    stream_type=@eventing.StreamType("account"),
    stream_version=@eventing.StreamVersion(2L),
    global_position=@eventing.GlobalPosition(11L),
    event_type=@eventing.EventType("account.deposited.v1"),
    schema_version=@eventing.SchemaVersion::first(),
    recorded_at=@eventing.Timestamp(1_000L),
    metadata=@eventing.EventMetadata::empty(),
    data=@eventing.Payload::Json({ "amount": 50 }),
  )
  let non_empty = @eventing.AppendResult(
    stream_id~,
    next_expected_version=Some(@eventing.StreamVersion(2L)),
    last_global_position=Some(@eventing.GlobalPosition(11L)),
    recorded_events=[recorded_1, recorded_2],
  )
  let params = build_pg_notify_params(channel, non_empty).unwrap()
  assert_eq(params.length(), 5)
  assert_eq(params[0], @moondb.Value::Text("banking_events"))
  assert_eq(params[1], @moondb.Value::Text("account-42"))
  assert_eq(params[2], @moondb.Value::Text("account"))
  assert_eq(params[3], @moondb.Value::Int64(11L))
  assert_eq(params[4], @moondb.Value::Int(2))
}

///|
async test "PgEventStore::with_inline_projection is immutable and with_transaction maps closed pool" {
  let conn_cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    database="postgres",
  )
  let pool = PgPool(
    connection=conn_cfg,
    pool=@sql.PoolConfig(
      min_connections=0,
      max_connections=2,
      acquire_timeout=@sql.DurationMillis(250L),
    ),
  )
  let store_cfg = @sql.PgStoreConfig(
    clock=@eventing.Clock::fixed(@eventing.Timestamp(3_000L)),
    schema=@sql.PgSchemaName("banking"),
  )
  let base_store = PgEventStore(pool~, config=store_cfg)
  let proj_a = inline_projection(
    name=@eventing.ProjectionName("balance-view"),
    apply=(_tx, _events) => (),
  )
  let proj_b = inline_projection(name=@eventing.ProjectionName("audit-view"), apply=(
    _tx,
    _events,
  ) => ())
  let store_a = base_store.with_inline_projection(proj_a)
  let store_ab = store_a.with_inline_projection(proj_b)

  assert_eq(base_store.inline_projection_names(), [])
  assert_eq(store_a.inline_projection_names(), [
    @eventing.ProjectionName("balance-view"),
  ])
  assert_eq(store_ab.inline_projection_names(), [
    @eventing.ProjectionName("balance-view"),
    @eventing.ProjectionName("audit-view"),
  ])

  pool.close()
  // Pre-flight duplicate EventId check still rejects before opening a transaction.
  let stream = @eventing.StreamId("account-inline-dup")
  let dup_id = @eventing.EventId("dup-inline-1")
  let ev = @eventing.ProposedEvent(
    event_id=dup_id,
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "amount": 10 }),
  )
  let caught_dup = try {
    ignore(
      @eventing.EventStore::append(
        store_ab,
        stream,
        @eventing.ExpectedVersion::NoStream,
        [ev, ev],
        stream_type=None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) =>
      stream_id == stream && event_id == dup_id
    _ => false
  }
  assert_true(caught_dup)

  // with_transaction fails cleanly with StorageError on a closed pool.
  let tx_err = try {
    ignore(store_ab.with_transaction(_tx => 42))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(tx_err)
}
