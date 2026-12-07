///|
fn in_memory_sqlite_harness() -> @event-store-conformance.ConformanceHarness[
  @sqlite.SqliteEventStore,
  @sqlite.SqliteCheckpointStore,
  @sqlite.SqliteSnapshotStore,
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let db = @sqlite.SqliteDatabase::open(
      @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=db.event_store(),
      checkpoint_store=db.checkpoint_store(),
      snapshot_store=db.snapshot_store(),
      clock~,
      cleanup=() => db.close(),
    )
  })
}

///|
async test "SqliteEventStore (:memory:) passes optimistic concurrency conformance check" {
  @event-store-conformance.check_optimistic_concurrency(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes stream ordering and pagination conformance check" {
  @event-store-conformance.check_stream_ordering_and_pagination(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes idempotent retry and duplicate EventId conformance check" {
  @event-store-conformance.check_idempotent_retry_and_duplicate_ids(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes read_all global ordering and StreamType filtering conformance check" {
  @event-store-conformance.check_read_all_ordering_and_filtering(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes read-time upcasting conformance check" {
  @event-store-conformance.check_read_time_upcasting(in_memory_sqlite_harness())
}

///|
async test "SqliteEventStore (:memory:) passes checkpoint and catch-up conformance check" {
  @event-store-conformance.check_checkpoint_and_catch_up(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes snapshot and reload equivalence conformance check" {
  @event-store-conformance.check_snapshot_and_reload_equivalence(
    in_memory_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (:memory:) passes full run_all_conformance_checks entry point" {
  let created_count = Ref(0)
  let cleaned_count = Ref(0)
  let closed_all = Ref(true)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    created_count.val += 1
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let db = @sqlite.SqliteDatabase::open(
      @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=db.event_store(),
      checkpoint_store=db.checkpoint_store(),
      snapshot_store=db.snapshot_store(),
      clock~,
      cleanup=() => {
        db.close()
        if !db.is_closed() {
          closed_all.val = false
        }
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  @expect.expect_all(s => {
    s.expect(created_count.val).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
    s.expect(closed_all.val).to_be_true()
  })
}
