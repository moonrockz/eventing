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
