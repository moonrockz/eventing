///|
fn in_memory_harness() -> @event-store-conformance.ConformanceHarness[
  @memory.InMemoryEventStore,
  @memory.InMemoryCheckpointStore,
  @memory.InMemorySnapshotStore,
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=@memory.InMemoryEventStore(clock=clock.clock()),
      checkpoint_store=@memory.InMemoryCheckpointStore(),
      snapshot_store=@memory.InMemorySnapshotStore(),
      clock~,
    )
  })
}

///|
test "InMemoryEventStore passes optimistic concurrency conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_optimistic_concurrency(in_memory_harness())
  })
}

///|
test "InMemoryEventStore passes stream ordering and pagination conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_stream_ordering_and_pagination(
      in_memory_harness(),
    )
  })
}

///|
test "InMemoryEventStore passes idempotent retry and duplicate EventId conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_idempotent_retry_and_duplicate_ids(
      in_memory_harness(),
    )
  })
}

///|
test "InMemoryEventStore passes read_all global ordering and StreamType filtering conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_read_all_ordering_and_filtering(
      in_memory_harness(),
    )
  })
}

///|
test "InMemoryEventStore passes read-time upcasting conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_read_time_upcasting(in_memory_harness())
  })
}

///|
test "InMemoryEventStore passes checkpoint and catch-up conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_checkpoint_and_catch_up(in_memory_harness())
  })
}

///|
test "InMemoryEventStore passes snapshot and reload equivalence conformance check" {
  @testing.run_async_now(() => {
    @event-store-conformance.check_snapshot_and_reload_equivalence(
      in_memory_harness(),
    )
  })
}

///|
test "InMemoryEventStore passes full run_all_conformance_checks entry point" {
  let created_count = Ref(0)
  let cleaned_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    created_count.val += 1
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=@memory.InMemoryEventStore(clock=clock.clock()),
      checkpoint_store=@memory.InMemoryCheckpointStore(),
      snapshot_store=@memory.InMemorySnapshotStore(),
      clock~,
      cleanup=() => cleaned_count.val += 1,
    )
  })
  @testing.run_async_now(() => {
    @event-store-conformance.run_all_conformance_checks(harness)
  })
  @expect.expect_all(s => {
    s.expect(created_count.val).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
  })
}

///|
priv struct FailingStore {}

///|
impl @eventing.EventStore for FailingStore with fn append(
  _self,
  _stream_id,
  _expected_version,
  _events,
  stream_type~,
) {
  ignore(stream_type)
  raise @eventing.EventStoreError::StorageError(
    reason="simulated store failure",
  )
}

///|
impl @eventing.EventStore for FailingStore with fn read_stream(
  _self,
  _stream_id,
  options~,
) {
  ignore(options)
  raise @eventing.EventStoreError::StorageError(
    reason="simulated store failure",
  )
}

///|
impl @eventing.EventStore for FailingStore with fn read_all(_self, options~) {
  ignore(options)
  raise @eventing.EventStoreError::StorageError(
    reason="simulated store failure",
  )
}

///|
impl @eventing.EventStore for FailingStore with fn stream_version(
  _self,
  _stream_id,
) {
  raise @eventing.EventStoreError::StorageError(
    reason="simulated store failure",
  )
}

///|
test "ConformanceHarness invokes cleanup hook even when a conformance check fails" {
  let cleaned = Ref(false)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=FailingStore::{ },
      checkpoint_store=@memory.InMemoryCheckpointStore(),
      snapshot_store=@memory.InMemorySnapshotStore(),
      clock~,
      cleanup=() => cleaned.val = true,
    )
  })
  let mut saw_store_err = false
  try
    @testing.run_async_now(() => {
      @event-store-conformance.check_optimistic_concurrency(harness)
    })
  catch {
    @eventing.EventStoreError::StorageError(reason="simulated store failure") =>
      saw_store_err = true
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected check_optimistic_concurrency to fail on FailingStore")
  }
  @expect.expect_all(s => {
    s.expect(saw_store_err).to_be_true()
    s.expect(cleaned.val).to_be_true()
  })
}
