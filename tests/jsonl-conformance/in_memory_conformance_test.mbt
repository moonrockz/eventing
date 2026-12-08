///|
fn in_memory_jsonl_harness(
  layout : @jsonl_core.JsonlLayout,
) -> @event-store-conformance.ConformanceHarness[
  @jsonl_core.JsonlEventStore[@jsonl_core.InMemoryFileSystem],
  @jsonl_core.JsonlCheckpointStore[@jsonl_core.InMemoryFileSystem],
  @jsonl_core.JsonlSnapshotStore[@jsonl_core.InMemoryFileSystem],
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let fs = @jsonl_core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @jsonl_core.JsonlConfig::directory(
      @jsonl_core.JsonlRootDir("/conformance/\{layout}"),
      clock=clock.clock(),
      layout~,
    )
    let store = @jsonl_core.JsonlStore::open(fs, config)
    @event-store-conformance.ConformanceFixture(
      event_store=store.event_store(),
      checkpoint_store=store.checkpoint_store(),
      snapshot_store=store.snapshot_store(),
      clock~,
      cleanup=() => store.close(),
    )
  })
}

///|
test "JsonlStore (InMemoryFileSystem, SingleLog) passes all 7 shared Phase 1 conformance checks" {
  let closed_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let fs = @jsonl_core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @jsonl_core.JsonlConfig::directory(
      @jsonl_core.JsonlRootDir("/conformance/single_log"),
      clock=clock.clock(),
      layout=@jsonl_core.JsonlLayout::SingleLog,
    )
    let store = @jsonl_core.JsonlStore::open(fs, config)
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
  @testing.run_async_now(() => {
    @event-store-conformance.run_all_conformance_checks(harness)
  })
  @expect.expect(closed_count.val).to_equal(7)
}

///|
test "JsonlStore (InMemoryFileSystem, PerStream) passes all 7 shared Phase 1 conformance checks" {
  let closed_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let fs = @jsonl_core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @jsonl_core.JsonlConfig::directory(
      @jsonl_core.JsonlRootDir("/conformance/per_stream"),
      clock=clock.clock(),
      layout=@jsonl_core.JsonlLayout::PerStream,
    )
    let store = @jsonl_core.JsonlStore::open(fs, config)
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
  @testing.run_async_now(() => {
    @event-store-conformance.run_all_conformance_checks(harness)
  })
  @expect.expect(closed_count.val).to_equal(7)
}

///|
test "JsonlStore (InMemoryFileSystem, SingleLog) passes individual optimistic concurrency and idempotency checks" {
  @testing.run_async_now(() => {
    let h = in_memory_jsonl_harness(@jsonl_core.JsonlLayout::SingleLog)
    @event-store-conformance.check_optimistic_concurrency(h)
    @event-store-conformance.check_idempotent_retry_and_duplicate_ids(h)
  })
}

///|
test "JsonlStore (InMemoryFileSystem, PerStream) passes individual stream ordering and read_all checks" {
  @testing.run_async_now(() => {
    let h = in_memory_jsonl_harness(@jsonl_core.JsonlLayout::PerStream)
    @event-store-conformance.check_stream_ordering_and_pagination(h)
    @event-store-conformance.check_read_all_ordering_and_filtering(h)
  })
}
