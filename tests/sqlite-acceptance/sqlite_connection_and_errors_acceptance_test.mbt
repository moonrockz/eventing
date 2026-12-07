///|
priv struct ConnectionErrorsWorld {
  pragma_db : @sqlite.SqliteDatabase
  pragma_timeout_ms : Int32
  error_db : @sqlite.SqliteDatabase
  close_db : @sqlite.SqliteDatabase
  mut foreign_keys : Int32
  mut busy_timeout : Int32
  mut user_version : Int32
  mut intra_dup_error : @eventing.EventStoreError?
  mut cross_dup_error : @eventing.EventStoreError?
  mut same_stream_dup_error : @eventing.EventStoreError?
  mut stale_conflict_error : @eventing.EventStoreError?
}

///|
impl @moonspec.World for ConnectionErrorsWorld with fn configure(self, setup) {
  setup.given1(
    "an in-memory SQLite database opened with a busy timeout of {int} milliseconds",
    fn(timeout : Int32) raise {
      @expect.expect(timeout).to_equal(self.pragma_timeout_ms)
    },
  )
  setup.given0("an in-memory SQLite database for error normalization", () => ())
  setup.given0("an in-memory SQLite database for close lifecycle checks", () => {
    ()
  })
  setup.when0("I inspect active connection pragmas", () => {
    let fk_row = @testing.run_async_now(() => {
      self.pragma_db.query_one("PRAGMA foreign_keys", [])
    }).unwrap()
    let bt_row = @testing.run_async_now(() => {
      self.pragma_db.query_one("PRAGMA busy_timeout", [])
    }).unwrap()
    let uv_row = @testing.run_async_now(() => {
      self.pragma_db.query_one("PRAGMA user_version", [])
    }).unwrap()
    self.foreign_keys = fk_row.int(0)
    self.busy_timeout = bt_row.int(0)
    self.user_version = uv_row.int(0)
  })
  setup.when2("I commit event {string} on stream {string}", fn(
    event_id : String,
    stream : String,
  ) raise {
    let store = self.error_db.event_store()
    let sid = @eventing.StreamId(stream)
    let evt = make_amount_event(event_id, "account.opened.v1", 100)
    @testing.run_async_now(() => {
      ignore(store_append(store, sid, NoStream, [evt], None))
    })
  })
  setup.when2(
    "I attempt to append a batch containing duplicate EventId {string} on stream {string}",
    fn(event_id : String, stream : String) raise {
      let store = self.error_db.event_store()
      let sid = @eventing.StreamId(stream)
      let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
        make_amount_event(event_id, "account.opened.v1", 50),
        make_amount_event(event_id, "account.deposited.v1", 25),
      ]
      self.intra_dup_error = try {
        @testing.run_async_now(() => {
          ignore(store_append(store, sid, NoStream, batch, None))
        })
        None
      } catch {
        @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=eid) =>
          Some(
            @eventing.EventStoreError::DuplicateEventId(
              stream_id~,
              event_id=eid,
            ),
          )
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.when2("I attempt to reuse {string} on stream {string}", fn(
    event_id : String,
    stream : String,
  ) raise {
    let store = self.error_db.event_store()
    let sid = @eventing.StreamId(stream)
    let evt = make_amount_event(event_id, "account.opened.v1", 50)
    self.cross_dup_error = try {
      @testing.run_async_now(() => {
        ignore(store_append(store, sid, NoStream, [evt], None))
      })
      None
    } catch {
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=eid) =>
        Some(
          @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=eid),
        )
      err => fail("unexpected error: \{err}")
    }
  })
  setup.when3(
    "I attempt to reuse {string} at Exact version {int} on stream {string}",
    fn(event_id : String, ver : Int32, stream : String) raise {
      let store = self.error_db.event_store()
      let sid = @eventing.StreamId(stream)
      let evt = make_amount_event(event_id, "account.deposited.v1", 75)
      let expected = @eventing.ExpectedVersion::Exact(
        @eventing.StreamVersion(ver.to_int64()),
      )
      self.same_stream_dup_error = try {
        @testing.run_async_now(() => {
          ignore(store_append(store, sid, expected, [evt], None))
        })
        None
      } catch {
        @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=eid) =>
          Some(
            @eventing.EventStoreError::DuplicateEventId(
              stream_id~,
              event_id=eid,
            ),
          )
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.when1(
    "I attempt a stale NoStream append with a different EventId on stream {string}",
    fn(stream : String) raise {
      let store = self.error_db.event_store()
      let sid = @eventing.StreamId(stream)
      let evt = make_amount_event("evt-different", "account.opened.v1", 250)
      self.stale_conflict_error = try {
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
  setup.when0("I close the database twice", () => {
    @testing.run_async_now(() => {
      self.close_db.close()
      self.close_db.close()
    })
  })
  setup.then3(
    "foreign_keys is {int}, busy_timeout is {int}, and user_version is {int}",
    fn(fk : Int32, bt : Int32, uv : Int32) raise {
      @expect.expect_all(s => {
        s.expect(self.foreign_keys).to_equal(fk)
        s.expect(self.busy_timeout).to_equal(bt)
        s.expect(self.user_version).to_equal(uv)
      })
    },
  )
  setup.then2(
    "the intra-batch duplicate failed with DuplicateEventId {string} on {string}",
    fn(event_id : String, stream : String) raise {
      @expect.expect(self.intra_dup_error).to_equal(
        Some(
          @eventing.EventStoreError::DuplicateEventId(
            stream_id=@eventing.StreamId(stream),
            event_id=@eventing.EventId(event_id),
          ),
        ),
      )
    },
  )
  setup.then2(
    "the cross-stream code 2067 violation normalized to DuplicateEventId {string} on {string}",
    fn(event_id : String, stream : String) raise {
      @expect.expect(self.cross_dup_error).to_equal(
        Some(
          @eventing.EventStoreError::DuplicateEventId(
            stream_id=@eventing.StreamId(stream),
            event_id=@eventing.EventId(event_id),
          ),
        ),
      )
    },
  )
  setup.then2(
    "the same-stream code 2067 violation normalized to DuplicateEventId {string} on {string}",
    fn(event_id : String, stream : String) raise {
      @expect.expect(self.same_stream_dup_error).to_equal(
        Some(
          @eventing.EventStoreError::DuplicateEventId(
            stream_id=@eventing.StreamId(stream),
            event_id=@eventing.EventId(event_id),
          ),
        ),
      )
    },
  )
  setup.then2(
    "the stale expectation normalized to ConcurrencyConflict on {string} with actual version {int}",
    fn(stream : String, ver : Int32) raise {
      @expect.expect(self.stale_conflict_error).to_equal(
        Some(
          @eventing.EventStoreError::ConcurrencyConflict(
            stream_id=@eventing.StreamId(stream),
            expected=NoStream,
            actual=Some(@eventing.StreamVersion(ver.to_int64())),
          ),
        ),
      )
    },
  )
  setup.then1("stream {string} still has no recorded events", fn(
    stream : String,
  ) raise {
    let store = self.error_db.event_store()
    let sid = @eventing.StreamId(stream)
    let actual = @testing.run_async_now(() => store_stream_version(store, sid))
    @expect.expect(actual).to_equal(None)
  })
  setup.then0("the database reports closed", () => {
    @expect.expect(self.close_db.is_closed()).to_be_true()
  })
  setup.then0(
    "subsequent event, checkpoint, and snapshot store calls raise StorageError",
    () => {
      let store = self.close_db.event_store()
      let checkpoints = self.close_db.checkpoint_store()
      let snapshots = self.close_db.snapshot_store()
      let sid = @eventing.StreamId("account-closed")
      let proj = @eventing.ProjectionName("closed-proj")
      let evt = make_amount_event("evt-closed", "account.opened.v1", 10)
      let snap = @eventing.Snapshot(
        stream_id=sid,
        stream_version=@eventing.StreamVersion::first(),
        payload=@eventing.Payload::Json({ "balance": 10 }),
        recorded_at=@eventing.Timestamp(1_000L),
      )

      let append_err = try {
        @testing.run_async_now(() => {
          ignore(store_append(store, sid, NoStream, [evt], None))
        })
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let read_stream_err = try {
        @testing.run_async_now(() => {
          ignore(store_read_stream(store, sid, @eventing.ReadStreamOptions()))
        })
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let read_all_err = try {
        @testing.run_async_now(() => {
          ignore(store_read_all(store, @eventing.ReadAllOptions()))
        })
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let ver_err = try {
        @testing.run_async_now(() => ignore(store_stream_version(store, sid)))
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let cp_load_err = try {
        @testing.run_async_now(() => ignore(cp_load(checkpoints, proj)))
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let cp_save_err = try {
        @testing.run_async_now(() => {
          cp_save(checkpoints, proj, @eventing.GlobalPosition(1L))
        })
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let snap_load_err = try {
        @testing.run_async_now(() => ignore(snap_load(snapshots, sid)))
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }
      let snap_save_err = try {
        @testing.run_async_now(() => snap_save(snapshots, snap))
        false
      } catch {
        @eventing.EventStoreError::StorageError(_) => true
        _ => false
      }

      @expect.expect_all(s => {
        s.expect(append_err).to_be_true()
        s.expect(read_stream_err).to_be_true()
        s.expect(read_all_err).to_be_true()
        s.expect(ver_err).to_be_true()
        s.expect(cp_load_err).to_be_true()
        s.expect(cp_save_err).to_be_true()
        s.expect(snap_load_err).to_be_true()
        s.expect(snap_save_err).to_be_true()
      })
    },
  )
}

///|
let sqlite_connection_and_errors_feature : String =
  #|Feature: SQLite connection pragmas, code 2067 normalization, and close lifecycle
  #|
  #|  Scenario: In-memory SQLite database applies foreign keys, custom busy timeout, and schema version pragmas
  #|    Given an in-memory SQLite database opened with a busy timeout of 2000 milliseconds
  #|    When I inspect active connection pragmas
  #|    Then foreign_keys is 1, busy_timeout is 2000, and user_version is 1
  #|
  #|  Scenario: Code 2067 unique-constraint violations normalize to DuplicateEventId or ConcurrencyConflict
  #|    Given an in-memory SQLite database for error normalization
  #|    When I commit event "evt-shared" on stream "account-1"
  #|    And I attempt to append a batch containing duplicate EventId "evt-intra" on stream "account-2"
  #|    And I attempt to reuse "evt-shared" on stream "account-2"
  #|    And I attempt to reuse "evt-shared" at Exact version 1 on stream "account-1"
  #|    And I attempt a stale NoStream append with a different EventId on stream "account-1"
  #|    Then the intra-batch duplicate failed with DuplicateEventId "evt-intra" on "account-2"
  #|    And the cross-stream code 2067 violation normalized to DuplicateEventId "evt-shared" on "account-2"
  #|    And the same-stream code 2067 violation normalized to DuplicateEventId "evt-shared" on "account-1"
  #|    And the stale expectation normalized to ConcurrencyConflict on "account-1" with actual version 1
  #|    And stream "account-2" still has no recorded events
  #|
  #|  Scenario: Closing a SQLite database is idempotent and subsequent store operations fail with StorageError
  #|    Given an in-memory SQLite database for close lifecycle checks
  #|    When I close the database twice
  #|    Then the database reports closed
  #|    And subsequent event, checkpoint, and snapshot store calls raise StorageError
  #|

///|
async test "acceptance: SQLite pragmas, code 2067 normalization, and close lifecycle" {
  let pragma_pool = open_memory_pool(1, busy_timeout_ms=2000)
  defer close_memory_pool(pragma_pool)
  let default_pool = open_memory_pool(2)
  defer close_memory_pool(default_pool)
  run_gherkin_feature(
    "features/sqlite_connection_and_errors.feature",
    sqlite_connection_and_errors_feature,
    () => ConnectionErrorsWorld::{
      pragma_db: pragma_pool[0].db,
      pragma_timeout_ms: 2000,
      error_db: default_pool[0].db,
      close_db: default_pool[1].db,
      foreign_keys: -1,
      busy_timeout: -1,
      user_version: -1,
      intra_dup_error: None,
      cross_dup_error: None,
      same_stream_dup_error: None,
      stale_conflict_error: None,
    },
  )
}
