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

///|
fn make_json_event(
  id : String,
  event_type : String,
  amount : Int32,
) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType(event_type),
    payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
  )
}

///|
async test "ExpectedVersion variants, empty batches, StreamType inheritance/conflicts, and atomic rollback" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store = db.event_store()
  let stream = @eventing.StreamId("account-occ")
  let untyped_stream = @eventing.StreamId("audit-untyped")
  let any_stream = @eventing.StreamId("account-any")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")
  let v1 = @eventing.StreamVersion::first()
  let v2 = @eventing.StreamVersion(2L)
  let v3 = @eventing.StreamVersion(3L)
  let v4 = @eventing.StreamVersion(4L)

  // Absent stream version is None.
  assert_eq(get_stream_version(store, stream), None)

  // Empty batch on absent stream with NoStream or Any succeeds without creating stream.
  let empty_ns = append_events(store, stream, NoStream, [], Some(account_type))
  assert_eq(empty_ns.stream_id(), stream)
  assert_eq(empty_ns.next_expected_version(), None)
  assert_eq(empty_ns.last_global_position(), None)
  assert_eq(empty_ns.recorded_events().length(), 0)
  assert_eq(get_stream_version(store, stream), None)

  let empty_any = append_events(store, stream, Any, [], None)
  assert_eq(empty_any.next_expected_version(), None)
  assert_eq(empty_any.last_global_position(), None)
  assert_eq(get_stream_version(store, stream), None)

  // Empty or non-empty batch with StreamExists or Exact(1) fails on absent stream.
  let exists_absent : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream, StreamExists, [], None))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    exists_absent,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream,
        expected=StreamExists,
        actual=None,
      ),
    ),
  )

  let exact_absent_evt = make_json_event(
    "e-fail-absent", "account.opened.v1", 10,
  )
  let exact_absent : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream,
        Exact(v1),
        [exact_absent_evt],
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    exact_absent,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream,
        expected=Exact(v1),
        actual=None,
      ),
    ),
  )

  // Create stream with NoStream, then verify empty batch with NoStream fails while Exact(1) succeeds.
  let res1 = append_events(
    store,
    stream,
    NoStream,
    [make_json_event("occ-1", "account.opened.v1", 100)],
    Some(account_type),
  )
  assert_eq(res1.next_expected_version(), Some(v1))
  let pos1 = res1.last_global_position()
  assert_true(pos1 is Some(_))

  let empty_ns_existing : @eventing.EventStoreError? = try {
    ignore(append_events(store, stream, NoStream, [], Some(account_type)))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    empty_ns_existing,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream,
        expected=NoStream,
        actual=Some(v1),
      ),
    ),
  )

  let empty_exact_existing = append_events(store, stream, Exact(v1), [], None)
  assert_eq(empty_exact_existing.next_expected_version(), Some(v1))
  assert_eq(empty_exact_existing.last_global_position(), pos1)
  assert_eq(empty_exact_existing.recorded_events().length(), 0)

  // Appending to existing typed stream with stream_type=None inherits existing StreamType.
  let res2 = append_events(
    store,
    stream,
    Exact(v1),
    [make_json_event("occ-2", "account.deposited.v1", 50)],
    None,
  )
  assert_eq(res2.next_expected_version(), Some(v2))
  assert_eq(res2.recorded_events()[0].stream_type(), Some(account_type))

  // StreamExists and Any succeed on existing stream.
  let res3 = append_events(
    store,
    stream,
    StreamExists,
    [make_json_event("occ-3", "account.deposited.v1", 25)],
    Some(account_type),
  )
  assert_eq(res3.next_expected_version(), Some(v3))

  let res4 = append_events(
    store,
    stream,
    Any,
    [make_json_event("occ-4", "account.deposited.v1", 10)],
    None,
  )
  assert_eq(res4.next_expected_version(), Some(v4))

  // Any also creates a brand-new stream.
  let res_any = append_events(
    store,
    any_stream,
    Any,
    [make_json_event("occ-any-1", "account.opened.v1", 5)],
    None,
  )
  assert_eq(res_any.next_expected_version(), Some(v1))

  // Conflicting StreamType on existing typed stream raises InvalidStream (including empty batch).
  let bad_type_evt = make_json_event("occ-bad-type", "account.deposited.v1", 1)
  let bad_type_err : @eventing.EventStoreError? = try {
    ignore(
      append_events(store, stream, Exact(v4), [bad_type_evt], Some(order_type)),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_true(
    bad_type_err
    is Some(@eventing.EventStoreError::InvalidStream(stream_id=s, ..)) &&
    s == stream,
  )
  assert_eq(get_stream_version(store, stream), Some(v4))

  // Existing untyped stream accepts None and rejects Some(stream_type) with InvalidStream.
  ignore(
    append_events(
      store,
      untyped_stream,
      NoStream,
      [make_json_event("untyped-1", "audit.logged.v1", 1)],
      None,
    ),
  )
  ignore(
    append_events(
      store,
      untyped_stream,
      Exact(v1),
      [make_json_event("untyped-2", "audit.logged.v1", 2)],
      None,
    ),
  )
  let add_type_evt = make_json_event("untyped-3", "audit.logged.v1", 3)
  let add_type_err : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        untyped_stream,
        Exact(v2),
        [add_type_evt],
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_true(
    add_type_err
    is Some(@eventing.EventStoreError::InvalidStream(stream_id=s, ..)) &&
    s == untyped_stream,
  )
  assert_eq(get_stream_version(store, untyped_stream), Some(v2))

  // Stale multi-event append rolls back atomically with zero rows inserted.
  let stale_batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("stale-1", "account.deposited.v1", 1),
    make_json_event("stale-2", "account.deposited.v1", 2),
  ]
  let stale_err : @eventing.EventStoreError? = try {
    ignore(
      append_events(store, stream, Exact(v1), stale_batch, Some(account_type)),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    stale_err,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream,
        expected=Exact(v1),
        actual=Some(v4),
      ),
    ),
  )
  assert_eq(get_stream_version(store, stream), Some(v4))
}

///|
async test "idempotent EventId retry, intra-batch and mid-batch duplicate rollback, and monotonic GlobalPosition" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store = db.event_store()
  let stream_a = @eventing.StreamId("account-idem-a")
  let stream_b = @eventing.StreamId("account-idem-b")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")

  // Intra-batch duplicate EventId is rejected before any SQL insert.
  let intra_dup_batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("dup-batch", "account.opened.v1", 100),
    make_json_event("dup-batch", "account.deposited.v1", 50),
  ]
  let intra_dup : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream_a,
        NoStream,
        intra_dup_batch,
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    intra_dup,
    Some(
      @eventing.EventStoreError::DuplicateEventId(
        stream_id=stream_a,
        event_id=@eventing.EventId("dup-batch"),
      ),
    ),
  )
  assert_eq(get_stream_version(store, stream_a), None)

  // Initial NoStream commit of 2 events at t = 20_000.
  let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("idem-1", "account.opened.v1", 100),
    make_json_event("idem-2", "account.deposited.v1", 50),
  ]
  let first_res = append_events(
    store,
    stream_a,
    NoStream,
    batch1,
    Some(account_type),
  )
  assert_eq(first_res.recorded_events().length(), 2)
  assert_eq(
    first_res.recorded_events()[0].recorded_at(),
    @eventing.Timestamp(20_000L),
  )
  assert_eq(
    first_res.recorded_events()[1].recorded_at(),
    @eventing.Timestamp(20_000L),
  )

  // Advance clock and retry batch1 at NoStream -> returns identical original AppendResult.
  clock.advance(5_000L)
  let retry_ns = append_events(
    store,
    stream_a,
    NoStream,
    batch1,
    Some(account_type),
  )
  assert_eq(retry_ns, first_res)
  assert_eq(
    get_stream_version(store, stream_a),
    Some(@eventing.StreamVersion(2L)),
  )
  assert_eq(
    read_stream_events(store, stream_a, @eventing.ReadStreamOptions()).length(),
    2,
  )

  // Append batch2 at Exact(2), then batch3 at Exact(4).
  let batch2 : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("idem-3", "account.deposited.v1", 20),
    make_json_event("idem-4", "account.deposited.v1", 30),
  ]
  let second_res = append_events(
    store,
    stream_a,
    Exact(@eventing.StreamVersion(2L)),
    batch2,
    Some(account_type),
  )
  clock.advance(5_000L)
  let third_res = append_events(
    store,
    stream_a,
    Exact(@eventing.StreamVersion(4L)),
    [make_json_event("idem-5", "account.deposited.v1", 10)],
    Some(account_type),
  )
  assert_eq(
    third_res.next_expected_version(),
    Some(@eventing.StreamVersion(5L)),
  )

  // Retrying batch2 at Exact(2) AFTER batch3 committed (with stream_type=None) returns second_res.
  clock.advance(5_000L)
  let retry_exact = append_events(
    store,
    stream_a,
    Exact(@eventing.StreamVersion(2L)),
    batch2,
    None,
  )
  assert_eq(retry_exact, second_res)
  assert_eq(
    get_stream_version(store, stream_a),
    Some(@eventing.StreamVersion(5L)),
  )

  // Retrying a batch longer than the remaining committed slice (e.g. [idem-5, extra] at Exact(4))
  // fails as ConcurrencyConflict rather than matching a shorter prefix.
  let v4_ver = @eventing.StreamVersion(4L)
  let overlong_retry_batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("idem-5", "account.deposited.v1", 10),
    make_json_event("idem-6-missing", "account.deposited.v1", 5),
  ]
  let overlong_retry : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream_a,
        Exact(v4_ver),
        overlong_retry_batch,
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    overlong_retry,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream_a,
        expected=Exact(v4_ver),
        actual=Some(@eventing.StreamVersion(5L)),
      ),
    ),
  )

  // Retrying batch2 with a conflicting StreamType raises InvalidStream.
  let v2_ver = @eventing.StreamVersion(2L)
  let retry_bad_type : @eventing.EventStoreError? = try {
    ignore(
      append_events(store, stream_a, Exact(v2_ver), batch2, Some(order_type)),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_true(
    retry_bad_type
    is Some(@eventing.EventStoreError::InvalidStream(stream_id=s, ..)) &&
    s == stream_a,
  )

  // Mismatched EventId sequence at stale Exact(2) raises ConcurrencyConflict (not idempotent).
  let mismatch_batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("idem-3", "account.deposited.v1", 20),
    make_json_event("idem-different", "account.deposited.v1", 30),
  ]
  let mismatch_retry : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream_a,
        Exact(v2_ver),
        mismatch_batch,
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    mismatch_retry,
    Some(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id=stream_a,
        expected=Exact(@eventing.StreamVersion(2L)),
        actual=Some(@eventing.StreamVersion(5L)),
      ),
    ),
  )

  // Mid-batch DuplicateEventId (2nd event duplicates committed EventId) rolls back 1st event atomically
  // and subsequent committed events still receive strictly greater GlobalPosition values.
  let pos_before_rollback = third_res.last_global_position().unwrap()
  let mid_dup_batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_json_event("b-should-rollback", "account.opened.v1", 75),
    make_json_event("idem-1", "account.deposited.v1", 10),
  ]
  let mid_batch_dup : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream_b,
        NoStream,
        mid_dup_batch,
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    mid_batch_dup,
    Some(
      @eventing.EventStoreError::DuplicateEventId(
        stream_id=stream_b,
        event_id=@eventing.EventId("idem-1"),
      ),
    ),
  )
  assert_eq(get_stream_version(store, stream_b), None)
  assert_eq(
    read_stream_events(store, stream_b, @eventing.ReadStreamOptions()).length(),
    0,
  )

  // Valid append to stream_b after rollback gets strictly greater GlobalPosition than both earlier
  // committed events and the rolled-back AUTOINCREMENT allocation.
  let after_rollback = append_events(
    store,
    stream_b,
    NoStream,
    [make_json_event("b-committed", "account.opened.v1", 99)],
    Some(account_type),
  )
  let pos_after = after_rollback.last_global_position().unwrap()
  assert_true(pos_after > pos_before_rollback)

  // Same-stream tip duplicate EventId raises DuplicateEventId without mutating stream.
  let v5_ver = @eventing.StreamVersion(5L)
  let tip_dup_evt = make_json_event("idem-2", "account.deposited.v1", 1)
  let tip_dup : @eventing.EventStoreError? = try {
    ignore(
      append_events(
        store,
        stream_a,
        Exact(v5_ver),
        [tip_dup_evt],
        Some(account_type),
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    tip_dup,
    Some(
      @eventing.EventStoreError::DuplicateEventId(
        stream_id=stream_a,
        event_id=@eventing.EventId("idem-2"),
      ),
    ),
  )
  assert_eq(
    get_stream_version(store, stream_a),
    Some(@eventing.StreamVersion(5L)),
  )
}

///|
async test "read_stream Forward/Backward pagination and read_all ordering, after_position, and StreamType filter" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(30_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store = db.event_store()
  let acc1 = @eventing.StreamId("account-p-1")
  let acc2 = @eventing.StreamId("account-p-2")
  let ord1 = @eventing.StreamId("order-p-1")
  let aud1 = @eventing.StreamId("audit-p-1")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")

  // Empty store reads return [].
  assert_eq(
    read_stream_events(store, acc1, @eventing.ReadStreamOptions()).length(),
    0,
  )
  assert_eq(read_all_events(store, @eventing.ReadAllOptions()).length(), 0)

  // Append 5 events to acc1 in two batches with advancing clock, interleaved with order & untyped streams.
  ignore(
    append_events(
      store,
      acc1,
      NoStream,
      [
        make_json_event("a1-1", "account.opened.v1", 100),
        make_json_event("a1-2", "account.deposited.v1", 20),
        make_json_event("a1-3", "account.deposited.v1", 30),
      ],
      Some(account_type),
    ),
  )
  ignore(
    append_events(
      store,
      ord1,
      NoStream,
      [make_json_event("o1-1", "order.placed.v1", 50)],
      Some(order_type),
    ),
  )
  ignore(
    append_events(
      store,
      aud1,
      NoStream,
      [make_json_event("u1-1", "audit.logged.v1", 1)],
      None,
    ),
  )
  clock.advance(2_500L)
  ignore(
    append_events(
      store,
      acc1,
      Exact(@eventing.StreamVersion(3L)),
      [
        make_json_event("a1-4", "account.deposited.v1", 40),
        make_json_event("a1-5", "account.deposited.v1", 50),
      ],
      None,
    ),
  )
  ignore(
    append_events(
      store,
      acc2,
      NoStream,
      [make_json_event("a2-1", "account.opened.v1", 200)],
      Some(account_type),
    ),
  )

  // Forward pagination with batch_size=2 and from_version.
  let bs2 = @eventing.BatchSize(2)
  let f1 = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(batch_size=bs2),
  )
  let f2 = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(3L),
      batch_size=bs2,
    ),
  )
  let f3 = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(5L),
      batch_size=bs2,
    ),
  )
  let f_past = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(from_version=@eventing.StreamVersion(99L)),
  )
  assert_eq(f1.map(e => e.stream_version().to_int64()), [1L, 2L])
  assert_eq(f2.map(e => e.stream_version().to_int64()), [3L, 4L])
  assert_eq(f3.map(e => e.stream_version().to_int64()), [5L])
  assert_eq(f_past.length(), 0)
  // Clock timestamps: v1..v3 stamped at 30_000, v4..v5 stamped at 32_500.
  assert_eq(f1[0].recorded_at(), @eventing.Timestamp(30_000L))
  assert_eq(f2[0].recorded_at(), @eventing.Timestamp(30_000L))
  assert_eq(f2[1].recorded_at(), @eventing.Timestamp(32_500L))
  assert_eq(f3[0].recorded_at(), @eventing.Timestamp(32_500L))

  // Backward full read, clamped from_version, and backward pagination.
  let b_all = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(direction=Backward),
  )
  let b_clamped = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(99L),
      direction=Backward,
    ),
  )
  let b_from4 = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(4L),
      direction=Backward,
      batch_size=bs2,
    ),
  )
  let b_from2 = read_stream_events(
    store,
    acc1,
    @eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(2L),
      direction=Backward,
      batch_size=bs2,
    ),
  )
  assert_eq(b_all.map(e => e.stream_version().to_int64()), [5L, 4L, 3L, 2L, 1L])
  assert_eq(b_clamped.map(e => e.stream_version().to_int64()), [
    5L, 4L, 3L, 2L, 1L,
  ])
  assert_eq(b_from4.map(e => e.stream_version().to_int64()), [4L, 3L])
  assert_eq(b_from2.map(e => e.stream_version().to_int64()), [2L, 1L])

  // Global read_all ordering and exclusive after_position pagination.
  let all = read_all_events(store, @eventing.ReadAllOptions())
  assert_eq(all.map(e => e.event_id().as_string()), [
    "a1-1", "a1-2", "a1-3", "o1-1", "u1-1", "a1-4", "a1-5", "a2-1",
  ])
  for i in 1..<all.length() {
    assert_true(all[i - 1].global_position() < all[i].global_position())
  }

  let bs3 = @eventing.BatchSize(3)
  let g1 = read_all_events(store, @eventing.ReadAllOptions(batch_size=bs3))
  let g2 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=g1[g1.length() - 1].global_position(),
      batch_size=bs3,
    ),
  )
  let g3 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=g2[g2.length() - 1].global_position(),
      batch_size=bs3,
    ),
  )
  let g4 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=g3[g3.length() - 1].global_position(),
      batch_size=bs3,
    ),
  )
  assert_eq(g1.map(e => e.event_id().as_string()), ["a1-1", "a1-2", "a1-3"])
  assert_eq(g2.map(e => e.event_id().as_string()), ["o1-1", "u1-1", "a1-4"])
  assert_eq(g3.map(e => e.event_id().as_string()), ["a1-5", "a2-1"])
  assert_eq(g4.length(), 0)

  // StreamType filter + after_position pagination excludes order and untyped events.
  let acc_p1 = read_all_events(
    store,
    @eventing.ReadAllOptions(stream_type=account_type, batch_size=bs2),
  )
  let acc_p2 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=acc_p1[acc_p1.length() - 1].global_position(),
      stream_type=account_type,
      batch_size=bs2,
    ),
  )
  let acc_p3 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=acc_p2[acc_p2.length() - 1].global_position(),
      stream_type=account_type,
      batch_size=bs2,
    ),
  )
  let acc_p4 = read_all_events(
    store,
    @eventing.ReadAllOptions(
      after_position=acc_p3[acc_p3.length() - 1].global_position(),
      stream_type=account_type,
      batch_size=bs2,
    ),
  )
  assert_eq(acc_p1.map(e => e.event_id().as_string()), ["a1-1", "a1-2"])
  assert_eq(acc_p2.map(e => e.event_id().as_string()), ["a1-3", "a1-4"])
  assert_eq(acc_p3.map(e => e.event_id().as_string()), ["a1-5", "a2-1"])
  assert_eq(acc_p4.length(), 0)
}

///|
async test "JSON payloads are deep-copied and binary NUL/empty bytes round-trip losslessly" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(40_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store = db.event_store()
  let stream = @eventing.StreamId("account-deep-copy")
  let bin_ct = @eventing.ContentType("application/octet-stream")

  // Mutating caller-owned JSON collections after constructing ProposedEvent must not alter stored data.
  let nested_arr : Array[Json] = [Json::string("original")]
  let root_map : Map[String, Json] = Map([
    ("items", Json::array(nested_arr)),
    ("count", Json::number(1.0)),
  ])
  let proposed_json = @eventing.ProposedEvent(
    event_id=@eventing.EventId("dc-json"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json(Json::object(root_map)),
  )
  nested_arr.push(Json::string("mutated-after-construct"))
  root_map["count"] = Json::number(999.0)

  let bin_with_nul = Bytes::from_array([b'\x00', b'\x01', b'\x7F', b'\xFF'])
  let empty_bin = Bytes::from_array([])
  let res = append_events(
    store,
    stream,
    NoStream,
    [
      proposed_json,
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("dc-bin-nul"),
        event_type=@eventing.EventType("account.raw.v1"),
        payload=@eventing.Payload::Binary(bin_with_nul, content_type=bin_ct),
      ),
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("dc-bin-empty"),
        event_type=@eventing.EventType("account.raw.v1"),
        payload=@eventing.Payload::Binary(empty_bin, content_type=bin_ct),
      ),
    ],
    None,
  )

  // Mutating JSON inside AppendResult::recorded_events() must not affect AppendResult or store reads.
  let first_returned = res.recorded_events()
  match first_returned[0].data() {
    @eventing.Payload::Json(Object(m)) => {
      m["count"] = Json::number(777.0)
      match m.get("items") {
        Some(Array(a)) => a.push(Json::string("mutated-result"))
        _ => fail("expected items array")
      }
    }
    _ => fail("expected JSON object payload")
  }
  let expected_json : @eventing.Payload = @eventing.Payload::Json({
    "items": ["original"],
    "count": 1.0,
  })
  assert_eq(res.recorded_events()[0].data(), expected_json)

  // Mutating JSON returned by read_stream must not affect subsequent reads.
  let read1 = read_stream_events(store, stream, @eventing.ReadStreamOptions())
  assert_eq(read1.length(), 3)
  assert_eq(read1[0].data(), expected_json)
  assert_eq(
    read1[1].data(),
    @eventing.Payload::Binary(bin_with_nul, content_type=bin_ct),
  )
  assert_eq(
    read1[2].data(),
    @eventing.Payload::Binary(empty_bin, content_type=bin_ct),
  )
  match read1[0].data() {
    @eventing.Payload::Json(Object(m)) => m["count"] = Json::number(555.0)
    _ => fail("expected JSON object payload")
  }
  let read2 = read_all_events(store, @eventing.ReadAllOptions())
  assert_eq(read2[0].data(), expected_json)
}

///|
async test "concurrent async appends on the same SqliteDatabase serialize cleanly" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(50_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store = db.event_store()
  let contested = @eventing.StreamId("account-contested")
  let mut successes = 0
  let mut conflicts = 0

  @async.with_task_group(group => {
    for i in 0..<4 {
      group.spawn_bg(() => {
        try {
          ignore(
            append_events(
              store,
              contested,
              NoStream,
              [make_json_event("race-\{i}", "account.opened.v1", i)],
              None,
            ),
          )
          successes += 1
        } catch {
          @eventing.EventStoreError::ConcurrencyConflict(..) => conflicts += 1
          err => fail("unexpected error in concurrent append race: \{err}")
        }
      })
    }
  })

  assert_eq(successes, 1)
  assert_eq(conflicts, 3)
  assert_eq(
    get_stream_version(store, contested),
    Some(@eventing.StreamVersion::first()),
  )
}
