///|
fn disk_jsonl_harness(
  layout : @jsonl.JsonlLayout,
  prefix : String,
) -> @event-store-conformance.ConformanceHarness[
  @jsonl.JsonlEventStore,
  @jsonl.JsonlCheckpointStore,
  @jsonl.JsonlSnapshotStore,
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = @fs.tmpdir(prefix~)
    errdefer (@fs.rmdir(dir, recursive=true) catch { _ => () })
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let store = @jsonl.JsonlStore::open(
      @jsonl.JsonlConfig::directory(
        @jsonl.JsonlRootDir(dir),
        clock=clock.clock(),
        layout~,
      ),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=store.event_store(),
      checkpoint_store=store.checkpoint_store(),
      snapshot_store=store.snapshot_store(),
      clock~,
      cleanup=() => {
        store.close()
        @fs.rmdir(dir, recursive=true)
      },
    )
  })
}

///|
async test "JsonlStore (OS disk, SingleLog) passes all 7 shared Phase 1 conformance checks" {
  let created_dirs : Array[String] = []
  let cleaned_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = @fs.tmpdir(prefix="eventing-jsonl-conf-single")
    errdefer (@fs.rmdir(dir, recursive=true) catch { _ => () })
    created_dirs.push(dir)
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let store = @jsonl.JsonlStore::open(
      @jsonl.JsonlConfig::directory(
        @jsonl.JsonlRootDir(dir),
        clock=clock.clock(),
        layout=@jsonl.JsonlLayout::SingleLog,
      ),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=store.event_store(),
      checkpoint_store=store.checkpoint_store(),
      snapshot_store=store.snapshot_store(),
      clock~,
      cleanup=() => {
        store.close()
        @fs.rmdir(dir, recursive=true)
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  let mut any_left = false
  for dir in created_dirs {
    if @fs.exists(dir) {
      any_left = true
    }
  }
  @expect.expect_all(s => {
    s.expect(created_dirs.length()).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
    s.expect(any_left).to_be_false()
  })
}

///|
async test "JsonlStore (OS disk, PerStream) passes all 7 shared Phase 1 conformance checks" {
  let created_dirs : Array[String] = []
  let cleaned_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = @fs.tmpdir(prefix="eventing-jsonl-conf-perstream")
    errdefer (@fs.rmdir(dir, recursive=true) catch { _ => () })
    created_dirs.push(dir)
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let store = @jsonl.JsonlStore::open(
      @jsonl.JsonlConfig::directory(
        @jsonl.JsonlRootDir(dir),
        clock=clock.clock(),
        layout=@jsonl.JsonlLayout::PerStream,
      ),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=store.event_store(),
      checkpoint_store=store.checkpoint_store(),
      snapshot_store=store.snapshot_store(),
      clock~,
      cleanup=() => {
        store.close()
        @fs.rmdir(dir, recursive=true)
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  let mut any_left = false
  for dir in created_dirs {
    if @fs.exists(dir) {
      any_left = true
    }
  }
  @expect.expect_all(s => {
    s.expect(created_dirs.length()).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
    s.expect(any_left).to_be_false()
  })
}

///|
async test "JsonlStore (OS disk, SingleLog) passes individual optimistic concurrency and catch-up checks" {
  let h = disk_jsonl_harness(
    @jsonl.JsonlLayout::SingleLog,
    "eventing-jsonl-conf-s-ind",
  )
  @event-store-conformance.check_optimistic_concurrency(h)
  @event-store-conformance.check_checkpoint_and_catch_up(h)
}

///|
async test "JsonlStore (OS disk, PerStream) passes individual idempotency and snapshot checks" {
  let h = disk_jsonl_harness(
    @jsonl.JsonlLayout::PerStream,
    "eventing-jsonl-conf-p-ind",
  )
  @event-store-conformance.check_idempotent_retry_and_duplicate_ids(h)
  @event-store-conformance.check_snapshot_and_reload_equivalence(h)
}
