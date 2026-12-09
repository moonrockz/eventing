///|
async test "IndexedDbStore (fake-indexeddb) passes all 7 shared Phase 1 conformance checks" {
  let closed_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let env = @indexeddb-test-support.fresh_fake_idb_env()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @indexeddb.IndexedDbConfig(
      database=@indexeddb.IndexedDbName("js-conformance"),
      clock=clock.clock(),
    )
    let store = @indexeddb.IndexedDbStore::open(config, env~)
    @event-store-conformance.ConformanceFixture(
      event_store=store.event_store(),
      checkpoint_store=store.checkpoint_store(),
      snapshot_store=store.snapshot_store(),
      clock~,
      cleanup=() => {
        store.close()
        if store.is_closed() {
          closed_count.val += 1
        }
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  @expect.expect(closed_count.val).to_equal(7)
}

///|
async test "IndexedDbStore (fake-indexeddb) skips untyped streams during StreamType-filtered read_all" {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("js-untyped-stream"),
    clock=clock.clock(),
  )
  let store = @indexeddb.IndexedDbStore::open(config, env~)
  let es = store.event_store()
  let untyped_ev = @eventing.ProposedEvent(
    event_id=@eventing.EventId("ev-u-1"),
    event_type=@eventing.EventType("Note"),
    payload=@eventing.Payload::Json(@json.parse("{\"ok\":true}")),
  )
  let typed_ev = @eventing.ProposedEvent(
    event_id=@eventing.EventId("ev-t-1"),
    event_type=@eventing.EventType("OrderPlaced"),
    payload=@eventing.Payload::Binary(
      b"\xde\xad\xbe\xef",
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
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
  let after_max = es.read_all(
    options=@eventing.ReadAllOptions(
      stream_type=order_type,
      after_position=@eventing.GlobalPosition(9_223_372_036_854_775_807L),
    ),
  )
  @expect.expect_all(s => {
    s.expect(all.length()).to_equal(2)
    s.expect(orders.length()).to_equal(1)
    s.expect(orders[0].event_id()).to_equal(@eventing.EventId("ev-t-1"))
    s.expect(orders[0].data()).to_equal(typed_ev.payload())
    s.expect(after_max.length()).to_equal(0)
  })
  store.close()
}

///|
async test "IndexedDbStore (fake-indexeddb) persists events, checkpoints, and snapshots across close and reopen" {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("js-reopen-durability"),
    clock=clock.clock(),
  )
  let sid = @eventing.StreamId("account-99")
  let proj = @eventing.ProjectionName("balances")
  let store1 = @indexeddb.IndexedDbStore::open(config, env~)
  let ev = @eventing.ProposedEvent(
    event_id=@eventing.EventId("ev-persist-1"),
    event_type=@eventing.EventType("AccountOpened"),
    payload=@eventing.Payload::Json(@json.parse("{\"balance\":500}")),
  )
  let appended = store1
    .event_store()
    .append(sid, @eventing.ExpectedVersion::NoStream, [ev])
  store1.checkpoint_store().save(proj, appended.last_global_position().unwrap())
  store1
  .snapshot_store()
  .save(
    @eventing.Snapshot(
      stream_id=sid,
      stream_version=@eventing.StreamVersion::first(),
      schema_version=@eventing.SchemaVersion::first(),
      payload=@eventing.Payload::Json(@json.parse("{\"balance\":500}")),
      recorded_at=clock.clock().now(),
    ),
  )
  store1.close()

  let store2 = @indexeddb.IndexedDbStore::open(config, env~)
  let reloaded = store2.event_store().read_stream(sid)
  let cp = store2.checkpoint_store().load(proj)
  let snap = store2.snapshot_store().load(sid)
  @expect.expect_all(s => {
    s.expect(reloaded.length()).to_equal(1)
    s.expect(reloaded[0].event_id()).to_equal(@eventing.EventId("ev-persist-1"))
    s.expect(cp).to_equal(appended.last_global_position())
    s.expect(snap is Some(_)).to_be_true()
  })
  store2.close()
}
