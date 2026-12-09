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

///|
test "IndexedDbEngine (InMemoryIdbBackend) executes sequential inline projections once, skips retries/empty, and keeps handles immutable" {
  @testing.run_async_now(() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let balances = @idb_core.ObjectStoreName("balances")
    let summaries = @idb_core.ObjectStoreName("summaries")
    let config = @idb_core.IndexedDbConfig(
      database=@idb_core.IndexedDbName("in-memory-proj-conformance"),
      clock=clock.clock(),
      projection_stores=[
        @idb_core.ProjectionStoreSpec(balances),
        @idb_core.ProjectionStoreSpec(summaries),
      ],
    )
    let backend = @idb_core.InMemoryIdbBackend::open(config)
    let base_engine = @idb_core.IndexedDbEngine(backend~, config~)
    let base_es = base_engine.event_store()
    let invocations = Ref(0)
    let proj_a = @idb_core.IndexedDbInlineProjectionFn(
      keys_to_read=events => {
        [
          @idb_core.IdbProjectionKey(
            store=balances,
            key=events[0].stream_id().as_string(),
          ),
        ]
      },
      project=(events, snap) => {
        invocations.val += 1
        let sid = events[0].stream_id().as_string()
        let prev = match
          snap.get(@idb_core.IdbProjectionKey(store=balances, key=sid)) {
          Some(@idb_core.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
          _ => 0
        }
        let next = prev + events.length() * 50
        [
          @idb_core.IdbProjectionOp::Put(
            store=balances,
            key=sid,
            value=@idb_core.IdbProjectionValue::Json(
              Json::number(next.to_double()),
            ),
          ),
        ]
      },
    )
    let proj_b = @idb_core.IndexedDbInlineProjectionFn(
      keys_to_read=events => {
        [
          @idb_core.IdbProjectionKey(
            store=balances,
            key=events[0].stream_id().as_string(),
          ),
        ]
      },
      project=(events, snap) => {
        let sid = events[0].stream_id().as_string()
        let bal = match
          snap.get(@idb_core.IdbProjectionKey(store=balances, key=sid)) {
          Some(@idb_core.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
          _ => -1
        }
        [
          @idb_core.IdbProjectionOp::Put(
            store=summaries,
            key=sid,
            value=@idb_core.IdbProjectionValue::Json(Json::string("bal=\{bal}")),
          ),
        ]
      },
    )
    let projected_engine = base_engine
      .with_inline_projection(proj_a)
      .with_inline_projection(proj_b)
    // Appending through the original base_es must NOT invoke projections attached to projected_engine!
    let e0 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("base-only-1"),
      event_type=@eventing.EventType("BaseNote"),
      payload=@eventing.Payload::Json(@json.parse("{\"n\":0}")),
    )
    let _ = base_es.append(
      @eventing.StreamId("base-stream"),
      @eventing.ExpectedVersion::NoStream,
      [e0],
    )
    @expect.expect(invocations.val).to_equal(0)

    let es = projected_engine.event_store()
    let sid = @eventing.StreamId("acct-imm")
    let e1 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("imm-1"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":50}")),
    )
    let first = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
    let retry = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
    let _ = es.append(sid, @eventing.ExpectedVersion::Any, [])
    let bal = projected_engine.read_projection(balances, "acct-imm")
    let sum = projected_engine.read_projection(summaries, "acct-imm")
    @expect.expect_all(s => {
      s.expect(retry).to_equal(first)
      s.expect(invocations.val).to_equal(1)
      s
      .expect(bal)
      .to_equal(Some(@idb_core.IdbProjectionValue::Json(Json::number(50.0))))
      s
      .expect(sum)
      .to_equal(
        Some(@idb_core.IdbProjectionValue::Json(Json::string("bal=50"))),
      )
    })
    projected_engine.close()
  })
}
