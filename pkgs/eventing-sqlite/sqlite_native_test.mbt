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
