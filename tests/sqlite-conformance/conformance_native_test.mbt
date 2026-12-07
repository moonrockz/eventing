///|
fn wal_file_sqlite_harness() -> @event-store-conformance.ConformanceHarness[
  @sqlite.SqliteEventStore,
  @sqlite.SqliteCheckpointStore,
  @sqlite.SqliteSnapshotStore,
] {
  @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = @fs.tmpdir(prefix="eventing-sqlite-conf-wal")
    errdefer (@fs.rmdir(dir, recursive=true) catch { _ => () })
    let path = @sqlite.SqliteFilePath("\{dir}/conformance.sqlite")
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let db = @sqlite.SqliteDatabase::open(
      @sqlite.SqliteConfig::file(path, clock=clock.clock()),
    )
    @event-store-conformance.ConformanceFixture(
      event_store=db.event_store(),
      checkpoint_store=db.checkpoint_store(),
      snapshot_store=db.snapshot_store(),
      clock~,
      cleanup=() => {
        db.close()
        @fs.rmdir(dir, recursive=true)
      },
    )
  })
}

///|
async test "SqliteEventStore (file-backed WAL) passes optimistic concurrency conformance check" {
  @event-store-conformance.check_optimistic_concurrency(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes stream ordering and pagination conformance check" {
  @event-store-conformance.check_stream_ordering_and_pagination(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes idempotent retry and duplicate EventId conformance check" {
  @event-store-conformance.check_idempotent_retry_and_duplicate_ids(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes read_all global ordering and StreamType filtering conformance check" {
  @event-store-conformance.check_read_all_ordering_and_filtering(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes read-time upcasting conformance check" {
  @event-store-conformance.check_read_time_upcasting(wal_file_sqlite_harness())
}

///|
async test "SqliteEventStore (file-backed WAL) passes checkpoint and catch-up conformance check" {
  @event-store-conformance.check_checkpoint_and_catch_up(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes snapshot and reload equivalence conformance check" {
  @event-store-conformance.check_snapshot_and_reload_equivalence(
    wal_file_sqlite_harness(),
  )
}

///|
async test "SqliteEventStore (file-backed WAL) passes full run_all_conformance_checks entry point" {
  let created_dirs : Array[String] = []
  let cleaned_count = Ref(0)
  let closed_all = Ref(true)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = @fs.tmpdir(prefix="eventing-sqlite-conf-wal-all")
    errdefer (@fs.rmdir(dir, recursive=true) catch { _ => () })
    created_dirs.push(dir)
    let path = @sqlite.SqliteFilePath("\{dir}/conformance.sqlite")
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let db = @sqlite.SqliteDatabase::open(
      @sqlite.SqliteConfig::file(path, clock=clock.clock()),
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
        @fs.rmdir(dir, recursive=true)
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  let mut any_dir_left = false
  for dir in created_dirs {
    if @fs.exists(dir) {
      any_dir_left = true
    }
  }
  @expect.expect_all(s => {
    s.expect(created_dirs.length()).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
    s.expect(closed_all.val).to_be_true()
    s.expect(any_dir_left).to_be_false()
  })
}
