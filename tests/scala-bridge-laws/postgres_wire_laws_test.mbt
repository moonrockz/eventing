///|
/// Four-target property-based wire codec and golden-vector laws for PostgreSQL and native bridge DTOs
/// (`wasm`, `wasm-gc`, `js`, `native`).

///|
let ident_alpha : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'm', 'n', 'p', 'q', 'r', 's', 't', '_',
]

///|
let ident_body : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', '0', '1', '2', '3', '4', '5', '_',
]

///|
let sqlstate_chars : ReadOnlyArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'P', 'X',
]

///|
fn gen_pg_ident(size : Int32, rng : @quickcheck.RandomState) -> String {
  let cap = if size <= 1 { 1 } else if size > 20 { 20 } else { size }
  let len = 1 + rng.next_positive_int() % cap
  let buf = StringBuilder()
  buf.write_char(ident_alpha[rng.next_positive_int() % ident_alpha.length()])
  for _ in 1..<len {
    buf.write_char(ident_body[rng.next_positive_int() % ident_body.length()])
  }
  buf.to_string()
}

///|
fn gen_sqlstate(rng : @quickcheck.RandomState) -> String {
  let buf = StringBuilder()
  for _ in 0..<5 {
    buf.write_char(
      sqlstate_chars[rng.next_positive_int() % sqlstate_chars.length()],
    )
  }
  buf.to_string()
}

///|
fn gen_bytes(size : Int32, rng : @quickcheck.RandomState) -> Bytes {
  let cap = if size <= 0 { 1 } else if size > 24 { 24 } else { size }
  let len = rng.next_positive_int() % (cap + 1)
  Bytes::makei(len, _ => (rng.next_positive_int() % 256).to_byte())
}

///|
#derive(Debug)
priv struct ArbPgConfigSample {
  host : String
  port : Int32
  user : String
  password : String
  database : String
  schema : String
  prefix : String
  channel : String?
  min_conn : Int32
  max_conn : Int32
  acquire_ms : Int64
  clock_mode : Int32
  ts_ms : Int64
}

///|
impl @quickcheck.Arbitrary for ArbPgConfigSample with fn arbitrary(size, rng) {
  let min_conn = rng.next_positive_int() % 8
  let max_conn = min_conn + 1 + rng.next_positive_int() % 16
  let acquire_ms = 1L + rng.next_uint64(limit=120_000UL).reinterpret_as_int64()
  let ts_ms = rng.next_uint64(limit=2_000_000_000_000UL).reinterpret_as_int64()
  let channel = if rng.next_positive_int() % 2 == 0 {
    Some(gen_pg_ident(size, rng))
  } else {
    None
  }
  {
    host: gen_pg_ident(size, rng) + ".local",
    port: 1 + rng.next_positive_int() % 65535,
    user: gen_pg_ident(size, rng),
    password: gen_pg_ident(size, rng),
    database: gen_pg_ident(size, rng),
    schema: gen_pg_ident(size, rng),
    prefix: gen_pg_ident(size, rng) + "_",
    channel,
    min_conn,
    max_conn,
    acquire_ms,
    clock_mode: rng.next_positive_int() % 3,
    ts_ms,
  }
}

///|
impl @quickcheck.Shrink for ArbPgConfigSample with fn shrink(_self) {
  [].iter()
}

///|
#derive(Debug)
priv struct ArbPgGapSample {
  xmin : UInt64
  xmax : UInt64
  from_pos : Int64
  gap_span : Int64
  observed_ms : Int64
  elapsed_ms : Int64
  stall_ms : Int64
  max_span : Int32
  events_processed : Int32
  status_kind : Int32
  lock_key : Int64
  handle_id : UInt64
  backend_pid : Int32
  sqlstate : String?
}

///|
impl @quickcheck.Arbitrary for ArbPgGapSample with fn arbitrary(_size, rng) {
  let raw_a = rng.next_uint64()
  let raw_b = rng.next_uint64()
  let a = if raw_a == 0UL { 1UL } else { raw_a }
  let b = if raw_b == 0UL { 1UL } else { raw_b }
  let (xmin, xmax) = if a <= b { (a, b) } else { (b, a) }
  let from_pos = 1L +
    rng.next_uint64(limit=9_007_199_254_740_999UL).reinterpret_as_int64()
  let gap_span = rng.next_uint64(limit=1000UL).reinterpret_as_int64()
  let observed_ms = rng
    .next_uint64(limit=2_000_000_000_000UL)
    .reinterpret_as_int64()
  let elapsed_ms = 1L + rng.next_uint64(limit=600_000UL).reinterpret_as_int64()
  let stall_ms = 1L + rng.next_uint64(limit=600_000UL).reinterpret_as_int64()
  let max_span = 1 + rng.next_positive_int() % 2000
  let events_processed = rng.next_positive_int() % 500
  let status_kind = rng.next_positive_int() % 5
  let lock_key = rng.next_uint64().reinterpret_as_int64()
  let handle_id = 1UL + rng.next_uint64(limit=10_000_000UL)
  let backend_pid = 1 + rng.next_positive_int() % 65535
  let sqlstate = if rng.next_positive_int() % 2 == 0 {
    Some(gen_sqlstate(rng))
  } else {
    None
  }
  {
    xmin,
    xmax,
    from_pos,
    gap_span,
    observed_ms,
    elapsed_ms,
    stall_ms,
    max_span,
    events_processed,
    status_kind,
    lock_key,
    handle_id,
    backend_pid,
    sqlstate,
  }
}

///|
impl @quickcheck.Shrink for ArbPgGapSample with fn shrink(_self) {
  [].iter()
}

///|
#derive(Debug)
priv struct ArbPgQuerySample {
  table_name : String
  col_name : String
  text_val : String
  int_val : Int32
  int64_val : Int64
  bool_val : Bool
  raw_bytes : Bytes
  double_mode : Int32
  include_jsonb_ops : Bool
  stmt_mode : Int32
}

///|
impl @quickcheck.Arbitrary for ArbPgQuerySample with fn arbitrary(size, rng) {
  {
    table_name: gen_pg_ident(size, rng),
    col_name: gen_pg_ident(size, rng),
    text_val: gen_pg_ident(size, rng),
    int_val: rng.next_int(),
    int64_val: rng.next_uint64().reinterpret_as_int64(),
    bool_val: rng.next_positive_int() % 2 == 0,
    raw_bytes: gen_bytes(size, rng),
    double_mode: rng.next_positive_int() % 4,
    include_jsonb_ops: rng.next_positive_int() % 2 == 0,
    stmt_mode: rng.next_positive_int() % 3,
  }
}

///|
impl @quickcheck.Shrink for ArbPgQuerySample with fn shrink(_self) {
  [].iter()
}

///|
fn db_value_canonical_eq(a : @moondb.Value, b : @moondb.Value) -> Bool {
  match (a, b) {
    (Double(x), Double(y)) => (x != x && y != y) || x == y
    (Array(xs), Array(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !db_value_canonical_eq(xs[i], ys[i]) {
          return false
        }
      }
      true
    }
    _ => a == b
  }
}

///|
test "law: PostgreSQL connection, pool, store config, and clock mode wire codecs round-trip" {
  @expect.for_all(
    (sample : ArbPgConfigSample) => {
      let conn = @sql.PgConnectionConfig(
        host=sample.host,
        port=sample.port,
        user=sample.user,
        password=sample.password,
        database=sample.database,
      )
      let decoded_conn = @pg_wire.decode_pg_connection_config(
        @pg_wire.encode_pg_connection_config(conn),
      )
      @expect.expect(decoded_conn == conn).to_equal(true)

      let pool = @sql.PoolConfig(
        min_connections=sample.min_conn,
        max_connections=sample.max_conn,
        acquire_timeout=@sql.DurationMillis(sample.acquire_ms),
      )
      @expect.expect(
        @pg_wire.decode_pool_config(@pg_wire.encode_pool_config(pool)),
      ).to_equal(pool)

      let ts = @eventing.Timestamp(sample.ts_ms)
      let clock_mode : @pg_wire.ClockModeDto = match sample.clock_mode {
        0 => System
        1 => Fixed(ts)
        _ => Custom(ts)
      }
      @expect.expect(
        @pg_wire.decode_clock_mode_dto(
          @pg_wire.encode_clock_mode_dto(clock_mode),
        ),
      ).to_equal(clock_mode)

      let notify_channel : @sql.PgChannelName? = match sample.channel {
        Some(ch) => Some(@sql.PgChannelName(ch))
        None => None
      }
      let store_dto : @pg_wire.PgStoreConfigDto = {
        clock_mode,
        schema: @sql.PgSchemaName(sample.schema),
        table_prefix: @sql.TablePrefix(sample.prefix),
        notify_channel,
        pool,
      }
      @expect.expect(
        @pg_wire.decode_pg_store_config_dto(
          @pg_wire.encode_pg_store_config_dto(store_dto),
        ),
      ).to_equal(store_dto)
    },
    count=80,
    max_size=24,
    seed=2026121001UL,
  )
}

///|
test "law: PostgreSQL snapshot, gap, notification, lease, and root DTO codecs round-trip" {
  @expect.for_all(
    (sample : ArbPgGapSample) => {
      let xmin = @sql.PgXid8(sample.xmin)
      let xmax = @sql.PgXid8(sample.xmax)
      let snap = @sql.PgTxSnapshot(xmin~, xmax~)
      @expect.expect(
        @pg_wire.decode_pg_tx_snapshot(@pg_wire.encode_pg_tx_snapshot(snap)),
      ).to_equal(snap)

      let policy = @sql.GapPolicy(
        stall_warning_threshold=@sql.DurationMillis(sample.stall_ms),
        max_gap_span=@eventing.BatchSize(sample.max_span),
      )
      @expect.expect(
        @pg_wire.decode_gap_policy(@pg_wire.encode_gap_policy(policy)),
      ).to_equal(policy)

      let from_gp = @eventing.GlobalPosition(sample.from_pos)
      let through_gp = @eventing.GlobalPosition(
        sample.from_pos + sample.gap_span,
      )
      let pending = @sql.PendingGap(
        missing_from=from_gp,
        observed_at=@eventing.Timestamp(sample.observed_ms),
        observed_xmax=xmax,
      )
      @expect.expect(
        @pg_wire.decode_pending_gap(@pg_wire.encode_pending_gap(pending)),
      ).to_equal(pending)

      let skipped = @pg_wire.SkippedGapDto(from=from_gp, through=through_gp)
      let status : @pg_wire.CatchUpStatusDto = match sample.status_kind {
        0 => CaughtUp
        1 => Delivered
        2 => AdvancedPastPermanentGap(skipped~)
        3 => HoldingGap(missing_from=from_gp, observed_xmax=xmax)
        _ =>
          WaitingForActiveWriters(
            missing_from=from_gp,
            elapsed_ms=@sql.DurationMillis(sample.elapsed_ms),
          )
      }
      @expect.expect(
        @pg_wire.decode_catch_up_status_dto(
          @pg_wire.encode_catch_up_status_dto(status),
        ),
      ).to_equal(status)

      let summary : @pg_wire.GapCatchUpSummaryDto = {
        events_processed: sample.events_processed,
        last_position: Some(through_gp),
        status,
      }
      @expect.expect(
        @pg_wire.decode_gap_catch_up_summary_dto(
          @pg_wire.encode_gap_catch_up_summary_dto(summary),
        ),
      ).to_equal(summary)

      let lock_key = @sql.AdvisoryLockKey(sample.lock_key)
      let lease : @pg_wire.LeaseAcquisitionDto = if sample.status_kind % 2 == 0 {
        Acquired(
          handle_id=sample.handle_id,
          backend_pid=sample.backend_pid,
          lock_key~,
        )
      } else {
        AlreadyHeld
      }
      @expect.expect(
        @pg_wire.decode_lease_acquisition_dto(
          @pg_wire.encode_lease_acquisition_dto(lease),
        ),
      ).to_equal(lease)

      let notif = @sql.EventNotification(
        stream_id=@eventing.StreamId("stream-\{sample.backend_pid}"),
        stream_type=Some(@eventing.StreamType("order")),
        last_global_position=from_gp,
        event_count=@eventing.BatchSize(1 + sample.events_processed % 100),
      )
      let poll_res : @pg_wire.NotificationPollResultDto = match
        sample.status_kind % 3 {
        0 => Received(notif)
        1 => TimedOut
        _ => Closed
      }
      @expect.expect(
        @pg_wire.decode_notification_poll_result_dto(
          @pg_wire.encode_notification_poll_result_dto(poll_res),
        ),
      ).to_equal(poll_res)

      let ss : @sql.SqlState? = match sample.sqlstate {
        Some(s) => Some(@sql.SqlState(s))
        None => None
      }
      let coord_err : @pg_wire.PgCoordinatorErrorDto = match
        sample.status_kind % 4 {
        0 => ConnectionError(reason="refused")
        1 => ServerError(sqlstate=ss, reason="srv")
        2 => ProtocolError(reason="proto")
        _ => LeaseAlreadyReleased(lock_key~)
      }
      @expect.expect(
        @pg_wire.decode_pg_coordinator_error_dto(
          @pg_wire.encode_pg_coordinator_error_dto(coord_err),
        ),
      ).to_equal(coord_err)
    },
    count=80,
    max_size=24,
    seed=2026121002UL,
  )
}

///|
test "law: PgParam, PgSql, PgQuery, PgStatementDto, and @moondb Row/ExecResult round-trip" {
  @expect.for_all(
    (sample : ArbPgQuerySample) => {
      let dbl : Double = match sample.double_mode {
        0 => 3.5
        1 => @double.not_a_number
        2 => @double.infinity
        _ => @double.neg_infinity
      }
      let params : ReadOnlyArray[@sql.PgParam] = [
        @sql.PgParam::Null,
        @sql.PgParam::Bool(sample.bool_val),
        @sql.PgParam::Int(sample.int_val),
        @sql.PgParam::Int64(sample.int64_val),
        @sql.PgParam::Text(sample.text_val),
        @sql.PgParam::Bytes(sample.raw_bytes),
        @sql.PgParam::Json(@wire.obj([("k", Json::string(sample.text_val))])),
        @sql.PgParam::Array([@sql.PgParam::Int(1), @sql.PgParam::Null]),
      ]
      let mut q = @sql.PgQuery::from_sql(
        "SELECT * FROM \{sample.table_name} WHERE 'q?' = 'q?'",
      )
      if sample.include_jsonb_ops {
        q = q
          .sql(" AND \{sample.col_name} ? ")
          .param(@sql.PgParam::Text(sample.text_val))
          .sql(" AND \{sample.col_name} ?| ")
          .param(@sql.PgParam::Array([@sql.PgParam::Text("a")]))
          .sql(" AND raw_bin = ")
          .param(@sql.PgParam::Bytes(sample.raw_bytes))
      } else {
        q = q
          .sql(" AND \{sample.col_name} = ")
          .param(@sql.PgParam::Int64(sample.int64_val))
      }
      let q_blobs = @wire.BlobTable::new()
      let q_json = @pg_wire.encode_pg_query(q, q_blobs)
      @expect.expect(@pg_wire.decode_pg_query(q_json, q_blobs)).to_equal(q)

      let raw_sql = @sql.RawSql(
        "SELECT * FROM \{sample.table_name} WHERE meta ? $1 AND meta ?& $2",
      )
      let prepared = raw_sql.prepare()
      @expect.expect(@pg_wire.decode_pg_sql(@pg_wire.encode_pg_sql(prepared))).to_equal(
        prepared,
      )

      let stmt : @pg_wire.PgStatementDto = match sample.stmt_mode {
        0 => Query(q)
        1 => RawSql(sql=raw_sql, params~)
        _ => Prepared(sql=prepared, params~)
      }
      let st_blobs = @wire.BlobTable::new()
      let st_json = @pg_wire.encode_pg_statement_dto(stmt, st_blobs)
      @expect.expect(@pg_wire.decode_pg_statement_dto(st_json, st_blobs)).to_equal(
        stmt,
      )

      let row : @moondb.Row = {
        columns: ["c_null", "c_bool", "c_i32", "c_i64", "c_dbl", "c_blob"],
        values: [
          @moondb.Value::Null,
          @moondb.Value::Bool(sample.bool_val),
          @moondb.Value::Int(sample.int_val),
          @moondb.Value::Int64(sample.int64_val),
          @moondb.Value::Double(dbl),
          @moondb.Value::Blob(sample.raw_bytes),
        ],
      }
      let r_blobs = @wire.BlobTable::new()
      let r_json = @pg_wire.encode_db_row(row, r_blobs)
      let decoded_row = @pg_wire.decode_db_row(r_json, r_blobs)
      @expect.expect(decoded_row.columns).to_equal(row.columns)
      @expect.expect(decoded_row.values.length()).to_equal(row.values.length())
      for i in 0..<row.values.length() {
        assert_true(db_value_canonical_eq(decoded_row.values[i], row.values[i]))
      }

      let exec_res : @moondb.ExecResult = {
        rows_affected: sample.int64_val,
        last_insert_id: 0L,
      }
      let decoded_exec = @pg_wire.decode_exec_result(
        @pg_wire.encode_exec_result(exec_res),
      )
      @expect.expect(decoded_exec == exec_res).to_equal(true)
      @expect.expect(decoded_exec.rows_affected).to_equal(
        exec_res.rows_affected,
      )
      @expect.expect(decoded_exec.last_insert_id).to_equal(
        exec_res.last_insert_id,
      )
    },
    count=80,
    max_size=24,
    seed=2026121003UL,
  )
}

///|
test "golden vectors: every PostgreSQL and bridgeErr vector matches wire codecs across all four targets" {
  let parsed = @wire.parse_json(@wire.golden_vectors_json)
  let root = @wire.expect_object(parsed, context="vectors.json")
  let pg = @wire.expect_object(
    @wire.require_field(root, "postgres"),
    context="postgres",
  )
  let blobs = @wire.BlobTable::from_blobs([b"\xde\xad\xbe\xef"])

  // connectionConfig & poolConfig
  let conn_json = @wire.require_field(pg, "connectionConfig")
  assert_eq(
    @pg_wire.encode_pg_connection_config(
      @pg_wire.decode_pg_connection_config(conn_json),
    ),
    conn_json,
  )
  let pool_json = @wire.require_field(pg, "poolConfig")
  assert_eq(
    @pg_wire.encode_pool_config(@pg_wire.decode_pool_config(pool_json)),
    pool_json,
  )

  // clockModes & storeConfig
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "clockModes"),
      context="clockModes",
    ) {
    assert_eq(
      @pg_wire.encode_clock_mode_dto(@pg_wire.decode_clock_mode_dto(v)),
      v,
    )
  }
  let sc_json = @wire.require_field(pg, "storeConfig")
  assert_eq(
    @pg_wire.encode_pg_store_config_dto(
      @pg_wire.decode_pg_store_config_dto(sc_json),
    ),
    sc_json,
  )

  // txSnapshot, eventNotification, gapPolicy, pendingGap, skippedGap
  let snap_json = @wire.require_field(pg, "txSnapshot")
  assert_eq(
    @pg_wire.encode_pg_tx_snapshot(@pg_wire.decode_pg_tx_snapshot(snap_json)),
    snap_json,
  )
  let notif_json = @wire.require_field(pg, "eventNotification")
  assert_eq(
    @pg_wire.encode_event_notification(
      @pg_wire.decode_event_notification(notif_json),
    ),
    notif_json,
  )
  let gp_json = @wire.require_field(pg, "gapPolicy")
  assert_eq(
    @pg_wire.encode_gap_policy(@pg_wire.decode_gap_policy(gp_json)),
    gp_json,
  )
  let pgap_json = @wire.require_field(pg, "pendingGap")
  assert_eq(
    @pg_wire.encode_pending_gap(@pg_wire.decode_pending_gap(pgap_json)),
    pgap_json,
  )
  let sgap_json = @wire.require_field(pg, "skippedGap")
  assert_eq(
    @pg_wire.encode_skipped_gap_dto(@pg_wire.decode_skipped_gap_dto(sgap_json)),
    sgap_json,
  )

  // catchUpStatuses
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "catchUpStatuses"),
      context="catchUpStatuses",
    ) {
    assert_eq(
      @pg_wire.encode_catch_up_status_dto(
        @pg_wire.decode_catch_up_status_dto(v),
      ),
      v,
    )
  }

  // params
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "params"),
      context="params",
    ) {
    assert_eq(
      @pg_wire.encode_pg_param(
        @pg_wire.decode_pg_param(v, blobs),
        @wire.BlobTable::new(),
      ),
      v,
    )
  }

  // rawSql, pgSql, pgQuery, statements
  let raw_sql_json = @wire.require_field(pg, "rawSql")
  assert_eq(
    @pg_wire.encode_raw_sql(@pg_wire.decode_raw_sql(raw_sql_json)),
    raw_sql_json,
  )
  let pg_sql_json = @wire.require_field(pg, "pgSql")
  assert_eq(
    @pg_wire.encode_pg_sql(@pg_wire.decode_pg_sql(pg_sql_json)),
    pg_sql_json,
  )
  let q_json = @wire.require_field(pg, "pgQuery")
  assert_eq(
    @pg_wire.encode_pg_query(
      @pg_wire.decode_pg_query(q_json, blobs),
      @wire.BlobTable::new(),
    ),
    q_json,
  )
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "statements"),
      context="statements",
    ) {
    assert_eq(
      @pg_wire.encode_pg_statement_dto(
        @pg_wire.decode_pg_statement_dto(v, blobs),
        @wire.BlobTable::new(),
      ),
      v,
    )
  }

  // dbValues, dbRow, execResult
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "dbValues"),
      context="dbValues",
    ) {
    assert_eq(
      @pg_wire.encode_db_value(
        @pg_wire.decode_db_value(v, blobs),
        @wire.BlobTable::new(),
      ),
      v,
    )
  }
  let row_json = @wire.require_field(pg, "dbRow")
  assert_eq(
    @pg_wire.encode_db_row(
      @pg_wire.decode_db_row(row_json, blobs),
      @wire.BlobTable::new(),
    ),
    row_json,
  )
  let exec_json = @wire.require_field(pg, "execResult")
  assert_eq(
    @pg_wire.encode_exec_result(@pg_wire.decode_exec_result(exec_json)),
    exec_json,
  )

  // Root PostgreSQL DTOs
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "leaseAcquisitions"),
      context="leaseAcquisitions",
    ) {
    assert_eq(
      @pg_wire.encode_lease_acquisition_dto(
        @pg_wire.decode_lease_acquisition_dto(v),
      ),
      v,
    )
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "notificationPollResults"),
      context="notificationPollResults",
    ) {
    assert_eq(
      @pg_wire.encode_notification_poll_result_dto(
        @pg_wire.decode_notification_poll_result_dto(v),
      ),
      v,
    )
  }
  let summary_json = @wire.require_field(pg, "gapCatchUpSummary")
  assert_eq(
    @pg_wire.encode_gap_catch_up_summary_dto(
      @pg_wire.decode_gap_catch_up_summary_dto(summary_json),
    ),
    summary_json,
  )
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "coordinatorErrors"),
      context="coordinatorErrors",
    ) {
    assert_eq(
      @pg_wire.encode_pg_coordinator_error_dto(
        @pg_wire.decode_pg_coordinator_error_dto(v),
      ),
      v,
    )
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "listenerErrors"),
      context="listenerErrors",
    ) {
    assert_eq(
      @pg_wire.encode_pg_listener_error_dto(
        @pg_wire.decode_pg_listener_error_dto(v),
      ),
      v,
    )
  }

  // Domain error vectors produced by genuine @sql smart constructors
  let cfg_errs = @wire.expect_object(
    @wire.require_field(pg, "configErrors"),
    context="configErrors",
  )
  let empty_id_json : Json = try {
    ignore(@sql.PgSchemaName(""))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_config_error(err)
  }
  assert_eq(empty_id_json, @wire.require_field(cfg_errs, "emptyIdentifier"))

  let non_pos_dur_json : Json = try {
    ignore(@sql.DurationMillis(0L))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_config_error(err)
  }
  assert_eq(
    non_pos_dur_json,
    @wire.require_field(cfg_errs, "nonPositiveDuration"),
  )

  let min_gt_max_json : Json = try {
    ignore(@sql.PoolConfig(min_connections=5, max_connections=2))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_config_error(err)
  }
  assert_eq(
    min_gt_max_json,
    @wire.require_field(cfg_errs, "minExceedsMaxConnections"),
  )

  let conn_errs = @wire.expect_object(
    @wire.require_field(pg, "connectionConfigErrors"),
    context="connectionConfigErrors",
  )
  let empty_host_json : Json = try {
    ignore(@sql.PgConnectionConfig(host="", user="u", database="d"))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_connection_config_error(err)
  }
  assert_eq(empty_host_json, @wire.require_field(conn_errs, "emptyField"))

  let bad_port_json : Json = try {
    ignore(
      @sql.PgConnectionConfig(
        host="localhost",
        port=70000,
        user="u",
        database="d",
      ),
    )
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_connection_config_error(err)
  }
  assert_eq(bad_port_json, @wire.require_field(conn_errs, "invalidPort"))

  let snap_errs = @wire.expect_object(
    @wire.require_field(pg, "snapshotErrors"),
    context="snapshotErrors",
  )
  let zero_xid_json : Json = try {
    ignore(@sql.PgXid8(0UL))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_snapshot_error(err)
  }
  assert_eq(zero_xid_json, @wire.require_field(snap_errs, "zeroXid"))

  let xmin_gt_xmax_json : Json = try {
    ignore(@sql.PgTxSnapshot(xmin=@sql.PgXid8(10UL), xmax=@sql.PgXid8(5UL)))
    Json::null()
  } catch {
    err => @pg_wire.encode_pg_snapshot_error(err)
  }
  assert_eq(
    xmin_gt_xmax_json,
    @wire.require_field(snap_errs, "xminExceedsXmax"),
  )

  let ss_errs = @wire.expect_object(
    @wire.require_field(pg, "sqlStateErrors"),
    context="sqlStateErrors",
  )
  let ss_len_json : Json = try {
    ignore(@sql.SqlState("235"))
    Json::null()
  } catch {
    err => @pg_wire.encode_sql_state_error(err)
  }
  assert_eq(ss_len_json, @wire.require_field(ss_errs, "invalidLength"))

  let ss_char_json : Json = try {
    ignore(@sql.SqlState("2350!"))
    Json::null()
  } catch {
    err => @pg_wire.encode_sql_state_error(err)
  }
  assert_eq(ss_char_json, @wire.require_field(ss_errs, "invalidCharacter"))

  // bridgeErrors
  for
    _, v in @wire.expect_object(
      @wire.require_field(pg, "bridgeErrors"),
      context="bridgeErrors",
    ) {
    assert_eq(
      @pg_wire.encode_bridge_error_envelope(
        @pg_wire.decode_bridge_error_envelope(v),
      ),
      v,
    )
  }
}
