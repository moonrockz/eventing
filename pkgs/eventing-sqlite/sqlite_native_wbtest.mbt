///|
async test "native file-backed WAL and DELETE modes apply active pragmas and preserve all tables on reopen" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-pragmas")
  defer @fs.rmdir(dir, recursive=true)
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))

  // WAL mode (default) with default 5000 ms busy_timeout.
  let wal_path = SqliteFilePath("\{dir}/wal.sqlite")
  let wal_cfg = SqliteConfig::file(wal_path, clock=clock.clock())
  let wal_db = SqliteDatabase::open(wal_cfg)
  assert_eq(wal_db.driver.query("PRAGMA foreign_keys", [])[0].int(0), 1)
  assert_eq(wal_db.driver.query("PRAGMA busy_timeout", [])[0].int(0), 5000)
  assert_eq(
    wal_db.driver.query("PRAGMA journal_mode", [])[0].text(0).to_lower(),
    "wal",
  )
  // PRAGMA synchronous = NORMAL corresponds to integer value 1 in SQLite.
  assert_eq(wal_db.driver.query("PRAGMA synchronous", [])[0].int(0), 1)
  assert_eq(wal_db.driver.query("PRAGMA user_version", [])[0].int(0), 1)

  let store : &@eventing.EventStore = wal_db.event_store()
  ignore(
    store.append(
      @eventing.StreamId("account-42"),
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("evt-wal-1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 250 }),
        ),
      ],
      stream_type=Some(@eventing.StreamType("account")),
    ),
  )
  wal_db.driver.execute(
    "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES ('balances', 1, 20000)",
    [],
  )
  |> ignore
  wal_db.driver.execute(
    "INSERT INTO eventing_snapshots (stream_id, stream_version, schema_version, payload_kind, payload_json, recorded_at) VALUES ('account-42', 1, 1, 'json', '{\"balance\":250}', 20000)",
    [],
  )
  |> ignore
  wal_db.close()

  // Reopen WAL database and confirm all three tables and pragmas remain intact.
  let reopened = SqliteDatabase::open(wal_cfg)
  defer reopened.close()
  assert_eq(reopened.driver.query("PRAGMA user_version", [])[0].int(0), 1)
  assert_eq(
    reopened.driver.query("PRAGMA journal_mode", [])[0].text(0).to_lower(),
    "wal",
  )
  assert_eq(
    reopened.driver.query("SELECT COUNT(*) FROM eventing_events", [])[0].int(0),
    1,
  )
  assert_eq(
    reopened.driver.query(
      "SELECT global_position FROM eventing_checkpoints WHERE projection_name = 'balances'",
      [],
    )[0].int64(0),
    1L,
  )
  assert_eq(
    reopened.driver.query(
      "SELECT stream_version FROM eventing_snapshots WHERE stream_id = 'account-42'",
      [],
    )[0].int64(0),
    1L,
  )

  // DELETE journal mode with custom busy_timeout.
  let del_path = SqliteFilePath("\{dir}/delete.sqlite")
  let del_cfg = SqliteConfig::file(
    del_path,
    clock=clock.clock(),
    journal_mode=Delete,
  ).with_busy_timeout(BusyTimeout(1200))
  let del_db = SqliteDatabase::open(del_cfg)
  defer del_db.close()
  assert_eq(del_db.driver.query("PRAGMA foreign_keys", [])[0].int(0), 1)
  assert_eq(del_db.driver.query("PRAGMA busy_timeout", [])[0].int(0), 1200)
  assert_eq(
    del_db.driver.query("PRAGMA journal_mode", [])[0].text(0).to_lower(),
    "delete",
  )
  assert_eq(del_db.driver.query("PRAGMA user_version", [])[0].int(0), 1)
}

///|
async test "native file-backed open rejects unsupported user_version without modifying database" {
  let dir = @fs.tmpdir(prefix="eventing-sqlite-version-guard")
  defer @fs.rmdir(dir, recursive=true)
  let raw_path = "\{dir}/future.sqlite"

  // Prepare an existing SQLite file at user_version = 2 in DELETE mode with a sentinel table.
  let seed = @moonsqlite.SqliteDriver::open(raw_path)
  seed.query("PRAGMA journal_mode = DELETE", []) |> ignore
  seed.execute("CREATE TABLE legacy_marker (id INTEGER PRIMARY KEY) STRICT", [])
  |> ignore
  seed.execute("INSERT INTO legacy_marker (id) VALUES (7)", []) |> ignore
  seed.execute("PRAGMA user_version = 2", []) |> ignore
  seed.close()

  let clock = @testing.FakeClock(initial=@eventing.Timestamp(30_000L))
  let cfg = SqliteConfig::file(SqliteFilePath(raw_path), clock=clock.clock())
  let open_err : SqliteOpenError? = try {
    ignore(SqliteDatabase::open(cfg))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(open_err, Some(UnsupportedSchemaVersion(found=2, max_supported=1)))

  // Re-inspect the database file: journal_mode, tables, and user_version must remain untouched.
  let check = @moonsqlite.SqliteDriver::open(raw_path)
  defer check.close()
  assert_eq(check.query("PRAGMA user_version", [])[0].int(0), 2)
  assert_eq(
    check.query("PRAGMA journal_mode", [])[0].text(0).to_lower(),
    "delete",
  )
  let eventing_tables = check.query(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'eventing_%'",
    [],
  )
  assert_eq(eventing_tables.length(), 0)
  assert_eq(check.query("SELECT id FROM legacy_marker", [])[0].int(0), 7)
}
