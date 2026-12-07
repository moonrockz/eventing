///|
fn make_event(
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
async fn[S : @eventing.EventStore] trait_append_typed(
  store : S,
  stream_id : @eventing.StreamId,
  expected : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  store.append(stream_id, expected, events, stream_type~)
}

///|
async fn[S : @eventing.EventStore] trait_read_stream(
  store : S,
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_stream(stream_id, options~)
}

///|
async fn[S : @eventing.EventStore] trait_read_all(
  store : S,
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_all(options~)
}

///|
async fn[S : @eventing.CheckpointStore] trait_checkpoint_round_trip(
  store : S,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> (@eventing.GlobalPosition?, @eventing.GlobalPosition?) raise @eventing.EventStoreError {
  let before = store.load(projection)
  store.save(projection, position)
  let after = store.load(projection)
  (before, after)
}

///|
async fn[S : @eventing.SnapshotStore] trait_snapshot_round_trip(
  store : S,
  snapshot : @eventing.Snapshot,
) -> (@eventing.Snapshot?, @eventing.Snapshot?) raise @eventing.EventStoreError {
  let before = store.load(snapshot.stream_id())
  store.save(snapshot)
  let after = store.load(snapshot.stream_id())
  (before, after)
}

///|
test "InMemoryEventStore read_stream supports Forward and Backward pagination and bounds" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-page")
  let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_event("e-1", "account.evt", 1),
    make_event("e-2", "account.evt", 2),
    make_event("e-3", "account.evt", 3),
    make_event("e-4", "account.evt", 4),
    make_event("e-5", "account.evt", 5),
  ]
  ignore(store.append_sync(stream_id, NoStream, batch))
  // Forward pagination by BatchSize(2) without gaps or duplicates.
  let f1 = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(batch_size=@eventing.BatchSize(2)),
  )
  assert_eq(f1.map(e => e.stream_version().to_int64()), [1L, 2L])
  let f2 = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=f1[1].stream_version().next(),
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(f2.map(e => e.stream_version().to_int64()), [3L, 4L])
  let f3 = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=f2[1].stream_version().next(),
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(f3.map(e => e.stream_version().to_int64()), [5L])
  let f4 = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=f3[0].stream_version().next(),
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(f4.length(), 0)
  // Huge from_version beyond head returns empty in Forward mode without truncation.
  let max_ver = @eventing.StreamVersion(9223372036854775807L)
  assert_eq(
    store
    .read_stream_sync(
      stream_id,
      options=@eventing.ReadStreamOptions(from_version=max_ver),
    )
    .length(),
    0,
  )
  // Backward full read.
  let b_all = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(direction=Backward),
  )
  assert_eq(b_all.map(e => e.stream_version().to_int64()), [5L, 4L, 3L, 2L, 1L])
  // Backward read from version 4 with batch_size 2 returns [4, 3].
  let b_mid = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(4L),
      direction=Backward,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(b_mid.map(e => e.stream_version().to_int64()), [4L, 3L])
  // Backward read from version 2 with batch_size 5 returns [2, 1].
  let b_tail = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(2L),
      direction=Backward,
      batch_size=@eventing.BatchSize(5),
    ),
  )
  assert_eq(b_tail.map(e => e.stream_version().to_int64()), [2L, 1L])
  // Backward read with huge from_version starts from stream head safely.
  let b_max = store.read_stream_sync(
    stream_id,
    options=@eventing.ReadStreamOptions(
      from_version=max_ver,
      direction=Backward,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(b_max.map(e => e.stream_version().to_int64()), [5L, 4L])
  // Async trait read_stream observes identical Backward slice.
  let async_b_mid = @testing.run_async_now(() => {
    trait_read_stream(
      store,
      stream_id,
      @eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(4L),
        direction=Backward,
        batch_size=@eventing.BatchSize(2),
      ),
    )
  })
  assert_eq(async_b_mid, b_mid)
}

///|
test "InMemoryEventStore read_all preserves global order, filters by StreamType, and paginates" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  assert_eq(store.read_all_sync().length(), 0)
  let account_type = @eventing.StreamType("account")
  let ledger_type = @eventing.StreamType("ledger")
  let stream_a1 = @eventing.StreamId("account-1")
  let stream_l1 = @eventing.StreamId("ledger-1")
  let stream_a2 = @eventing.StreamId("account-2")
  let stream_u1 = @eventing.StreamId("untyped-1")
  // Interleave appends across streams and categories.
  ignore(
    store.append_sync(
      stream_a1,
      NoStream,
      [make_event("a1-1", "account.opened", 100)],
      stream_type=account_type,
    ),
  )
  clock.advance(100L)
  ignore(
    store.append_sync(
      stream_l1,
      NoStream,
      [make_event("l1-1", "ledger.posted", 100)],
      stream_type=ledger_type,
    ),
  )
  clock.advance(100L)
  // Omitting stream_type on existing typed stream preserves its StreamType.
  ignore(
    store.append_sync(stream_a1, Exact(@eventing.StreamVersion::first()), [
      make_event("a1-2", "account.deposited", 50),
    ]),
  )
  clock.advance(100L)
  ignore(
    store.append_sync(stream_u1, NoStream, [make_event("u1-1", "audit.note", 1)]),
  )
  clock.advance(100L)
  ignore(
    store.append_sync(
      stream_a2,
      NoStream,
      [make_event("a2-1", "account.opened", 200)],
      stream_type=account_type,
    ),
  )
  // Full global log preserves commit order 1..=5.
  let all = store.read_all_sync()
  assert_eq(all.map(e => e.global_position().to_int64()), [1L, 2L, 3L, 4L, 5L])
  assert_eq(all.map(e => e.event_id().as_string()), [
    "a1-1", "l1-1", "a1-2", "u1-1", "a2-1",
  ])
  // Inherited stream_type is preserved on a1-2.
  assert_eq(all[2].stream_type(), Some(account_type))
  assert_eq(all[3].stream_type(), None)
  // Filtered pagination by StreamType("account") with BatchSize(2).
  let p1 = store.read_all_sync(
    options=@eventing.ReadAllOptions(
      stream_type=account_type,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(p1.map(e => e.event_id().as_string()), ["a1-1", "a1-2"])
  assert_eq(p1.map(e => e.global_position().to_int64()), [1L, 3L])
  let p2 = store.read_all_sync(
    options=@eventing.ReadAllOptions(
      after_position=p1[1].global_position(),
      stream_type=account_type,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(p2.map(e => e.event_id().as_string()), ["a2-1"])
  assert_eq(p2.map(e => e.global_position().to_int64()), [5L])
  let p3 = store.read_all_sync(
    options=@eventing.ReadAllOptions(
      after_position=p2[0].global_position(),
      stream_type=account_type,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  assert_eq(p3.length(), 0)
  // Huge after_position beyond end returns empty safely.
  let max_pos = @eventing.GlobalPosition(9223372036854775807L)
  assert_eq(
    store
    .read_all_sync(options=@eventing.ReadAllOptions(after_position=max_pos))
    .length(),
    0,
  )
  // Async trait read_all matches sync read_all identically.
  let async_accounts = @testing.run_async_now(() => {
    trait_read_all(store, @eventing.ReadAllOptions(stream_type=account_type))
  })
  assert_eq(async_accounts.map(e => e.event_id().as_string()), [
    "a1-1", "a1-2", "a2-1",
  ])
}

///|
test "InMemoryEventStore enforces StreamType consistency and global EventId uniqueness" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(2_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let account_type = @eventing.StreamType("account")
  let ledger_type = @eventing.StreamType("ledger")
  let stream_a = @eventing.StreamId("account-1")
  let stream_b = @eventing.StreamId("account-2")
  let stream_untyped = @eventing.StreamId("raw-1")
  let e1 = make_event("shared-evt-1", "account.opened", 10)
  let e2 = make_event("evt-2", "account.deposited", 20)
  ignore(store.append_sync(stream_a, NoStream, [e1], stream_type=account_type))
  // Reusing the same EventId on a different stream fails with DuplicateEventId and writes nothing.
  try
    store.append_sync(stream_b, NoStream, [e1], stream_type=account_type)
  catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id=s, event_id=id) => {
      assert_eq(s, stream_b)
      assert_eq(id, @eventing.EventId("shared-evt-1"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected cross-stream duplicate EventId to fail")
  }
  assert_eq(store.stream_version_sync(stream_b), None)
  assert_eq(store.read_all_sync().length(), 1)
  // Supplying a contradictory StreamType on an existing typed stream raises InvalidStream.
  try
    store.append_sync(
      stream_a,
      Exact(@eventing.StreamVersion::first()),
      [e2],
      stream_type=ledger_type,
    )
  catch {
    @eventing.EventStoreError::InvalidStream(stream_id=s, reason=_) =>
      assert_eq(s, stream_a)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected conflicting StreamType to raise InvalidStream")
  }
  assert_eq(
    store.stream_version_sync(stream_a),
    Some(@eventing.StreamVersion::first()),
  )
  // Supplying a StreamType on an existing untyped stream raises InvalidStream.
  ignore(store.append_sync(stream_untyped, NoStream, [e2]))
  try
    store.append_sync(
      stream_untyped,
      Exact(@eventing.StreamVersion::first()),
      [make_event("evt-3", "raw.next", 30)],
      stream_type=account_type,
    )
  catch {
    @eventing.EventStoreError::InvalidStream(stream_id=s, reason=_) =>
      assert_eq(s, stream_untyped)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected adding StreamType to untyped stream to fail")
  }
  // Empty append with mismatching ExpectedVersion raises ConcurrencyConflict.
  try store.append_sync(stream_a, NoStream, []) catch {
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id=s,
      expected=NoStream,
      actual=Some(v),
    ) => {
      assert_eq(s, stream_a)
      assert_eq(v, @eventing.StreamVersion::first())
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected empty append with NoStream on existing stream to fail")
  }
  // Empty append on an absent stream leaves it absent with None coordinates even when other streams exist.
  let empty_absent = store.append_sync(
    stream_b,
    NoStream,
    [],
    stream_type=account_type,
  )
  assert_eq(empty_absent.next_expected_version(), None)
  assert_eq(empty_absent.last_global_position(), None)
  assert_eq(empty_absent.recorded_events().length(), 0)
  assert_eq(store.stream_version_sync(stream_b), None)
  // Empty append on an existing stream reports that stream's own last global position, not another stream's.
  let empty_existing = store.append_sync(
    stream_a,
    Exact(@eventing.StreamVersion::first()),
    [],
  )
  assert_eq(
    empty_existing.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  assert_eq(
    empty_existing.last_global_position(),
    Some(@eventing.GlobalPosition::first()),
  )
  assert_eq(empty_existing.recorded_events().length(), 0)
}

///|
test "InMemoryEventStore idempotent retry works for Exact(v) even after later appends and preserves timestamps" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(50_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-retry")
  let account_type = @eventing.StreamType("account")
  let e1 = make_event("r-1", "account.opened", 100)
  let e2 = make_event("r-2", "account.deposited", 25)
  let e3 = make_event("r-3", "account.deposited", 50)
  let e4 = make_event("r-4", "account.deposited", 75)
  ignore(store.append_sync(stream_id, NoStream, [e1], stream_type=account_type))
  clock.advance(1_000L)
  let second = store.append_sync(
    stream_id,
    Exact(@eventing.StreamVersion::first()),
    [e2, e3],
    stream_type=account_type,
  )
  clock.advance(1_000L)
  ignore(store.append_sync(stream_id, Exact(@eventing.StreamVersion(3L)), [e4]))
  clock.advance(5_000L)
  // Retry of [e2, e3] at Exact(1) after e4 was already appended still returns exact original result.
  let retry = store.append_sync(
    stream_id,
    Exact(@eventing.StreamVersion::first()),
    [e2, e3],
    stream_type=account_type,
  )
  assert_eq(retry, second)
  assert_eq(
    retry.recorded_events()[0].recorded_at(),
    @eventing.Timestamp(51_000L),
  )
  assert_eq(store.read_stream_sync(stream_id).length(), 4)
  // Retrying with a contradictory StreamType is rejected as InvalidStream.
  try
    store.append_sync(
      stream_id,
      Exact(@eventing.StreamVersion::first()),
      [e2, e3],
      stream_type=@eventing.StreamType("ledger"),
    )
  catch {
    @eventing.EventStoreError::InvalidStream(stream_id=s, reason=_) =>
      assert_eq(s, stream_id)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected retry with conflicting StreamType to fail")
  }
}

///|
test "InMemoryEventStore determinism and read_all JSON payload isolation" {
  let clock1 = @testing.FakeClock(initial=@eventing.Timestamp(77_000L))
  let clock2 = @testing.FakeClock(initial=@eventing.Timestamp(77_000L))
  let store1 = @memory.InMemoryEventStore(clock=clock1.clock())
  let store2 = @memory.InMemoryEventStore(clock=clock2.clock())
  let s1 = @eventing.StreamId("acc-1")
  let s2 = @eventing.StreamId("acc-2")
  let st = @eventing.StreamType("account")
  let e1 = make_event("det-1", "account.opened", 10)
  let e2 = make_event("det-2", "account.opened", 20)
  ignore(store1.append_sync(s1, NoStream, [e1], stream_type=st))
  ignore(store2.append_sync(s1, NoStream, [e1], stream_type=st))
  clock1.advance(250L)
  clock2.advance(250L)
  ignore(store1.append_sync(s2, NoStream, [e2], stream_type=st))
  ignore(store2.append_sync(s2, NoStream, [e2], stream_type=st))
  assert_eq(store1.read_all_sync(), store2.read_all_sync())
  // Mutating JSON returned from read_all_sync cannot mutate stored history.
  let read1 = store1.read_all_sync()
  match read1[0].data() {
    @eventing.Payload::Json(Object(m)) => m["amount"] = Json::number(9999.0)
    _ => fail("expected JSON object")
  }
  assert_eq(
    store1.read_all_sync()[0].data(),
    @eventing.Payload::Json({ "amount": 10 }),
  )
  // Async trait append and sync read observe identical state.
  let async_res = @testing.run_async_now(() => {
    trait_append_typed(
      store1,
      s1,
      Exact(@eventing.StreamVersion::first()),
      [make_event("det-3", "account.deposited", 5)],
      Some(st),
    )
  })
  assert_eq(
    async_res.last_global_position(),
    Some(@eventing.GlobalPosition(3L)),
  )
  assert_eq(store1.read_all_sync().length(), 3)
  assert_eq(store1.read_all_sync()[2].stream_type(), Some(st))
}

///|
test "InMemoryCheckpointStore sync and async parity, overwrite, and key isolation" {
  let store = @memory.InMemoryCheckpointStore()
  let proj_a = @eventing.ProjectionName("balance-view")
  let proj_b = @eventing.ProjectionName("audit-log")
  assert_eq(store.load_sync(proj_a), None)
  assert_eq(store.load_sync(proj_b), None)
  store.save_sync(proj_a, @eventing.GlobalPosition(5L))
  assert_eq(store.load_sync(proj_a), Some(@eventing.GlobalPosition(5L)))
  assert_eq(store.load_sync(proj_b), None)
  // Overwrite updates only the target projection.
  store.save_sync(proj_a, @eventing.GlobalPosition(12L))
  assert_eq(store.load_sync(proj_a), Some(@eventing.GlobalPosition(12L)))
  assert_eq(store.load_sync(proj_b), None)
  // Async trait operations share exact same state as sync methods.
  let (before_b, after_b) = @testing.run_async_now(() => {
    trait_checkpoint_round_trip(store, proj_b, @eventing.GlobalPosition(3L))
  })
  assert_eq(before_b, None)
  assert_eq(after_b, Some(@eventing.GlobalPosition(3L)))
  assert_eq(store.load_sync(proj_b), Some(@eventing.GlobalPosition(3L)))
  assert_eq(store.load_sync(proj_a), Some(@eventing.GlobalPosition(12L)))
}

///|
test "InMemorySnapshotStore sync and async parity, overwrite, key isolation, and payload isolation" {
  let store = @memory.InMemorySnapshotStore()
  let stream_a = @eventing.StreamId("account-1")
  let stream_b = @eventing.StreamId("account-2")
  assert_eq(store.load_sync(stream_a), None)
  assert_eq(store.load_sync(stream_b), None)
  let raw_obj : Map[String, Json] = Map([("balance", Json::number(100.0))])
  let snap_a_v10 = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(10L),
    schema_version=@eventing.SchemaVersion::first(),
    payload=@eventing.Payload::Json(Json::object(raw_obj)),
    recorded_at=@eventing.Timestamp(10_000L),
  )
  store.save_sync(snap_a_v10)
  // Mutating input map after save cannot affect stored snapshot.
  raw_obj["balance"] = Json::number(0.0)
  guard store.load_sync(stream_a) is Some(loaded_v10) else {
    fail("expected snapshot for stream_a")
  }
  assert_eq(loaded_v10.stream_version(), @eventing.StreamVersion(10L))
  assert_eq(loaded_v10.payload(), @eventing.Payload::Json({ "balance": 100 }))
  assert_eq(store.load_sync(stream_b), None)
  // Mutating output payload cannot affect stored snapshot.
  match loaded_v10.payload() {
    @eventing.Payload::Json(Object(m)) => m["balance"] = Json::number(999.0)
    _ => fail("expected JSON object")
  }
  assert_eq(
    store.load_sync(stream_a).unwrap().payload(),
    @eventing.Payload::Json({ "balance": 100 }),
  )
  // Saving a newer snapshot replaces the previous snapshot for the same stream.
  let snap_a_v20 = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(20L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Json({ "balance": 350 }),
    recorded_at=@eventing.Timestamp(20_000L),
  )
  store.save_sync(snap_a_v20)
  assert_eq(store.load_sync(stream_a), Some(snap_a_v20))
  // Async trait operations share exact same state as sync methods and isolate streams.
  let ct = @eventing.ContentType("application/octet-stream")
  let snap_b = @eventing.Snapshot(
    stream_id=stream_b,
    stream_version=@eventing.StreamVersion(3L),
    payload=@eventing.Payload::Binary(b"\x01\x02", content_type=ct),
    recorded_at=@eventing.Timestamp(30_000L),
  )
  let (before_b, after_b) = @testing.run_async_now(() => {
    trait_snapshot_round_trip(store, snap_b)
  })
  assert_eq(before_b, None)
  assert_eq(after_b, Some(snap_b))
  assert_eq(store.load_sync(stream_b), Some(snap_b))
  assert_eq(store.load_sync(stream_a), Some(snap_a_v20))
}
