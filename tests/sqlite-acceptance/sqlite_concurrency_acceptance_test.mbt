///|
priv struct ConcurrentCommitTrace {
  timeline : ReadOnlyArray[String]
  read_count : Int32
  query_balance : Int64
  saved_checkpoint : @eventing.GlobalPosition?
  snapshot_exists : Bool
}

///|
priv struct ConcurrentRollbackTrace {
  stream_id : String
  append_c_failed_with_storage_error : Bool
  observed_event_count : Int32
  observed_balance_row_absent : Bool
}

///|
async fn execute_concurrent_commit_trace() -> ConcurrentCommitTrace {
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

  let mut read_count = -1
  let mut query_balance = -1L

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(
        store_append(
          store,
          stream_a,
          NoStream,
          [make_amount_event("conc-a1", "account.opened.v1", 500)],
          None,
        ),
      )
      timeline.push("append-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      let events = store_read_stream(
        store,
        stream_a,
        @eventing.ReadStreamOptions(),
      )
      read_count = events.length()
      timeline.push("read-stream-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      let row = db
        .query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
          @moondb.Value::Text("account-conc-a"),
        ])
        .unwrap()
      query_balance = row.int64(0)
      timeline.push("query-balance-a:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      ignore(
        store_append(
          store,
          stream_b,
          NoStream,
          [make_amount_event("conc-b1", "account.opened.v1", 500)],
          None,
        ),
      )
      timeline.push("append-b:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      cp_save(checkpoints, proj_name, @eventing.GlobalPosition(2L))
      timeline.push("checkpoint-save:done")
    })
    @async.pause()

    group.spawn_bg(() => {
      snap_save(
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

  let saved_checkpoint = cp_load(checkpoints, proj_name)
  let snapshot_exists = snap_load(snapshots, stream_a) is Some(_)
  ConcurrentCommitTrace::{
    timeline: ReadOnlyArray::from_array(timeline),
    read_count,
    query_balance,
    saved_checkpoint,
    snapshot_exists,
  }
}

///|
async fn execute_concurrent_rollback_trace() -> ConcurrentRollbackTrace {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(90_000L))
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
  let stream_c = @eventing.StreamId("account-conc-c")
  let reader_store = db.event_store()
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
  let mut failed_with_storage_error = false
  let mut observed_event_count = -1
  let mut balance_row : @moondb.Row? = None

  @async.with_task_group(group => {
    group.spawn_bg(() => {
      failed_with_storage_error = try {
        ignore(
          store_append(
            failing_yield_store,
            stream_c,
            NoStream,
            [make_amount_event("conc-c1", "account.opened.v1", 999)],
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
      observed_event_count = store_read_stream(
        reader_store,
        stream_c,
        @eventing.ReadStreamOptions(),
      ).length()
    })
    @async.pause()

    group.spawn_bg(() => {
      balance_row = db.query_one(
        "SELECT balance FROM account_balances WHERE stream_id = ?",
        [@moondb.Value::Text("account-conc-c")],
      )
    })
  })

  ConcurrentRollbackTrace::{
    stream_id: stream_c.as_string(),
    append_c_failed_with_storage_error: failed_with_storage_error,
    observed_event_count,
    observed_balance_row_absent: balance_row is None,
  }
}

///|
priv struct ConcurrencyWorld {
  commit_trace : ConcurrentCommitTrace
  rollback_trace : ConcurrentRollbackTrace
  mut active_commit : ConcurrentCommitTrace?
  mut active_rollback : ConcurrentRollbackTrace?
}

///|
impl @moonspec.World for ConcurrencyWorld with fn configure(self, setup) {
  setup.given0(
    "an in-memory SQLite database executing concurrent async calls while append A yields in its inline projection hook",
    () => self.active_commit = Some(self.commit_trace),
  )
  setup.given0(
    "an in-memory SQLite database executing concurrent async calls while append C yields and fails in its inline projection hook",
    () => self.active_rollback = Some(self.rollback_trace),
  )
  setup.when0("the concurrent commit batch finishes", () => {
    @expect.expect(self.active_commit is Some(_)).to_be_true()
  })
  setup.when0("the concurrent rollback batch finishes", () => {
    @expect.expect(self.active_rollback is Some(_)).to_be_true()
  })
  setup.then0(
    "the FIFO execution timeline completes append A before concurrent read, query, append B, checkpoint save, and snapshot save",
    () => {
      let trace = self.active_commit.unwrap()
      @expect.expect(trace.timeline).to_equal([
        "hook:account-conc-a:before-yield", "hook:account-conc-a:after-yield", "append-a:done",
        "read-stream-a:done", "query-balance-a:done", "hook:account-conc-b:before-yield",
        "hook:account-conc-b:after-yield", "append-b:done", "checkpoint-save:done",
        "snapshot-save:done",
      ])
    },
  )
  setup.then2(
    "the concurrent stream read observed {int} committed event and inline balance {int}",
    fn(expected_events : Int32, expected_balance : Int32) raise {
      let trace = self.active_commit.unwrap()
      @expect.expect_all(s => {
        s.expect(trace.read_count).to_equal(expected_events)
        s.expect(trace.query_balance).to_equal(expected_balance.to_int64())
      })
    },
  )
  setup.then0(
    "the concurrent checkpoint and snapshot saves persisted cleanly",
    () => {
      let trace = self.active_commit.unwrap()
      @expect.expect_all(s => {
        s
        .expect(trace.saved_checkpoint)
        .to_equal(Some(@eventing.GlobalPosition(2L)))
        s.expect(trace.snapshot_exists).to_be_true()
      })
    },
  )
  setup.then0("append C failed with StorageError", () => {
    let trace = self.active_rollback.unwrap()
    @expect.expect(trace.append_c_failed_with_storage_error).to_be_true()
  })
  setup.then2(
    "concurrent stream read observed {int} events and no inline balance row for {string}",
    fn(expected_events : Int32, stream : String) raise {
      let trace = self.active_rollback.unwrap()
      @expect.expect_all(s => {
        s.expect(trace.stream_id).to_equal(stream)
        s.expect(trace.observed_event_count).to_equal(expected_events)
        s.expect(trace.observed_balance_row_absent).to_be_true()
      })
    },
  )
}

///|
let sqlite_concurrency_feature : String =
  #|Feature: SQLite exclusive connection serialization across concurrent async calls
  #|
  #|  Scenario: Yielding inline projection hook serializes concurrent reads, appends, checkpoints, and snapshots in FIFO order
  #|    Given an in-memory SQLite database executing concurrent async calls while append A yields in its inline projection hook
  #|    When the concurrent commit batch finishes
  #|    Then the FIFO execution timeline completes append A before concurrent read, query, append B, checkpoint save, and snapshot save
  #|    And the concurrent stream read observed 1 committed event and inline balance 500
  #|    And the concurrent checkpoint and snapshot saves persisted cleanly
  #|
  #|  Scenario: Failing yielding inline projection hook rolls back without exposing uncommitted rows to concurrent readers
  #|    Given an in-memory SQLite database executing concurrent async calls while append C yields and fails in its inline projection hook
  #|    When the concurrent rollback batch finishes
  #|    Then append C failed with StorageError
  #|    And concurrent stream read observed 0 events and no inline balance row for "account-conc-c"
  #|

///|
async test "acceptance: same-database concurrent async call serialization" {
  let commit_trace = execute_concurrent_commit_trace()
  let rollback_trace = execute_concurrent_rollback_trace()
  run_gherkin_feature(
    "features/sqlite_concurrency_serialization.feature",
    sqlite_concurrency_feature,
    () => ConcurrencyWorld::{
      commit_trace,
      rollback_trace,
      active_commit: None,
      active_rollback: None,
    },
  )
}
