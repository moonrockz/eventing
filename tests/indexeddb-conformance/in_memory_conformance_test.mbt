///|
fn in_memory_idb_harness() -> @event-store-conformance.ConformanceHarness[
  @idb_core.IndexedDbEventStore[@idb_core.InMemoryIdbBackend],
  @idb_core.IndexedDbCheckpointStore[@idb_core.InMemoryIdbBackend],
  @idb_core.IndexedDbSnapshotStore[@idb_core.InMemoryIdbBackend],
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @idb_core.IndexedDbConfig(
      database=@idb_core.IndexedDbName("in-memory-conformance"),
      clock=clock.clock(),
    )
    let backend = @idb_core.InMemoryIdbBackend::open(config)
    let engine = @idb_core.IndexedDbEngine(backend~, config~)
    @event-store-conformance.ConformanceFixture(
      event_store=engine.event_store(),
      checkpoint_store=engine.checkpoint_store(),
      snapshot_store=engine.snapshot_store(),
      clock~,
      cleanup=() => engine.close(),
    )
  })
}

///|
test "IndexedDbEngine (InMemoryIdbBackend) passes all 7 shared Phase 1 conformance checks" {
  let closed_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @idb_core.IndexedDbConfig(
      database=@idb_core.IndexedDbName("in-memory-conformance-all"),
      clock=clock.clock(),
    )
    let backend = @idb_core.InMemoryIdbBackend::open(config)
    let engine = @idb_core.IndexedDbEngine(backend~, config~)
    @event-store-conformance.ConformanceFixture(
      event_store=engine.event_store(),
      checkpoint_store=engine.checkpoint_store(),
      snapshot_store=engine.snapshot_store(),
      clock~,
      cleanup=() => {
        engine.close()
        if engine.is_closed() {
          closed_count.val += 1
        }
      },
    )
  })
  @testing.run_async_now(() => {
    @event-store-conformance.run_all_conformance_checks(harness)
  })
  @expect.expect(closed_count.val).to_equal(7)
}

///|
test "IndexedDbEngine (InMemoryIdbBackend) skips untyped streams during StreamType-filtered read_all" {
  @testing.run_async_now(() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @idb_core.IndexedDbConfig(
      database=@idb_core.IndexedDbName("untyped-stream-test"),
      clock=clock.clock(),
    )
    let backend = @idb_core.InMemoryIdbBackend::open(config)
    let engine = @idb_core.IndexedDbEngine(backend~, config~)
    let es = engine.event_store()
    let untyped_ev = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-untyped-1"),
      event_type=@eventing.EventType("NoteAdded"),
      payload=@eventing.Payload::Json(@json.parse("{\"text\":\"hi\"}")),
    )
    let typed_ev = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-typed-1"),
      event_type=@eventing.EventType("OrderCreated"),
      payload=@eventing.Payload::Json(@json.parse("{\"id\":1}")),
    )
    let _ = es.append(
      @eventing.StreamId("notes-1"),
      @eventing.ExpectedVersion::NoStream,
      [untyped_ev],
    )
    let order_type = @eventing.StreamType("order")
    let _ = es.append(
      @eventing.StreamId("order-1"),
      @eventing.ExpectedVersion::NoStream,
      [typed_ev],
      stream_type=Some(order_type),
    )
    let all = es.read_all()
    let orders = es.read_all(
      options=@eventing.ReadAllOptions(stream_type=order_type),
    )
    @expect.expect_all(s => {
      s.expect(all.length()).to_equal(2)
      s.expect(orders.length()).to_equal(1)
      s.expect(orders[0].event_id()).to_equal(@eventing.EventId("ev-typed-1"))
    })
    engine.close()
  })
}

///|
test "IndexedDbEngine (InMemoryIdbBackend) passes individual optimistic concurrency and idempotency checks" {
  @testing.run_async_now(() => {
    let h = in_memory_idb_harness()
    @event-store-conformance.check_optimistic_concurrency(h)
    @event-store-conformance.check_idempotent_retry_and_duplicate_ids(h)
  })
}
