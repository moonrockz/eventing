///|
async test "native file-backed WAL database persists across close and reopen" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-reopen")
  defer @fs.rmdir(dir, recursive=true)
  let path = @sqlite.SqliteFilePath("\{dir}/bank.sqlite")
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
  let stream = @eventing.StreamId("account-42")
  let account_type = @eventing.StreamType("account")

  let db1 = @sqlite.SqliteDatabase::open(cfg)
  let store1 : &@eventing.EventStore = db1.event_store()
  ignore(
    store1.append(
      stream,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("evt-persist-1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 500 }),
        ),
      ],
      stream_type=Some(account_type),
    ),
  )
  db1.close()
  assert_true(db1.is_closed())

  let db2 = @sqlite.SqliteDatabase::open(cfg)
  defer db2.close()
  let store2 : &@eventing.EventStore = db2.event_store()
  assert_eq(
    store2.stream_version(stream),
    Some(@eventing.StreamVersion::first()),
  )
  let events = store2.read_stream(stream, options=@eventing.ReadStreamOptions())
  assert_eq(events.length(), 1)
  assert_eq(events[0].event_id(), @eventing.EventId("evt-persist-1"))
  assert_eq(events[0].stream_type(), Some(account_type))
  assert_eq(events[0].data(), @eventing.Payload::Json({ "balance": 500 }))
}

///|
async test "native file-backed open raises DriverError for nonexistent parent directory" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-missing-dir")
  defer @fs.rmdir(dir, recursive=true)
  let bad_path = @sqlite.SqliteFilePath("\{dir}/does-not-exist/bank.sqlite")
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let open_err : @sqlite.SqliteOpenError? = try {
    ignore(
      @sqlite.SqliteDatabase::open(
        @sqlite.SqliteConfig::file(bad_path, clock=clock.clock()),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  match open_err {
    Some(DriverError(reason~)) => assert_true(!reason.is_empty())
    _ => fail("expected DriverError for nonexistent parent directory")
  }
}

///|
async test "native file-backed WAL preserves pagination, category filtering, idempotent retry, and monotonic positions across reopen" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-store-reopen")
  defer @fs.rmdir(dir, recursive=true)
  let path = @sqlite.SqliteFilePath("\{dir}/events.sqlite")
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(100_000L))
  let cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
  let acc = @eventing.StreamId("account-42")
  let ord = @eventing.StreamId("order-7")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")
  let bin_ct = @eventing.ContentType("application/octet-stream")
  let meta = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(@eventing.CorrelationId("corr-wal")))
    .with_causation_id(Some(@eventing.CausationId("caus-wal")))
    .with_custom("source", "wal-test")

  let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("wal-a1"),
      event_type=@eventing.EventType("account.opened.v1"),
      payload=@eventing.Payload::Json({ "balance": 500 }),
      metadata=meta,
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("wal-a2"),
      event_type=@eventing.EventType("account.attachment.v1"),
      schema_version=@eventing.SchemaVersion(2),
      payload=@eventing.Payload::Binary(
        Bytes::from_array([b'\x00', b'\x2A', b'\xFF']),
        content_type=bin_ct,
      ),
    ),
  ]

  let db1 = @sqlite.SqliteDatabase::open(cfg)
  let store1 : &@eventing.EventStore = db1.event_store()
  let res1 = store1.append(
    acc,
    NoStream,
    batch1,
    stream_type=Some(account_type),
  )
  ignore(
    store1.append(
      ord,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("wal-o1"),
          event_type=@eventing.EventType("order.placed.v1"),
          payload=@eventing.Payload::Json({ "total": 99 }),
        ),
      ],
      stream_type=Some(order_type),
    ),
  )
  clock.advance(1_000L)
  let res_acc3 = store1.append(
    acc,
    Exact(@eventing.StreamVersion(2L)),
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("wal-a3"),
        event_type=@eventing.EventType("account.deposited.v1"),
        payload=@eventing.Payload::Json({ "amount": 50 }),
      ),
    ],
    stream_type=None,
  )
  let pos_before_close = res_acc3.last_global_position().unwrap()
  db1.close()

  // Reopen WAL database with a later clock and verify all read/retry/uniqueness guarantees survive.
  let clock2 = @testing.FakeClock(initial=@eventing.Timestamp(200_000L))
  let db2 = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::file(path, clock=clock2.clock()),
  )
  defer db2.close()
  let store2 : &@eventing.EventStore = db2.event_store()

  assert_eq(store2.stream_version(acc), Some(@eventing.StreamVersion(3L)))
  assert_eq(store2.stream_version(ord), Some(@eventing.StreamVersion::first()))

  // Backward read + pagination across reopen.
  let back = store2.read_stream(
    acc,
    options=@eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(3L),
      direction=Backward,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(back.map(e => e.event_id().as_string()), ["wal-a3", "wal-a2"])
  assert_eq(
    back[1].data(),
    @eventing.Payload::Binary(
      Bytes::from_array([b'\x00', b'\x2A', b'\xFF']),
      content_type=bin_ct,
    ),
  )

  // StreamType-filtered read_all across reopen.
  let acc_only = store2.read_all(
    options=@eventing.ReadAllOptions(stream_type=account_type),
  )
  assert_eq(acc_only.map(e => e.event_id().as_string()), [
    "wal-a1", "wal-a2", "wal-a3",
  ])
  assert_eq(acc_only[0].metadata(), meta)

  // Idempotent retry of batch1 AFTER close & reopen returns identical original AppendResult.
  let retry_after_reopen = store2.append(
    acc,
    NoStream,
    batch1,
    stream_type=Some(account_type),
  )
  assert_eq(retry_after_reopen, res1)
  assert_eq(store2.stream_version(acc), Some(@eventing.StreamVersion(3L)))

  // Duplicate EventId enforcement survives reopen.
  let dup_evt = @eventing.ProposedEvent(
    event_id=@eventing.EventId("wal-a1"),
    event_type=@eventing.EventType("order.paid.v1"),
    payload=@eventing.Payload::Json({ "ok": true }),
  )
  let dup_after_reopen : @eventing.EventStoreError? = try {
    ignore(
      store2.append(
        ord,
        Exact(@eventing.StreamVersion::first()),
        [dup_evt],
        stream_type=Some(order_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    dup_after_reopen,
    Some(
      @eventing.EventStoreError::DuplicateEventId(
        stream_id=ord,
        event_id=@eventing.EventId("wal-a1"),
      ),
    ),
  )

  // Appending after reopen continues strictly monotonic GlobalPosition.
  let res_after = store2.append(
    ord,
    Exact(@eventing.StreamVersion::first()),
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("wal-o2"),
        event_type=@eventing.EventType("order.paid.v1"),
        payload=@eventing.Payload::Json({ "paid": true }),
      ),
    ],
    stream_type=None,
  )
  assert_true(res_after.last_global_position().unwrap() > pos_before_close)
}

///|
async test "native file-backed WAL coordinates optimistic concurrency across two separate connections" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-multi-conn")
  defer @fs.rmdir(dir, recursive=true)
  let path = @sqlite.SqliteFilePath("\{dir}/shared.sqlite")
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(300_000L))
  let cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
  let stream = @eventing.StreamId("account-shared")
  let account_type = @eventing.StreamType("account")

  let db1 = @sqlite.SqliteDatabase::open(cfg)
  defer db1.close()
  let db2 = @sqlite.SqliteDatabase::open(cfg)
  defer db2.close()
  let store1 : &@eventing.EventStore = db1.event_store()
  let store2 : &@eventing.EventStore = db2.event_store()

  // Connection 1 creates version 1.
  ignore(
    store1.append(
      stream,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("conn1-e1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 100 }),
        ),
      ],
      stream_type=Some(account_type),
    ),
  )

  // Connection 2 sees version 1 and gets ConcurrencyConflict on stale NoStream.
  assert_eq(
    store2.stream_version(stream),
    Some(@eventing.StreamVersion::first()),
  )
  let stale_conn2_evt = @eventing.ProposedEvent(
    event_id=@eventing.EventId("conn2-stale"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 200 }),
  )
  let conflict : @eventing.EventStoreError? = try {
    ignore(
      store2.append(
        stream,
        NoStream,
        [stale_conn2_evt],
        stream_type=Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    conflict,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream,
        expected=NoStream,
        actual=Some(@eventing.StreamVersion::first()),
      ),
    ),
  )

  // Connection 2 retries with Exact(1) and succeeds; Connection 1 observes both events.
  ignore(
    store2.append(
      stream,
      Exact(@eventing.StreamVersion::first()),
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("conn2-e2"),
          event_type=@eventing.EventType("account.deposited.v1"),
          payload=@eventing.Payload::Json({ "amount": 50 }),
        ),
      ],
      stream_type=None,
    ),
  )
  let visible = store1.read_stream(
    stream,
    options=@eventing.ReadStreamOptions(),
  )
  assert_eq(visible.map(e => e.event_id().as_string()), ["conn1-e1", "conn2-e2"])
}

///|
async test "native file-backed WAL persists checkpoints, JSON and binary snapshots, and inline projections across reopen" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-stores-inline-wal")
  defer @fs.rmdir(dir, recursive=true)
  let path = @sqlite.SqliteFilePath("\{dir}/bank.sqlite")
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(400_000L))
  let cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
  let stream = @eventing.StreamId("account-42")
  let account_type = @eventing.StreamType("account")
  let proj_a = @eventing.ProjectionName("balances-catch-up")
  let proj_missing = @eventing.ProjectionName("unknown-proj")
  let bin_ct = @eventing.ContentType("application/octet-stream")

  let db1 = @sqlite.SqliteDatabase::open(cfg)
  ignore(
    db1.execute(
      "CREATE TABLE IF NOT EXISTS account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
      [],
    ),
  )
  let mut fail_hook = false
  let balance_hook = @sqlite.inline_projection((tx, events) => {
    for event in events {
      let amount : Int64 = match event.data() {
        @eventing.Payload::Json(Object(fields)) =>
          match fields.get("amount") {
            Some(Number(n, ..)) => n.to_int64()
            _ => 0L
          }
        _ => 0L
      }
      ignore(
        tx.execute(
          "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?) ON CONFLICT(stream_id) DO UPDATE SET balance = account_balances.balance + excluded.balance",
          [
            @moondb.Value::Text(event.stream_id().as_string()),
            @moondb.Value::Int64(amount),
          ],
        ),
      )
    }
    if fail_hook {
      raise @eventing.EventStoreError::StorageError(
        reason="simulated wal inline rollback",
      )
    }
  })

  let store1 : &@eventing.EventStore = db1.event_store(inline_projections=[
    balance_hook,
  ])
  let checkpoints1 : &@eventing.CheckpointStore = db1.checkpoint_store()
  let snapshots1 : &@eventing.SnapshotStore = db1.snapshot_store()

  // Append committed batch updating account_balances inline to 500.
  let res1 = store1.append(
    stream,
    NoStream,
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("wal-in-1"),
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "amount": 500 }),
      ),
    ],
    stream_type=Some(account_type),
  )
  assert_eq(
    res1.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )

  // Failed inline projection rolls back atomically on WAL file.
  fail_hook = true
  let rb_evt = @eventing.ProposedEvent(
    event_id=@eventing.EventId("wal-in-rb"),
    event_type=@eventing.EventType("account.deposited.v1"),
    payload=@eventing.Payload::Json({ "amount": 999 }),
  )
  let rb_err : @eventing.EventStoreError? = try {
    ignore(
      store1.append(
        stream,
        Exact(@eventing.StreamVersion::first()),
        [rb_evt],
        stream_type=None,
      ),
    )
    None
  } catch {
    e => Some(e)
  }
  assert_true(rb_err is Some(@eventing.EventStoreError::StorageError(_)))

  // Save checkpoint (insert + overwrite upsert).
  checkpoints1.save(proj_a, @eventing.GlobalPosition(5L))
  clock.advance(1_000L)
  checkpoints1.save(proj_a, @eventing.GlobalPosition(12L))

  // Save JSON snapshot, then overwrite with Binary snapshot.
  let snap_json = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion(10L),
    schema_version=@eventing.SchemaVersion::first(),
    payload=@eventing.Payload::Json({ "balance": 500 }),
    recorded_at=@eventing.Timestamp(400_000L),
  )
  snapshots1.save(snap_json)
  let snap_bin = @eventing.Snapshot(
    stream_id=stream,
    stream_version=@eventing.StreamVersion(20L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Binary(
      Bytes::from_array([b'\x00', b'\x55', b'\xFF']),
      content_type=bin_ct,
    ),
    recorded_at=@eventing.Timestamp(401_000L),
  )
  snapshots1.save(snap_bin)
  db1.close()

  // Reopen WAL database and verify every durable artifact survived cleanly.
  let db2 = @sqlite.SqliteDatabase::open(cfg)
  defer db2.close()
  let store2 : &@eventing.EventStore = db2.event_store()
  let checkpoints2 : &@eventing.CheckpointStore = db2.checkpoint_store()
  let snapshots2 : &@eventing.SnapshotStore = db2.snapshot_store()

  assert_eq(
    store2.stream_version(stream),
    Some(@eventing.StreamVersion::first()),
  )
  let bal_row = db2
    .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-42"),
    ])
    .unwrap()
  assert_eq(bal_row.int64(0), 500L)

  assert_eq(checkpoints2.load(proj_a), Some(@eventing.GlobalPosition(12L)))
  assert_eq(checkpoints2.load(proj_missing), None)
  assert_eq(snapshots2.load(stream), Some(snap_bin))
  assert_eq(snapshots2.load(@eventing.StreamId("account-absent")), None)
}
