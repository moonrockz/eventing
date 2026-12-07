///|
async fn load_checkpoint(
  store : &@eventing.CheckpointStore,
  name : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  store.load(name)
}

///|
async fn save_checkpoint(
  store : &@eventing.CheckpointStore,
  name : @eventing.ProjectionName,
  pos : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  store.save(name, pos)
}

///|
async fn load_snapshot(
  store : &@eventing.SnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  store.load(stream_id)
}

///|
async fn save_snapshot(
  store : &@eventing.SnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  store.save(snapshot)
}

///|
async test "SqliteCheckpointStore handles absent keys, upsert overwrites, isolation, and post-close errors" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  let checkpoints = db.checkpoint_store()
  let proj_a = @eventing.ProjectionName("account-balances")
  let proj_b = @eventing.ProjectionName("audit-feed")

  assert_eq(load_checkpoint(checkpoints, proj_a), None)
  assert_eq(load_checkpoint(checkpoints, proj_b), None)

  save_checkpoint(checkpoints, proj_a, @eventing.GlobalPosition(5L))
  assert_eq(
    load_checkpoint(checkpoints, proj_a),
    Some(@eventing.GlobalPosition(5L)),
  )
  assert_eq(load_checkpoint(checkpoints, proj_b), None)

  clock.advance(2_500L)
  save_checkpoint(checkpoints, proj_a, @eventing.GlobalPosition(12L))
  save_checkpoint(checkpoints, proj_b, @eventing.GlobalPosition(3L))
  assert_eq(
    load_checkpoint(checkpoints, proj_a),
    Some(@eventing.GlobalPosition(12L)),
  )
  assert_eq(
    load_checkpoint(checkpoints, proj_b),
    Some(@eventing.GlobalPosition(3L)),
  )

  // Overwriting to an earlier position (e.g. rebuild/rewind) succeeds cleanly.
  save_checkpoint(checkpoints, proj_a, @eventing.GlobalPosition(1L))
  assert_eq(
    load_checkpoint(checkpoints, proj_a),
    Some(@eventing.GlobalPosition(1L)),
  )

  db.close()

  let load_after_close = try {
    ignore(load_checkpoint(checkpoints, proj_a))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(load_after_close)

  let save_after_close = try {
    save_checkpoint(checkpoints, proj_a, @eventing.GlobalPosition(20L))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(save_after_close)
}

///|
async test "SqliteSnapshotStore handles absent keys, JSON and binary upserts, isolation, and post-close errors" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  let snapshots = db.snapshot_store()
  let stream_a = @eventing.StreamId("account-42")
  let stream_b = @eventing.StreamId("account-99")

  assert_eq(load_snapshot(snapshots, stream_a), None)
  assert_eq(load_snapshot(snapshots, stream_b), None)

  // Save a JSON snapshot on stream_a and verify stream_b stays absent.
  let snap_json = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(10L),
    schema_version=@eventing.SchemaVersion::first(),
    payload=@eventing.Payload::Json({
      "status": "open",
      "balance": 500,
      "tags": ["vip"],
    }),
    recorded_at=@eventing.Timestamp(20_000L),
  )
  save_snapshot(snapshots, snap_json)
  assert_eq(load_snapshot(snapshots, stream_a), Some(snap_json))
  assert_eq(load_snapshot(snapshots, stream_b), None)

  // Overwrite stream_a with a Binary snapshot containing NUL and high bytes.
  let bin_ct = @eventing.ContentType("application/octet-stream")
  let snap_bin = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(20L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Binary(
      Bytes::from_array([b'\x00', b'\x2A', b'\x7F', b'\xFF']),
      content_type=bin_ct,
    ),
    recorded_at=@eventing.Timestamp(25_000L),
  )
  save_snapshot(snapshots, snap_bin)
  assert_eq(load_snapshot(snapshots, stream_a), Some(snap_bin))

  // Empty Binary payload and JSON-over-Binary overwrite also satisfy STRICT CHECK constraints.
  let snap_empty_bin = @eventing.Snapshot(
    stream_id=stream_b,
    stream_version=@eventing.StreamVersion::first(),
    schema_version=@eventing.SchemaVersion::first(),
    payload=@eventing.Payload::Binary(
      Bytes::from_array([]),
      content_type=bin_ct,
    ),
    recorded_at=@eventing.Timestamp(26_000L),
  )
  save_snapshot(snapshots, snap_empty_bin)
  assert_eq(load_snapshot(snapshots, stream_b), Some(snap_empty_bin))

  let snap_json_v3 = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(25L),
    schema_version=@eventing.SchemaVersion(3),
    payload=@eventing.Payload::Json({ "balance": 750 }),
    recorded_at=@eventing.Timestamp(30_000L),
  )
  save_snapshot(snapshots, snap_json_v3)
  assert_eq(load_snapshot(snapshots, stream_a), Some(snap_json_v3))
  assert_eq(load_snapshot(snapshots, stream_b), Some(snap_empty_bin))

  db.close()

  let load_after_close = try {
    ignore(load_snapshot(snapshots, stream_a))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(load_after_close)

  let save_after_close = try {
    save_snapshot(snapshots, snap_json_v3)
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(save_after_close)
}

///|
async test "SqliteDatabase SQL helpers execute parameterized DDL/DML/queries and enforce closed state" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(30_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  ignore(
    db.execute(
      "CREATE TABLE IF NOT EXISTS account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
      [],
    ),
  )
  let inserted = db.execute(
    "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?)",
    [@moondb.Value::Text("account-42"), @moondb.Value::Int64(500L)],
  )
  assert_eq(inserted, 1L)
  let inserted2 = db.execute(
    "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?)",
    [@moondb.Value::Text("account-43"), @moondb.Value::Int64(250L)],
  )
  assert_eq(inserted2, 1L)

  let all_rows = db.query(
    "SELECT stream_id, balance FROM account_balances ORDER BY stream_id ASC",
    [],
  )
  assert_eq(all_rows.length(), 2)
  assert_eq(all_rows[0].text(0), "account-42")
  assert_eq(all_rows[0].int64(1), 500L)
  assert_eq(all_rows[1].text(0), "account-43")
  assert_eq(all_rows[1].int64(1), 250L)

  let found = db.query_one(
    "SELECT balance FROM account_balances WHERE stream_id = ?",
    [@moondb.Value::Text("account-42")],
  )
  guard found is Some(row) else { fail("expected row for account-42") }
  assert_eq(row.int64(0), 500L)

  let missing = db.query_one(
    "SELECT balance FROM account_balances WHERE stream_id = ?",
    [@moondb.Value::Text("account-missing")],
  )
  assert_eq(missing, None)

  // Invalid SQL raises typed EventStoreError::StorageError.
  let sql_err = try {
    ignore(db.execute("INSERT INTO nonexistent_table VALUES (1)", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(sql_err)

  db.close()

  let exec_closed = try {
    ignore(db.execute("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(exec_closed)

  let query_closed = try {
    ignore(db.query("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(query_closed)

  let query_one_closed = try {
    ignore(db.query_one("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(query_one_closed)
}

///|
/// Custom struct implementing the open `SqliteInlineProjection` trait for testing trait openness.
priv struct BalanceInlineProjection {
  invocations : Array[Int32]
}

///|
impl @sqlite.SqliteInlineProjection for BalanceInlineProjection with fn apply(
  self,
  tx,
  events,
) {
  self.invocations.push(events.length())
  for event in events {
    let delta : Int64 = match event.data() {
      @eventing.Payload::Json(Object(fields)) =>
        match fields.get("amount") {
          Some(Number(n, ..)) => n.to_int64()
          _ => 0L
        }
      _ => 0L
    }
    ignore(
      tx.execute(
        "INSERT INTO account_balances (stream_id, balance, last_version, last_global_pos, updated_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(stream_id) DO UPDATE SET balance = account_balances.balance + excluded.balance, last_version = excluded.last_version, last_global_pos = excluded.last_global_pos, updated_at = excluded.updated_at",
        [
          @moondb.Value::Text(event.stream_id().as_string()),
          @moondb.Value::Int64(delta),
          @moondb.Value::Int64(event.stream_version().to_int64()),
          @moondb.Value::Int64(event.global_position().to_int64()),
          @moondb.Value::Int64(event.recorded_at().epoch_millis()),
        ],
      ),
    )
  }
}

///|
async test "inline projections run in registration order, observe prior hook writes, and commit atomically" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(40_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  ignore(
    db.execute(
      "CREATE TABLE account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL, last_version INTEGER NOT NULL, last_global_pos INTEGER NOT NULL, updated_at INTEGER NOT NULL) STRICT",
      [],
    ),
  )
  ignore(
    db.execute(
      "CREATE TABLE balance_audit (global_position INTEGER PRIMARY KEY, stream_id TEXT NOT NULL, observed_balance INTEGER NOT NULL) STRICT",
      [],
    ),
  )

  let hook_order : Array[String] = []
  let balance_invocations : Array[Int32] = []
  let balance_hook = BalanceInlineProjection::{
    invocations: balance_invocations,
  }
  let audit_hook = @sqlite.inline_projection((tx, events) => {
    hook_order.push("audit")
    for event in events {
      // Hook B must observe Hook A's uncommitted balance update inside the same transaction.
      let row = tx.query_one(
        "SELECT balance FROM account_balances WHERE stream_id = ?",
        [@moondb.Value::Text(event.stream_id().as_string())],
      )
      guard row is Some(r) else {
        raise @eventing.EventStoreError::StorageError(
          reason="expected hook A write to be visible to hook B",
        )
      }
      let observed = r.int64(0) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.to_string())
      }
      ignore(
        tx.execute(
          "INSERT INTO balance_audit (global_position, stream_id, observed_balance) VALUES (?, ?, ?)",
          [
            @moondb.Value::Int64(event.global_position().to_int64()),
            @moondb.Value::Text(event.stream_id().as_string()),
            @moondb.Value::Int64(observed),
          ],
        ),
      )
    }
  })
  let order_recorder = @sqlite.SqliteInlineProjectionFn((_tx, _events) => {
    hook_order.push("first")
  })

  // Verify immutable builder leaves base store without hooks.
  let base_store = db.event_store()
  let with_first = base_store.with_inline_projection(order_recorder)
  let full_store = with_first
    .with_inline_projection(balance_hook)
    .with_inline_projection(audit_hook)

  let stream = @eventing.StreamId("account-42")
  let other_stream = @eventing.StreamId("account-plain")

  // Appending through base_store invokes zero hooks.
  ignore(
    append_events(
      base_store,
      other_stream,
      NoStream,
      [make_json_event("plain-1", "account.opened.v1", 99)],
      None,
    ),
  )
  assert_eq(hook_order.length(), 0)
  assert_eq(balance_invocations.length(), 0)

  // Appending through full_store executes order_recorder -> balance_hook -> audit_hook_strict.
  let res = append_events(
    full_store,
    stream,
    NoStream,
    [
      make_json_event("inline-1", "account.opened.v1", 300),
      make_json_event("inline-2", "account.deposited.v1", 200),
    ],
    Some(@eventing.StreamType("account")),
  )
  assert_eq(hook_order, ["first", "audit"])
  assert_eq(balance_invocations, [2])
  assert_eq(res.next_expected_version(), Some(@eventing.StreamVersion(2L)))

  let bal_row = db
    .query_one(
      "SELECT balance, last_version, last_global_pos, updated_at FROM account_balances WHERE stream_id = ?",
      [@moondb.Value::Text("account-42")],
    )
    .unwrap()
  assert_eq(bal_row.int64(0), 500L)
  assert_eq(bal_row.int64(1), 2L)
  assert_eq(bal_row.int64(2), res.last_global_position().unwrap().to_int64())
  assert_eq(bal_row.int64(3), 40_000L)

  let audit_rows = db.query(
    "SELECT global_position, observed_balance FROM balance_audit ORDER BY global_position ASC",
    [],
  )
  assert_eq(audit_rows.length(), 2)
  assert_eq(audit_rows[0].int64(1), 500L)
  assert_eq(audit_rows[1].int64(1), 500L)
}

///|
async test "failing inline projection hook rolls back appended events and prior hook writes atomically" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(50_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  ignore(
    db.execute(
      "CREATE TABLE account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL, last_version INTEGER NOT NULL, last_global_pos INTEGER NOT NULL, updated_at INTEGER NOT NULL) STRICT",
      [],
    ),
  )

  let mut fail_explicit = true
  let mut fail_sql = false
  let balance_hook = BalanceInlineProjection::{ invocations: [], }
  let failing_hook = @sqlite.inline_projection((tx, _events) => {
    if fail_explicit {
      raise @eventing.EventStoreError::StorageError(
        reason="inline projection hook 2 failed",
      )
    }
    if fail_sql {
      // Trigger a real SQLite STRICT type error inside hook 2.
      ignore(
        tx.execute(
          "INSERT INTO account_balances (stream_id, balance, last_version, last_global_pos, updated_at) VALUES (?, ?, ?, ?, ?)",
          [
            @moondb.Value::Text("bad-row"),
            @moondb.Value::Text("not-an-integer"),
            @moondb.Value::Int64(1L),
            @moondb.Value::Int64(1L),
            @moondb.Value::Int64(0L),
          ],
        ),
      )
    }
  })

  let store = db.event_store(inline_projections=[balance_hook, failing_hook])
  let seed_stream = @eventing.StreamId("account-seed")
  let stream = @eventing.StreamId("account-rollback")

  // Commit a seed event before injecting faults so we can verify monotonic GlobalPosition after rollbacks.
  fail_explicit = false
  let seed_res = append_events(
    store,
    seed_stream,
    NoStream,
    [make_json_event("rb-seed", "account.opened.v1", 100)],
    None,
  )
  let seed_pos = seed_res.last_global_position().unwrap()
  fail_explicit = true

  // 1. Explicit StorageError from hook 2 rolls back events and hook 1's write.
  let rb_evt1 = make_json_event("rb-1", "account.opened.v1", 500)
  let err1 : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream, NoStream, [rb_evt1], None))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(
    err1,
    Some(
      @eventing.EventStoreError::StorageError(
        reason="inline projection hook 2 failed",
      ),
    ),
  )
  assert_eq(get_stream_version(store, stream), None)
  assert_eq(
    db.query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-rollback"),
    ]),
    None,
  )

  // 2. SQL error inside hook 2 also rolls back events and hook 1's write.
  fail_explicit = false
  fail_sql = true
  let rb_evt2 = make_json_event("rb-2", "account.opened.v1", 500)
  let err2 : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream, NoStream, [rb_evt2], None))
    None
  } catch {
    e => Some(e)
  }
  assert_true(err2 is Some(@eventing.EventStoreError::StorageError(_)))
  assert_eq(get_stream_version(store, stream), None)
  assert_eq(
    db.query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-rollback"),
    ]),
    None,
  )

  // 3. Clearing the fault allows subsequent append to commit cleanly with monotonic GlobalPosition.
  fail_sql = false
  let committed = append_events(
    store,
    stream,
    NoStream,
    [make_json_event("rb-1", "account.opened.v1", 500)],
    None,
  )
  assert_eq(
    committed.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  assert_true(committed.last_global_position().unwrap() > seed_pos)
  let bal_row = db
    .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-rollback"),
    ])
    .unwrap()
  assert_eq(bal_row.int64(0), 500L)
}

///|
async test "inline projections skip empty batches, conflicts, duplicates, and idempotent retries" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(60_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  ignore(
    db.execute(
      "CREATE TABLE account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL, last_version INTEGER NOT NULL, last_global_pos INTEGER NOT NULL, updated_at INTEGER NOT NULL) STRICT",
      [],
    ),
  )

  let invocations : Array[Int32] = []
  let store = db.event_store(inline_projections=[
    BalanceInlineProjection::{ invocations, },
  ])
  let stream = @eventing.StreamId("account-once")
  let stream_b = @eventing.StreamId("account-other")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")

  // 1. Empty batch on absent stream: 0 hook calls.
  ignore(append_events(store, stream, NoStream, [], Some(account_type)))
  assert_eq(invocations.length(), 0)

  // 2. Intra-batch duplicate EventId: 0 hook calls.
  ignore(
    try {
      ignore(
        append_events(
          store,
          stream,
          NoStream,
          [
            make_json_event("dup-1", "account.opened.v1", 100),
            make_json_event("dup-1", "account.deposited.v1", 50),
          ],
          Some(account_type),
        ),
      )
      ()
    } catch {
      @eventing.EventStoreError::DuplicateEventId(..) => ()
      err => fail("unexpected error: \{err}")
    },
  )
  assert_eq(invocations.length(), 0)

  // 3. Initial valid commit of [e1, e2] (balance = 500): 1 hook call.
  let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("once-1", "account.opened.v1", 300),
    make_json_event("once-2", "account.deposited.v1", 200),
  ]
  let res1 = append_events(store, stream, NoStream, batch1, Some(account_type))
  assert_eq(invocations, [2])

  // 4. Idempotent retry at NoStream returns res1 and MUST NOT invoke hook again.
  let retry1 = append_events(
    store,
    stream,
    NoStream,
    batch1,
    Some(account_type),
  )
  assert_eq(retry1, res1)
  assert_eq(invocations, [2])
  let bal_after_retry = db
    .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-once"),
    ])
    .unwrap()
    .int64(0)
  assert_eq(bal_after_retry, 500L)

  // 5. Empty batch on existing stream: 0 additional hook calls.
  ignore(
    append_events(store, stream, Exact(@eventing.StreamVersion(2L)), [], None),
  )
  assert_eq(invocations, [2])

  // 6. ConcurrencyConflict: 0 additional hook calls.
  ignore(
    try {
      ignore(
        append_events(
          store,
          stream,
          Exact(@eventing.StreamVersion::first()),
          [make_json_event("stale-x", "account.deposited.v1", 50)],
          Some(account_type),
        ),
      )
      ()
    } catch {
      @eventing.EventStoreError::ConcurrencyConflict(..) => ()
      err => fail("unexpected error: \{err}")
    },
  )
  assert_eq(invocations, [2])

  // 7. InvalidStream (StreamType conflict): 0 additional hook calls.
  ignore(
    try {
      ignore(
        append_events(
          store,
          stream,
          Exact(@eventing.StreamVersion(2L)),
          [make_json_event("bad-type-x", "account.deposited.v1", 50)],
          Some(order_type),
        ),
      )
      ()
    } catch {
      @eventing.EventStoreError::InvalidStream(..) => ()
      err => fail("unexpected error: \{err}")
    },
  )
  assert_eq(invocations, [2])

  // 8. Cross-stream duplicate EventId (code 2067): 0 additional hook calls.
  ignore(
    try {
      ignore(
        append_events(
          store,
          stream_b,
          NoStream,
          [make_json_event("once-1", "account.opened.v1", 100)],
          Some(account_type),
        ),
      )
      ()
    } catch {
      @eventing.EventStoreError::DuplicateEventId(..) => ()
      err => fail("unexpected error: \{err}")
    },
  )
  assert_eq(invocations, [2])

  // 9. Second commit + idempotent Exact(2) retry after later commit: hook runs once per unique commit.
  let batch2 : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("once-3", "account.deposited.v1", 75),
  ]
  let res2 = append_events(
    store,
    stream,
    Exact(@eventing.StreamVersion(2L)),
    batch2,
    None,
  )
  assert_eq(invocations, [2, 1])
  let retry2 = append_events(
    store,
    stream,
    Exact(@eventing.StreamVersion(2L)),
    batch2,
    None,
  )
  assert_eq(retry2, res2)
  assert_eq(invocations, [2, 1])
  let final_bal = db
    .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
      @moondb.Value::Text("account-once"),
    ])
    .unwrap()
    .int64(0)
  assert_eq(final_bal, 575L)
}

///|
async test "escaped SqliteTransaction handle is invalidated immediately after apply on commit and rollback" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(70_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()

  let escaped_from_hook1 : Array[@sqlite.SqliteTransaction] = []
  let mut hook1_tx_rejected_during_hook2 = false
  let hook1 = @sqlite.inline_projection((tx, _events) => {
    escaped_from_hook1.push(tx)
  })
  let hook2 = @sqlite.inline_projection((_tx, _events) => {
    // Hook 1's handle must ALREADY be invalidated by the time Hook 2 executes.
    let stale_tx = escaped_from_hook1[escaped_from_hook1.length() - 1]
    hook1_tx_rejected_during_hook2 = try {
      ignore(stale_tx.query("SELECT 1", []))
      false
    } catch {
      @eventing.EventStoreError::StorageError(_) => true
      _ => false
    }
  })

  let store = db.event_store(inline_projections=[hook1, hook2])
  ignore(
    append_events(
      store,
      @eventing.StreamId("account-escape-ok"),
      NoStream,
      [make_json_event("esc-1", "account.opened.v1", 10)],
      None,
    ),
  )
  assert_true(hook1_tx_rejected_during_hook2)
  let escaped_ok = escaped_from_hook1[0]

  let exec_err = try {
    ignore(escaped_ok.execute("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_err = try {
    ignore(escaped_ok.query("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_one_err = try {
    ignore(escaped_ok.query_one("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(exec_err)
  assert_true(query_err)
  assert_true(query_one_err)

  // Also verify invalidation when the hook fails and triggers rollback.
  let escaped_from_fail : Array[@sqlite.SqliteTransaction] = []
  let failing_store = db.event_store(inline_projections=[
    @sqlite.inline_projection((tx, _events) => {
      escaped_from_fail.push(tx)
      raise @eventing.EventStoreError::StorageError(reason="boom")
    }),
  ])
  ignore(
    try {
      ignore(
        append_events(
          failing_store,
          @eventing.StreamId("account-escape-fail"),
          NoStream,
          [make_json_event("esc-2", "account.opened.v1", 10)],
          None,
        ),
      )
      ()
    } catch {
      @eventing.EventStoreError::StorageError(_) => ()
      err => fail("unexpected error: \{err}")
    },
  )
  assert_eq(escaped_from_fail.length(), 1)
  let escaped_fail = escaped_from_fail[0]
  let fail_exec_err = try {
    ignore(escaped_fail.execute("SELECT 1", []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(fail_exec_err)
}

///|
async test "same-database concurrent async append yielding in inline hook serializes append, read_stream, query, and checkpoint save" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(80_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  ignore(
    db.execute(
      "CREATE TABLE account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
      [],
    ),
  )

  let timeline : Array[String] = []
  let checkpoints = db.checkpoint_store()
  let snapshots = db.snapshot_store()
  let stream_a = @eventing.StreamId("account-conc-a")
  let stream_b = @eventing.StreamId("account-conc-b")
  let proj_name = @eventing.ProjectionName("conc-proj")

  // Sub-case 1: Append A yields asynchronously inside its inline hook and then commits.
  // Concurrent Append B, read_stream, db.query_one, and CheckpointStore::save MUST wait in FIFO
  // order without nested-transaction errors or dirty reads.
  let yielding_hook = @sqlite.inline_projection((tx, events) => {
    for event in events {
      let sid = event.stream_id().as_string()
      timeline.push("hook:\{sid}:before-yield")
      ignore(
        tx.execute(
          "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?) ON CONFLICT(stream_id) DO UPDATE SET balance = excluded.balance",
          [@moondb.Value::Text(sid), @moondb.Value::Int64(500L)],
        ),
      )
      if sid == "account-conc-a" {
        @async.sleep(30)
      }
      timeline.push("hook:\{sid}:after-yield")
    }
  })
  let store = db.event_store(inline_projections=[yielding_hook])

  let mut read_count_during_conc = -1
  let mut query_balance_during_conc = -1L

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(
        append_events(
          store,
          stream_a,
          NoStream,
          [make_json_event("conc-a1", "account.opened.v1", 500)],
          None,
        ),
      )
      timeline.push("append-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      let events = read_stream_events(
        store,
        stream_a,
        @eventing.ReadStreamOptions(),
      )
      read_count_during_conc = events.length()
      timeline.push("read-stream-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      let row = db
        .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
          @moondb.Value::Text("account-conc-a"),
        ])
        .unwrap()
      query_balance_during_conc = row.int64(0)
      timeline.push("query-balance-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      ignore(
        append_events(
          store,
          stream_b,
          NoStream,
          [make_json_event("conc-b1", "account.opened.v1", 500)],
          None,
        ),
      )
      timeline.push("append-b:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      save_checkpoint(checkpoints, proj_name, @eventing.GlobalPosition(2L))
      timeline.push("checkpoint-save:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      save_snapshot(
        snapshots,
        @eventing.Snapshot(
          stream_id=stream_a,
          stream_version=@eventing.StreamVersion::first(),
          payload=@eventing.Payload::Json({ "balance": 500 }),
          recorded_at=@eventing.Timestamp(80_000L),
        ),
      )
      timeline.push("snapshot-save:done")
    })
  })

  assert_eq(read_count_during_conc, 1)
  assert_eq(query_balance_during_conc, 500L)
  assert_eq(timeline, [
    "hook:account-conc-a:before-yield", "hook:account-conc-a:after-yield", "append-a:done",
    "read-stream-a:done", "query-balance-a:done", "hook:account-conc-b:before-yield",
    "hook:account-conc-b:after-yield", "append-b:done", "checkpoint-save:done", "snapshot-save:done",
  ])
  assert_eq(
    load_checkpoint(checkpoints, proj_name),
    Some(@eventing.GlobalPosition(2L)),
  )
  assert_true(load_snapshot(snapshots, stream_a) is Some(_))

  // Sub-case 2: Append C writes in its inline hook, yields, then fails & rolls back.
  // Concurrent read_stream and db.query_one MUST wait for rollback and NEVER observe dirty rows.
  let stream_c = @eventing.StreamId("account-conc-c")
  let failing_yield_store = db.event_store(inline_projections=[
    @sqlite.inline_projection((tx, _events) => {
      ignore(
        tx.execute(
          "INSERT INTO account_balances (stream_id, balance) VALUES (?, ?)",
          [@moondb.Value::Text("account-conc-c"), @moondb.Value::Int64(999L)],
        ),
      )
      @async.sleep(30)
      raise @eventing.EventStoreError::StorageError(reason="abort-c")
    }),
  ])
  let mut c_failed = false
  let mut c_events_seen = -1
  let mut c_balance_row : @moondb.Row? = None

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      c_failed = try {
        ignore(
          append_events(
            failing_yield_store,
            stream_c,
            NoStream,
            [make_json_event("conc-c1", "account.opened.v1", 999)],
            None,
          ),
        )
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
    })
    @async.pause()

    group.spawn_bg(() => {
      c_events_seen = read_stream_events(
        store,
        stream_c,
        @eventing.ReadStreamOptions(),
      ).length()
    })
    @async.pause()

    group.spawn_bg(() => {
      c_balance_row = db.query_one(
        "SELECT balance FROM account_balances WHERE stream_id = ?",
        [@moondb.Value::Text("account-conc-c")],
      )
    })
  })

  assert_true(c_failed)
  assert_eq(c_events_seen, 0)
  assert_eq(c_balance_row, None)
}
