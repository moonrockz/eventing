///|
priv struct NativeWalWorld {
  dir : String
  mut wal_fk : Int32
  mut wal_bt : Int32
  mut wal_mode : String
  mut wal_sync : Int32
  mut wal_uv : Int32
  mut del_fk : Int32
  mut del_bt : Int32
  mut del_mode : String
  mut del_uv : Int32
  mut initial_batch_res : @eventing.AppendResult?
  mut pos_before_close : @eventing.GlobalPosition?
  mut persisted_path : @sqlite.SqliteFilePath?
  mut expected_meta : @eventing.EventMetadata?
  mut expected_snap : @eventing.Snapshot?
  mut legacy_raw_path : String
  mut open_schema_error : @sqlite.SqliteOpenError?
}

///|
fn NativeWalWorld::create(dir : String) -> NativeWalWorld {
  NativeWalWorld::{
    dir,
    wal_fk: -1,
    wal_bt: -1,
    wal_mode: "",
    wal_sync: -1,
    wal_uv: -1,
    del_fk: -1,
    del_bt: -1,
    del_mode: "",
    del_uv: -1,
    initial_batch_res: None,
    pos_before_close: None,
    persisted_path: None,
    expected_meta: None,
    expected_snap: None,
    legacy_raw_path: "",
    open_schema_error: None,
  }
}

///|
impl @moonspec.World for NativeWalWorld with fn configure(self, setup) {
  setup.given0("an isolated temporary directory for native SQLite files", () => {
    ()
  })
  setup.given1(
    "an isolated temporary directory with a legacy database at PRAGMA user_version {int}",
    fn(ver : Int32) raise {
      let raw_path = "\{self.dir}/future-v\{ver}.sqlite"
      let seed = @moonsqlite.SqliteDriver::open(raw_path)
      defer seed.close()
      ignore(seed.query("PRAGMA journal_mode = DELETE", []))
      ignore(
        seed.execute(
          "CREATE TABLE legacy_marker (id INTEGER PRIMARY KEY) STRICT",
          [],
        ),
      )
      ignore(seed.execute("INSERT INTO legacy_marker (id) VALUES (7)", []))
      ignore(seed.execute("PRAGMA user_version = \{ver}", []))
      self.legacy_raw_path = raw_path
    },
  )
  setup.when2(
    "I open a WAL file-backed database with busy timeout {int} and a DELETE file-backed database with busy timeout {int}",
    fn(wal_timeout : Int32, del_timeout : Int32) raise {
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))
      let wal_cfg = @sqlite.SqliteConfig::file(
        @sqlite.SqliteFilePath("\{self.dir}/pragmas-wal.sqlite"),
        clock=clock.clock(),
      ).with_busy_timeout(@sqlite.BusyTimeout(wal_timeout))
      @testing.run_async_now(() => {
        let wal_db = @sqlite.SqliteDatabase::open(wal_cfg)
        defer wal_db.close()
        self.wal_fk = wal_db
          .query_one("PRAGMA foreign_keys", [])
          .unwrap()
          .int(0)
        self.wal_bt = wal_db
          .query_one("PRAGMA busy_timeout", [])
          .unwrap()
          .int(0)
        self.wal_mode = wal_db
          .query_one("PRAGMA journal_mode", [])
          .unwrap()
          .text(0)
          .to_lower()
        self.wal_sync = wal_db
          .query_one("PRAGMA synchronous", [])
          .unwrap()
          .int(0)
        self.wal_uv = wal_db
          .query_one("PRAGMA user_version", [])
          .unwrap()
          .int(0)
      })

      let del_cfg = @sqlite.SqliteConfig::file(
        @sqlite.SqliteFilePath("\{self.dir}/pragmas-delete.sqlite"),
        clock=clock.clock(),
        journal_mode=Delete,
      ).with_busy_timeout(@sqlite.BusyTimeout(del_timeout))
      @testing.run_async_now(() => {
        let del_db = @sqlite.SqliteDatabase::open(del_cfg)
        defer del_db.close()
        self.del_fk = del_db
          .query_one("PRAGMA foreign_keys", [])
          .unwrap()
          .int(0)
        self.del_bt = del_db
          .query_one("PRAGMA busy_timeout", [])
          .unwrap()
          .int(0)
        self.del_mode = del_db
          .query_one("PRAGMA journal_mode", [])
          .unwrap()
          .text(0)
          .to_lower()
        self.del_uv = del_db
          .query_one("PRAGMA user_version", [])
          .unwrap()
          .int(0)
      })
    },
  )
  setup.when0(
    "I commit events, checkpoints, JSON and binary snapshots, and an inline balance update to a WAL file and reopen it",
    () => {
      let path = @sqlite.SqliteFilePath("\{self.dir}/durability.sqlite")
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(400_000L))
      let cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
      let stream = @eventing.StreamId("account-42")
      let order_stream = @eventing.StreamId("order-7")
      let account_type = @eventing.StreamType("account")
      let order_type = @eventing.StreamType("order")
      let proj_a = @eventing.ProjectionName("balances-catch-up")
      let bin_ct = @eventing.ContentType("application/octet-stream")
      let meta = @eventing.EventMetadata::empty()
        .with_correlation_id(Some(@eventing.CorrelationId("corr-wal")))
        .with_causation_id(Some(@eventing.CausationId("caus-wal")))
        .with_custom("source", "wal-acceptance")

      let balance_hook = @sqlite.inline_projection((tx, events) => {
        for event in events {
          if event.stream_id() == stream {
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
        }
      })

      let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("wal-a1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "amount": 500 }),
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

      let snap_json = @eventing.Snapshot(
        stream_id=stream,
        stream_version=@eventing.StreamVersion(10L),
        schema_version=@eventing.SchemaVersion::first(),
        payload=@eventing.Payload::Json({ "balance": 500 }),
        recorded_at=@eventing.Timestamp(400_000L),
      )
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

      @testing.run_async_now(() => {
        let db1 = @sqlite.SqliteDatabase::open(cfg)
        defer db1.close()
        ignore(
          db1.execute(
            "CREATE TABLE IF NOT EXISTS account_balances (stream_id TEXT PRIMARY KEY, balance INTEGER NOT NULL) STRICT",
            [],
          ),
        )
        let store1 = db1.event_store(inline_projections=[balance_hook])
        let cp1 = db1.checkpoint_store()
        let snaps1 = db1.snapshot_store()
        let res1 = store_append(
          store1,
          stream,
          NoStream,
          batch1,
          Some(account_type),
        )
        let res_ord = store_append(
          store1,
          order_stream,
          NoStream,
          [make_amount_event("wal-o1", "order.placed.v1", 99)],
          Some(order_type),
        )
        cp_save(cp1, proj_a, @eventing.GlobalPosition(5L))
        clock.advance(1_000L)
        cp_save(cp1, proj_a, @eventing.GlobalPosition(12L))
        snap_save(snaps1, snap_json)
        snap_save(snaps1, snap_bin)
        self.initial_batch_res = Some(res1)
        self.pos_before_close = res_ord.last_global_position()
      })
      self.persisted_path = Some(path)
      self.expected_meta = Some(meta)
      self.expected_snap = Some(snap_bin)
    },
  )
  setup.when0(
    "I attempt to open the newer-schema database through SqliteDatabase::open",
    () => {
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(30_000L))
      let cfg = @sqlite.SqliteConfig::file(
        @sqlite.SqliteFilePath(self.legacy_raw_path),
        clock=clock.clock(),
      )
      self.open_schema_error = try {
        let db = @sqlite.SqliteDatabase::open(cfg)
        @testing.run_async_now(() => db.close())
        None
      } catch {
        @sqlite.SqliteOpenError::UnsupportedSchemaVersion(..) as err =>
          Some(err)
        err => fail("unexpected error: \{err}")
      }
    },
  )
  setup.then5(
    "the WAL database operates with foreign_keys {int}, busy_timeout {int}, journal_mode {string}, synchronous {int}, and user_version {int}",
    fn(fk : Int32, bt : Int32, mode : String, sync : Int32, uv : Int32) raise {
      @expect.expect_all(s => {
        s.expect(self.wal_fk).to_equal(fk)
        s.expect(self.wal_bt).to_equal(bt)
        s.expect(self.wal_mode).to_equal(mode)
        s.expect(self.wal_sync).to_equal(sync)
        s.expect(self.wal_uv).to_equal(uv)
      })
    },
  )
  setup.then4(
    "the DELETE database operates with foreign_keys {int}, busy_timeout {int}, journal_mode {string}, and user_version {int}",
    fn(fk : Int32, bt : Int32, mode : String, uv : Int32) raise {
      @expect.expect_all(s => {
        s.expect(self.del_fk).to_equal(fk)
        s.expect(self.del_bt).to_equal(bt)
        s.expect(self.del_mode).to_equal(mode)
        s.expect(self.del_uv).to_equal(uv)
      })
    },
  )
  setup.then0(
    "the reopened WAL database preserves all events, metadata, binary payloads, idempotent retry coordinates, and monotonic positions",
    () => {
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(500_000L))
      let reopen_cfg = @sqlite.SqliteConfig::file(
        self.persisted_path.unwrap(),
        clock=clock.clock(),
      )
      let stream = @eventing.StreamId("account-42")
      let order_stream = @eventing.StreamId("order-7")
      let account_type = @eventing.StreamType("account")
      let bin_ct = @eventing.ContentType("application/octet-stream")
      let expected_meta = self.expected_meta.unwrap()
      let expected_initial = self.initial_batch_res.unwrap()
      let prev_pos = self.pos_before_close.unwrap()
      let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("wal-a1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "amount": 500 }),
          metadata=expected_meta,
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
      @testing.run_async_now(() => {
        let db2 = @sqlite.SqliteDatabase::open(reopen_cfg)
        defer db2.close()
        let store2 = db2.event_store()
        let acc_events = store_read_all(
          store2,
          @eventing.ReadAllOptions(stream_type=account_type),
        )
        let retry_res = store_append(
          store2,
          stream,
          NoStream,
          batch1,
          Some(account_type),
        )
        let after_res = store_append(
          store2,
          order_stream,
          Exact(@eventing.StreamVersion::first()),
          [make_amount_event("wal-o2", "order.paid.v1", 99)],
          None,
        )
        @expect.expect(acc_events.length()).to_equal(2)
        @expect.expect(after_res.last_global_position() is Some(_)).to_be_true()
        let after_pos = after_res.last_global_position().unwrap()
        @expect.expect_all(s => {
          s.expect(acc_events[0].metadata()).to_equal(expected_meta)
          s
          .expect(acc_events[1].data())
          .to_equal(
            @eventing.Payload::Binary(
              Bytes::from_array([b'\x00', b'\x2A', b'\xFF']),
              content_type=bin_ct,
            ),
          )
          s.expect(retry_res).to_equal(expected_initial)
          s.expect(after_pos > prev_pos).to_be_true()
        })
      })
    },
  )
  setup.then3(
    "the reopened WAL database preserves the inline balance {int}, checkpoint position {int}, and binary snapshot at version {int}",
    fn(balance : Int32, cp_pos : Int32, snap_ver : Int32) raise {
      let clock = @testing.FakeClock(initial=@eventing.Timestamp(600_000L))
      let reopen_cfg = @sqlite.SqliteConfig::file(
        self.persisted_path.unwrap(),
        clock=clock.clock(),
      )
      let stream = @eventing.StreamId("account-42")
      let absent_stream = @eventing.StreamId("account-absent")
      let proj_a = @eventing.ProjectionName("balances-catch-up")
      let proj_missing = @eventing.ProjectionName("absent-proj")
      @testing.run_async_now(() => {
        let db2 = @sqlite.SqliteDatabase::open(reopen_cfg)
        defer db2.close()
        let bal_row = db2.query_one(
          "SELECT balance FROM account_balances WHERE stream_id = ?",
          [@moondb.Value::Text("account-42")],
        )
        let loaded_cp = cp_load(db2.checkpoint_store(), proj_a)
        let missing_cp = cp_load(db2.checkpoint_store(), proj_missing)
        let loaded_snap = snap_load(db2.snapshot_store(), stream)
        let missing_snap = snap_load(db2.snapshot_store(), absent_stream)
        @expect.expect(bal_row is Some(_)).to_be_true()
        @expect.expect(loaded_snap is Some(_)).to_be_true()
        let actual_balance = bal_row.unwrap().int64(0)
        let snap_val = loaded_snap.unwrap()
        @expect.expect_all(s => {
          s.expect(actual_balance).to_equal(balance.to_int64())
          s
          .expect(loaded_cp)
          .to_equal(Some(@eventing.GlobalPosition(cp_pos.to_int64())))
          s.expect(missing_cp).to_equal(None)
          s.expect(loaded_snap).to_equal(self.expected_snap)
          s
          .expect(snap_val.stream_version())
          .to_equal(@eventing.StreamVersion(snap_ver.to_int64()))
          s.expect(missing_snap).to_equal(None)
        })
      })
    },
  )
  setup.then2(
    "opening fails with UnsupportedSchemaVersion found {int} max_supported {int}",
    fn(expected_found : Int32, expected_max : Int32) raise {
      match self.open_schema_error {
        Some(
          @sqlite.SqliteOpenError::UnsupportedSchemaVersion(
            found~,
            max_supported~,
          ),
        ) =>
          @expect.expect_all(s => {
            s.expect(found).to_equal(expected_found)
            s.expect(max_supported).to_equal(expected_max)
          })
        _ => fail("expected UnsupportedSchemaVersion")
      }
    },
  )
  setup.then2(
    "the database file keeps user_version {int}, journal_mode {string}, zero eventing tables, and its legacy marker row",
    fn(uv : Int32, mode : String) raise {
      let check = @moonsqlite.SqliteDriver::open(self.legacy_raw_path)
      defer check.close()
      let actual_uv = check.query("PRAGMA user_version", [])[0].int(0)
      let actual_mode = check.query("PRAGMA journal_mode", [])[0]
        .text(0)
        .to_lower()
      let eventing_tables = check.query(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'eventing_%'",
        [],
      )
      let marker_id = check.query("SELECT id FROM legacy_marker", [])[0].int(0)
      @expect.expect_all(s => {
        s.expect(actual_uv).to_equal(uv)
        s.expect(actual_mode).to_equal(mode)
        s.expect(eventing_tables.length()).to_equal(0)
        s.expect(marker_id).to_equal(7)
      })
    },
  )
}

///|
let sqlite_native_wal_durability_feature : String =
  #|Feature: Native SQLite file-backed WAL durability, pragmas, and schema version guard
  #|
  #|  Scenario: File-backed native databases activate WAL and DELETE journal modes with configured pragmas
  #|    Given an isolated temporary directory for native SQLite files
  #|    When I open a WAL file-backed database with busy timeout 5000 and a DELETE file-backed database with busy timeout 1200
  #|    Then the WAL database operates with foreign_keys 1, busy_timeout 5000, journal_mode "wal", synchronous 1, and user_version 1
  #|    And the DELETE database operates with foreign_keys 1, busy_timeout 1200, journal_mode "delete", and user_version 1
  #|
  #|  Scenario: File-backed WAL database persists events, checkpoints, snapshots, and inline projections across close and reopen
  #|    Given an isolated temporary directory for native SQLite files
  #|    When I commit events, checkpoints, JSON and binary snapshots, and an inline balance update to a WAL file and reopen it
  #|    Then the reopened WAL database preserves all events, metadata, binary payloads, idempotent retry coordinates, and monotonic positions
  #|    And the reopened WAL database preserves the inline balance 500, checkpoint position 12, and binary snapshot at version 20
  #|
  #|  Scenario: Opening a database with an unsupported newer schema version fails without modifying the file
  #|    Given an isolated temporary directory with a legacy database at PRAGMA user_version 2
  #|    When I attempt to open the newer-schema database through SqliteDatabase::open
  #|    Then opening fails with UnsupportedSchemaVersion found 2 max_supported 1
  #|    And the database file keeps user_version 2, journal_mode "delete", zero eventing tables, and its legacy marker row
  #|

///|
async test "acceptance (native): file-backed WAL durability, pragmas, and schema version guard" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-acc-wal")
  defer @fs.rmdir(dir, recursive=true)
  run_gherkin_feature(
    "features/sqlite_native_wal_durability.feature",
    sqlite_native_wal_durability_feature,
    () => NativeWalWorld::create(dir),
  )
}
