///|
test "SqliteFilePath accepts valid paths and preserves text" {
  let valid_paths : ReadOnlyArray[String] = [
    "bank.sqlite", "./data/bank.sqlite", "/var/lib/eventing/bank.sqlite", "/tmp/my app/bank.sqlite",
    "a~z.db", "not:memory:", ":memory:.sqlite", "x",
  ]
  for raw in valid_paths {
    let parsed = @sqlite.SqliteFilePath(raw)
    assert_eq(parsed.as_string(), raw)
    assert_eq(Show::to_string(parsed), raw)
  }
  let p1 = @sqlite.SqliteFilePath("a.sqlite")
  let p2 = @sqlite.SqliteFilePath("a.sqlite")
  let p3 = @sqlite.SqliteFilePath("b.sqlite")
  assert_eq(p1, p2)
  assert_true(p1 != p3)
  assert_true(p1 < p3)
}

///|
test "SqliteFilePath rejects empty, whitespace, control characters, and reserved :memory:" {
  let empty_err : @sqlite.SqliteConfigError? = try {
    ignore(@sqlite.SqliteFilePath(""))
    None
  } catch {
    err => Some(err)
  }
  assert_true(empty_err is Some(EmptyPath))

  let whitespace_cases : ReadOnlyArray[String] = [
    " ", "   ", " bank.sqlite", "bank.sqlite ", " bank.sqlite ",
  ]
  for raw in whitespace_cases {
    let err : @sqlite.SqliteConfigError? = try {
      ignore(@sqlite.SqliteFilePath(raw))
      None
    } catch {
      e => Some(e)
    }
    match err {
      Some(InvalidPathWhitespace(input~)) => assert_eq(input, raw)
      _ => fail("expected InvalidPathWhitespace for input '\{raw}'")
    }
  }

  let control_cases : ReadOnlyArray[String] = [
    "\u{00}", "bank\u{00}.sqlite", "bank\u{07}.sqlite", "bank\u{1f}.sqlite", "bank\u{7f}.sqlite",
    "\tbank.sqlite", "bank\n.sqlite", "bank.sqlite\r",
  ]
  for raw in control_cases {
    let err : @sqlite.SqliteConfigError? = try {
      ignore(@sqlite.SqliteFilePath(raw))
      None
    } catch {
      e => Some(e)
    }
    match err {
      Some(InvalidPathControlChar(input~)) => assert_eq(input, raw)
      _ => fail("expected InvalidPathControlChar for control input")
    }
  }

  let mem_err : @sqlite.SqliteConfigError? = try {
    ignore(@sqlite.SqliteFilePath(":memory:"))
    None
  } catch {
    err => Some(err)
  }
  assert_true(mem_err is Some(ReservedMemoryPath))
}

///|
test "BusyTimeout enforces lower and upper bounds" {
  assert_eq(@sqlite.BusyTimeout::default().millis(), 5000)
  let via_trait : @sqlite.BusyTimeout = Default::default()
  assert_eq(via_trait.millis(), 5000)
  assert_eq(@sqlite.BusyTimeout(0).millis(), 0)
  assert_eq(@sqlite.BusyTimeout(3_600_000).millis(), 3_600_000)
  let neg : @sqlite.SqliteConfigError? = try {
    ignore(@sqlite.BusyTimeout(-1))
    None
  } catch {
    err => Some(err)
  }
  assert_true(neg is Some(NegativeBusyTimeout(millis=-1)))
  let over : @sqlite.SqliteConfigError? = try {
    ignore(@sqlite.BusyTimeout(3_600_001))
    None
  } catch {
    err => Some(err)
  }
  assert_true(
    over is Some(BusyTimeoutTooLarge(millis=3_600_001, max_millis=3_600_000)),
  )
}

///|
test "SqliteConfig separates in-memory and file storage modes immutably" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let mem_cfg = @sqlite.SqliteConfig::in_memory(clock=clock.clock())
  assert_eq(mem_cfg.storage(), @sqlite.SqliteStorage::Memory)
  assert_eq(mem_cfg.busy_timeout(), @sqlite.BusyTimeout::default())
  assert_eq(mem_cfg.clock().now(), @eventing.Timestamp(1_000L))

  let updated_mem = mem_cfg.with_busy_timeout(@sqlite.BusyTimeout(1234))
  assert_eq(mem_cfg.busy_timeout().millis(), 5000)
  assert_eq(updated_mem.busy_timeout().millis(), 1234)
  assert_eq(updated_mem.storage(), @sqlite.SqliteStorage::Memory)

  let path = @sqlite.SqliteFilePath("bank.sqlite")
  let wal_cfg = @sqlite.SqliteConfig::file(path, clock=clock.clock())
  assert_eq(
    wal_cfg.storage(),
    @sqlite.SqliteStorage::File(
      path~,
      journal_mode=@sqlite.FileJournalMode::Wal,
    ),
  )
  assert_eq(wal_cfg.busy_timeout().millis(), 5000)

  let del_cfg = @sqlite.SqliteConfig::file(
    path,
    clock=clock.clock(),
    journal_mode=Delete,
  ).with_busy_timeout(@sqlite.BusyTimeout(750))
  assert_eq(
    del_cfg.storage(),
    @sqlite.SqliteStorage::File(
      path~,
      journal_mode=@sqlite.FileJournalMode::Delete,
    ),
  )
  assert_eq(del_cfg.busy_timeout().millis(), 750)
}

///|
async fn append_events(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
  expected : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  store.append(stream_id, expected, events, stream_type~)
}

///|
async fn read_stream_events(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_stream(stream_id, options~)
}

///|
async fn read_all_events(
  store : &@eventing.EventStore,
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_all(options~)
}

///|
async fn get_stream_version(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  store.stream_version(stream_id)
}

///|
async test "in-memory SQLite tracer appends and reads JSON and binary events" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let timeout = @sqlite.BusyTimeout(2500)
  let config = @sqlite.SqliteConfig::in_memory(clock=clock.clock()).with_busy_timeout(
    timeout,
  )
  let db = @sqlite.SqliteDatabase::open(config)
  defer db.close()
  assert_false(db.is_closed())
  let store = db.event_store()
  let stream = @eventing.StreamId("account-42")
  let account_type = @eventing.StreamType("account")
  let metadata = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(@eventing.CorrelationId("corr-1")))
    .with_causation_id(Some(@eventing.CausationId("cause-1")))
    .with_custom("tenant", "acme")
  let binary_ct = @eventing.ContentType("application/octet-stream")
  let proposed : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("evt-1"),
      event_type=@eventing.EventType("account.opened.v1"),
      payload=@eventing.Payload::Json({ "balance": 100 }),
      metadata~,
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("evt-2"),
      event_type=@eventing.EventType("account.snapshot.raw.v1"),
      schema_version=@eventing.SchemaVersion(2),
      payload=@eventing.Payload::Binary(b"\x01\x02\x03", content_type=binary_ct),
    ),
  ]
  let append_res = append_events(
    store,
    stream,
    NoStream,
    proposed,
    Some(account_type),
  )
  assert_eq(append_res.stream_id(), stream)
  assert_eq(
    append_res.next_expected_version(),
    Some(@eventing.StreamVersion(2L)),
  )
  assert_eq(
    append_res.last_global_position(),
    Some(@eventing.GlobalPosition(2L)),
  )
  assert_eq(append_res.recorded_events().length(), 2)
  assert_eq(
    get_stream_version(store, stream),
    Some(@eventing.StreamVersion(2L)),
  )

  let forward = read_stream_events(store, stream, @eventing.ReadStreamOptions())
  assert_eq(forward.length(), 2)
  assert_eq(forward[0].event_id(), @eventing.EventId("evt-1"))
  assert_eq(forward[0].stream_type(), Some(account_type))
  assert_eq(forward[0].metadata(), metadata)
  assert_eq(forward[0].data(), @eventing.Payload::Json({ "balance": 100 }))
  assert_eq(forward[1].event_id(), @eventing.EventId("evt-2"))
  assert_eq(forward[1].schema_version(), @eventing.SchemaVersion(2))
  assert_eq(
    forward[1].data(),
    @eventing.Payload::Binary(b"\x01\x02\x03", content_type=binary_ct),
  )

  let all = read_all_events(
    store,
    @eventing.ReadAllOptions(stream_type=account_type),
  )
  assert_eq(all.length(), 2)
  assert_eq(all[0].global_position(), @eventing.GlobalPosition(1L))
  assert_eq(all[1].global_position(), @eventing.GlobalPosition(2L))
}

///|
async test "BEGIN IMMEDIATE append normalizes conflicts, duplicate EventIds, and closed state" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(5_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  let store = db.event_store()
  let stream_a = @eventing.StreamId("account-1")
  let stream_b = @eventing.StreamId("account-2")
  let evt_1 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-shared"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 50 }),
  )
  ignore(append_events(store, stream_a, NoStream, [evt_1], None))

  // Stale ExpectedVersion rolls back with ConcurrencyConflict.
  let other_evt = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-other"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 75 }),
  )
  let conflict : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream_a, NoStream, [other_evt], None))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    conflict,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream_a,
        expected=NoStream,
        actual=Some(@eventing.StreamVersion::first()),
      ),
    ),
  )

  // Reusing an existing EventId on another stream triggers code 2067 -> DuplicateEventId.
  let dup : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream_b, NoStream, [evt_1], None))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    dup,
    Some(
      @eventing.EventStoreError::DuplicateEventId(
        stream_id=stream_b,
        event_id=@eventing.EventId("evt-shared"),
      ),
    ),
  )
  assert_eq(get_stream_version(store, stream_b), None)

  // Closing twice is idempotent and every subsequent store operation raises StorageError.
  db.close()
  db.close()
  assert_true(db.is_closed())

  let version_after_close = try {
    ignore(get_stream_version(store, stream_a))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(version_after_close)

  let append_after_close = try {
    ignore(append_events(store, stream_b, NoStream, [other_evt], None))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(append_after_close)

  let read_stream_after_close = try {
    ignore(read_stream_events(store, stream_a, @eventing.ReadStreamOptions()))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(read_stream_after_close)

  let read_all_after_close = try {
    ignore(read_all_events(store, @eventing.ReadAllOptions()))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(read_all_after_close)
}
