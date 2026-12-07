///|
priv struct InlineProjectionWorld {
  pool : Array[OpenedMemoryDb]
  next_idx : Ref[Int32]
  mut db : @sqlite.SqliteDatabase?
  mut clock : @testing.FakeClock?
  mut store : @sqlite.SqliteEventStore?
  mut hook_b_observed : Int64?
  mut hook_invocations : Int32
  mut last_error : @eventing.EventStoreError?
  mut initial_batch : ReadOnlyArray[@eventing.ProposedEvent]?
  mut initial_result : @eventing.AppendResult?
  mut retry_result : @eventing.AppendResult?
  mut escaped_tx : @sqlite.SqliteTransaction?
}

///|
fn InlineProjectionWorld::create(
  pool : Array[OpenedMemoryDb],
  next_idx : Ref[Int32],
) -> InlineProjectionWorld {
  InlineProjectionWorld::{
    pool,
    next_idx,
    db: None,
    clock: None,
    store: None,
    hook_b_observed: None,
    hook_invocations: 0,
    last_error: None,
    initial_batch: None,
    initial_result: None,
    retry_result: None,
    escaped_tx: None,
  }
}

///|
impl @moonspec.World for InlineProjectionWorld with fn configure(self, setup) {
  setup.given0("an in-memory SQLite database with inline projection tables", () => {
    let idx = self.next_idx.val
    self.next_idx.val += 1
    let entry = self.pool[idx]
    self.db = Some(entry.db)
    self.clock = Some(entry.clock)
    @testing.run_async_now(() => {
      ignore(
        entry.db.execute(
          "CREATE TABLE IF NOT EXISTS account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
          [],
        ),
      )
      ignore(
        entry.db.execute(
          "CREATE TABLE IF NOT EXISTS balance_audit (id INTEGER PRIMARY KEY AUTOINCREMENT, stream_id TEXT NOT NULL, observed_balance INTEGER NOT NULL) STRICT",
          [],
        ),
      )
    })
  })
  setup.given0(
    "ordered inline projection hooks A and B registered on the event store",
    () => {
      let db = self.db.unwrap()
      let hook_a = @sqlite.inline_projection((tx, events) => {
        for event in events {
          let amount = payload_amount(event.data())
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
      })
      let hook_b = @sqlite.inline_projection((tx, events) => {
        if !events.is_empty() {
          let sid = events[0].stream_id().as_string()
          let row = tx
            .query_one(
              "SELECT balance FROM account_balances WHERE stream_id = ?",
              [@moondb.Value::Text(sid)],
            )
            .unwrap()
          let seen = row.int64(0) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason=err.to_string(),
              )
          }
          self.hook_b_observed = Some(seen)
          ignore(
            tx.execute(
              "INSERT INTO balance_audit (stream_id, observed_balance) VALUES (?, ?)",
              [@moondb.Value::Text(sid), @moondb.Value::Int64(seen)],
            ),
          )
        }
      })
      self.store = Some(
        db
        .event_store(inline_projections=[hook_a])
        .with_inline_projection(hook_b),
      )
    },
  )
  setup.given0(
    "ordered inline projection hooks where hook B fails with a storage error",
    () => {
      let db = self.db.unwrap()
      let hook_a = @sqlite.inline_projection((tx, events) => {
        for event in events {
          let amount = payload_amount(event.data())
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
      })
      let hook_b = @sqlite.inline_projection((_tx, _events) => {
        raise @eventing.EventStoreError::StorageError(
          reason="hook B forced rollback",
        )
      })
      self.store = Some(db.event_store(inline_projections=[hook_a, hook_b]))
    },
  )
  setup.given0(
    "a counted inline balance projection hook registered on the event store",
    () => {
      let db = self.db.unwrap()
      let hook = @sqlite.inline_projection((tx, events) => {
        self.hook_invocations += 1
        for event in events {
          let amount = payload_amount(event.data())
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
      })
      self.store = Some(db.event_store(inline_projections=[hook]))
    },
  )
  setup.given0(
    "an inline projection hook that retains its transaction handle",
    () => {
      let db = self.db.unwrap()
      let hook = @sqlite.inline_projection((tx, _events) => {
        self.escaped_tx = Some(tx)
      })
      self.store = Some(db.event_store(inline_projections=[hook]))
    },
  )
  setup.when2("I append an opening event of {int} to stream {string}", fn(
    amount : Int32,
    stream : String,
  ) raise {
    let store = self.store.unwrap()
    let sid = @eventing.StreamId(stream)
    let evt = make_amount_event("open-\{stream}", "account.opened.v1", amount)
    @testing.run_async_now(() => {
      ignore(
        store_append(
          store,
          sid,
          NoStream,
          [evt],
          Some(@eventing.StreamType("account")),
        ),
      )
    })
  })
  setup.when2(
    "I attempt to append an opening event of {int} to stream {string}",
    fn(amount : Int32, stream : String) raise {
      let store = self.store.unwrap()
      let sid = @eventing.StreamId(stream)
      let evt = make_amount_event("open-\{stream}", "account.opened.v1", amount)
      self.last_error = try {
        @testing.run_async_now(() => {
          ignore(store_append(store, sid, NoStream, [evt], None))
        })
        None
      } catch {
        @eventing.EventStoreError::StorageError(reason~) =>
          Some(@eventing.EventStoreError::StorageError(reason~))
        @eventing.EventStoreError::ConcurrencyConflict(
          stream_id~,
          expected~,
          actual~,
        ) =>
          Some(
            @eventing.EventStoreError::ConcurrencyConflict(
              stream_id~,
              expected~,
              actual~,
            ),
          )
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.when2(
    "I attempt a conflicting NoStream append of {int} to stream {string}",
    fn(amount : Int32, stream : String) raise {
      let store = self.store.unwrap()
      let sid = @eventing.StreamId(stream)
      let evt = make_amount_event(
        "conflict-\{stream}",
        "account.opened.v1",
        amount,
      )
      self.last_error = try {
        @testing.run_async_now(() => {
          ignore(store_append(store, sid, NoStream, [evt], None))
        })
        None
      } catch {
        @eventing.EventStoreError::ConcurrencyConflict(
          stream_id~,
          expected~,
          actual~,
        ) =>
          Some(
            @eventing.EventStoreError::ConcurrencyConflict(
              stream_id~,
              expected~,
              actual~,
            ),
          )
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.when2(
    "I append an empty batch at Exact version {int} to stream {string}",
    fn(ver : Int32, stream : String) raise {
      let store = self.store.unwrap()
      let sid = @eventing.StreamId(stream)
      let expected = @eventing.ExpectedVersion::Exact(
        @eventing.StreamVersion(ver.to_int64()),
      )
      @testing.run_async_now(() => {
        ignore(store_append(store, sid, expected, [], None))
      })
    },
  )
  setup.when3(
    "I append the initial batch of {int} and {int} to stream {string}",
    fn(first : Int32, second : Int32, stream : String) raise {
      let store = self.store.unwrap()
      let sid = @eventing.StreamId(stream)
      let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
        make_amount_event("idem-1", "account.opened.v1", first),
        make_amount_event("idem-2", "account.deposited.v1", second),
      ]
      self.initial_batch = Some(batch)
      self.initial_result = Some(
        @testing.run_async_now(() => {
          store_append(
            store,
            sid,
            NoStream,
            batch,
            Some(@eventing.StreamType("account")),
          )
        }),
      )
    },
  )
  setup.when1(
    "I retry the identical initial batch on stream {string} after advancing the clock",
    fn(stream : String) raise {
      let store = self.store.unwrap()
      let sid = @eventing.StreamId(stream)
      self.clock.unwrap().advance(5_000L)
      let batch = self.initial_batch.unwrap()
      self.retry_result = Some(
        @testing.run_async_now(() => {
          store_append(
            store,
            sid,
            NoStream,
            batch,
            Some(@eventing.StreamType("account")),
          )
        }),
      )
    },
  )
  setup.then2("stream {string} has version {int}", fn(
    stream : String,
    ver : Int32,
  ) raise {
    let store = self.store.unwrap()
    let sid = @eventing.StreamId(stream)
    let actual = @testing.run_async_now(() => store_stream_version(store, sid))
    @expect.expect(actual).to_equal(
      Some(@eventing.StreamVersion(ver.to_int64())),
    )
  })
  setup.then2("the inline balance for {string} is {int}", fn(
    stream : String,
    expected : Int32,
  ) raise {
    let db = self.db.unwrap()
    let row = @testing.run_async_now(() => {
      db.query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
        @moondb.Value::Text(stream),
      ])
    })
    @expect.expect(row is Some(_)).to_be_true()
    @expect.expect(row.unwrap().int64(0)).to_equal(expected.to_int64())
  })
  setup.then1(
    "hook B observed hook A's write of {int} in the same transaction",
    fn(expected : Int32) raise {
      let db = self.db.unwrap()
      let audit_row = @testing.run_async_now(() => {
        db.query_one("SELECT observed_balance FROM balance_audit LIMIT 1", [])
      })
      @expect.expect_all(s => {
        s.expect(self.hook_b_observed).to_equal(Some(expected.to_int64()))
        s.expect(audit_row is Some(_)).to_be_true()
      })
      @expect.expect(audit_row.unwrap().int64(0)).to_equal(expected.to_int64())
    },
  )
  setup.then0("the append fails with StorageError", () => {
    @expect.expect(
      self.last_error is Some(@eventing.EventStoreError::StorageError(_)),
    ).to_be_true()
  })
  setup.then1("stream {string} has no recorded events", fn(
    stream : String,
  ) raise {
    let store = self.store.unwrap()
    let sid = @eventing.StreamId(stream)
    let ver = @testing.run_async_now(() => store_stream_version(store, sid))
    let events = @testing.run_async_now(() => {
      store_read_stream(store, sid, @eventing.ReadStreamOptions())
    })
    @expect.expect_all(s => {
      s.expect(ver).to_equal(None)
      s.expect(events.length()).to_equal(0)
    })
  })
  setup.then1("no inline balance row exists for {string}", fn(
    stream : String,
  ) raise {
    let db = self.db.unwrap()
    let row = @testing.run_async_now(() => {
      db.query_one("SELECT balance FROM account_balances WHERE stream_id = ?", [
        @moondb.Value::Text(stream),
      ])
    })
    @expect.expect(row is None).to_be_true()
  })
  setup.then1("the last append failed with ConcurrencyConflict on {string}", fn(
    stream : String,
  ) raise {
    let sid = @eventing.StreamId(stream)
    @expect.expect(self.last_error).to_equal(
      Some(
        @eventing.EventStoreError::ConcurrencyConflict(
          stream_id=sid,
          expected=NoStream,
          actual=Some(@eventing.StreamVersion::first()),
        ),
      ),
    )
  })
  setup.then1("the inline projection hook invocation count is {int}", fn(
    expected : Int32,
  ) raise {
    @expect.expect(self.hook_invocations).to_equal(expected)
  })
  setup.then0("the retry returns the identical AppendResult", () => {
    @expect.expect(self.retry_result).to_equal(self.initial_result)
  })
  setup.then2("stream {string} contains {int} events", fn(
    stream : String,
    count : Int32,
  ) raise {
    let store = self.store.unwrap()
    let sid = @eventing.StreamId(stream)
    let events = @testing.run_async_now(() => {
      store_read_stream(store, sid, @eventing.ReadStreamOptions())
    })
    @expect.expect(events.length()).to_equal(count)
  })
  setup.then0("invoking the escaped transaction handle raises StorageError", () => {
    let tx = self.escaped_tx.unwrap()
    let exec_failed = try {
      ignore(tx.execute("SELECT 1", []))
      false
    } catch {
      @eventing.EventStoreError::StorageError(_) => true
      _ => false
    }
    let query_failed = try {
      ignore(tx.query("SELECT 1", []))
      false
    } catch {
      @eventing.EventStoreError::StorageError(_) => true
      _ => false
    }
    let query_one_failed = try {
      ignore(tx.query_one("SELECT 1", []))
      false
    } catch {
      @eventing.EventStoreError::StorageError(_) => true
      _ => false
    }
    @expect.expect_all(s => {
      s.expect(exec_failed).to_be_true()
      s.expect(query_failed).to_be_true()
      s.expect(query_one_failed).to_be_true()
    })
  })
}

///|
let sqlite_inline_projections_feature : String =
  #|Feature: SQLite transactional inline projection hooks
  #|
  #|  Scenario: Multiple inline projection hooks execute in order and commit atomically
  #|    Given an in-memory SQLite database with inline projection tables
  #|    And ordered inline projection hooks A and B registered on the event store
  #|    When I append an opening event of 500 to stream "account-42"
  #|    Then stream "account-42" has version 1
  #|    And the inline balance for "account-42" is 500
  #|    And hook B observed hook A's write of 500 in the same transaction
  #|
  #|  Scenario: Failing second inline hook rolls back events and first hook writes atomically
  #|    Given an in-memory SQLite database with inline projection tables
  #|    And ordered inline projection hooks where hook B fails with a storage error
  #|    When I attempt to append an opening event of 750 to stream "account-rollback"
  #|    Then the append fails with StorageError
  #|    And stream "account-rollback" has no recorded events
  #|    And no inline balance row exists for "account-rollback"
  #|
  #|  Scenario: Concurrency conflict and empty batch skip inline projection hooks
  #|    Given an in-memory SQLite database with inline projection tables
  #|    And a counted inline balance projection hook registered on the event store
  #|    When I append an opening event of 200 to stream "account-skip"
  #|    And I attempt a conflicting NoStream append of 999 to stream "account-skip"
  #|    And I append an empty batch at Exact version 1 to stream "account-skip"
  #|    Then the last append failed with ConcurrencyConflict on "account-skip"
  #|    And the inline projection hook invocation count is 1
  #|    And the inline balance for "account-skip" is 200
  #|
  #|  Scenario: Idempotent append retry returns original coordinates without re-applying inline projections
  #|    Given an in-memory SQLite database with inline projection tables
  #|    And a counted inline balance projection hook registered on the event store
  #|    When I append the initial batch of 200 and 300 to stream "account-idem"
  #|    And I retry the identical initial batch on stream "account-idem" after advancing the clock
  #|    Then the retry returns the identical AppendResult
  #|    And the inline projection hook invocation count is 1
  #|    And the inline balance for "account-idem" is 500
  #|    And stream "account-idem" contains 2 events
  #|
  #|  Scenario: Escaped SqliteTransaction handle fails deterministically after apply returns
  #|    Given an in-memory SQLite database with inline projection tables
  #|    And an inline projection hook that retains its transaction handle
  #|    When I append an opening event of 100 to stream "account-escape"
  #|    Then invoking the escaped transaction handle raises StorageError
  #|

///|
async test "acceptance: SQLite transactional inline projections, rollback, and idempotent retry" {
  let pool = open_memory_pool(5)
  defer close_memory_pool(pool)
  let next_idx = Ref(0)
  run_gherkin_feature(
    "features/sqlite_inline_projections.feature",
    sqlite_inline_projections_feature,
    () => InlineProjectionWorld::create(pool, next_idx),
  )
}
