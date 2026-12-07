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
