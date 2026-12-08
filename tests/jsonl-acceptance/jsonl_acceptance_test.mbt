///|
let jsonl_acceptance_feature : String =
  #|Feature: JSONL EventStore durability, layouts, manifest guards, recovery, and cross-handle sync
  #|
  #|  Scenario: SingleLog store persists events, checkpoints, and snapshots across reopen
  #|    Given a fresh temporary JSONL store directory
  #|    When I append JSON and binary events to a SingleLog store, save a checkpoint and snapshot, and reopen
  #|    Then the reopened SingleLog store preserves all events, metadata, checkpoints, and snapshots losslessly
  #|
  #|  Scenario: PerStream store isolates unsafe and case-distinct stream IDs across reopen
  #|    Given a fresh temporary JSONL store directory
  #|    When I append events to streams "session/Agent:42", "CON", "Session-A", and "session-a" in a PerStream store and reopen
  #|    Then each stream is stored in its own safe JSONL file and global read_all returns all four events in commit order
  #|
  #|  Scenario: Manifest guards reject layout mismatches and future format versions
  #|    Given a fresh temporary JSONL store directory
  #|    When I initialize a PerStream store and attempt to reopen it with SingleLog or format version 99
  #|    Then layout mismatch raises LayoutMismatch and future format version raises UnsupportedFormatVersion
  #|
  #|  Scenario: Torn trailing lines and incomplete batches are repaired under RepairTornTail and rejected under Strict
  #|    Given a fresh temporary JSONL store directory
  #|    When a committed SingleLog file ends with truncated trailing bytes or an incomplete multi-event batch
  #|    Then Strict open fails with CorruptLog without modifying the file while RepairTornTail restores the intact prefix and accepts new appends
  #|
  #|  Scenario: Mid-file corruption always fails without discarding committed history
  #|    Given a fresh temporary JSONL store directory
  #|    When a SingleLog file contains a corrupt line before valid committed lines
  #|    Then reopening fails with CorruptLog under RepairTornTail and preserves the raw file bytes unmodified
  #|
  #|  Scenario: Concurrent open handles synchronize incremental appends and enforce optimistic concurrency
  #|    Given a fresh temporary JSONL store directory
  #|    When handle A and handle B open the same PerStream directory and interleave appends
  #|    Then handle A observes handle B's external appends and rejects a stale ExpectedVersion with ConcurrencyConflict
  #|
  #|  Scenario: Contended exclusive lock fails within LockTimeout
  #|    Given a fresh temporary JSONL store directory
  #|    When an external writer holds the directory lock beyond a 50 ms LockTimeout
  #|    Then opening raises LockTimeout and an already-open store append raises StorageError without hanging

///|
fn acc_proposed(id : String, step : Int32) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType("acc.step.v1"),
    payload=@eventing.Payload::Json({ "step": step.to_double() }),
  )
}

///|
priv struct SingleLogDurabilityTrace {
  reopened_events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]
  reopened_cp : @eventing.GlobalPosition?
  reopened_snap : @eventing.Snapshot?
  expected_meta : @eventing.EventMetadata
  expected_snap : @eventing.Snapshot
}

///|
priv struct PerStreamIsolationTrace {
  stream_ids : ReadOnlyArray[String]
  all_files_exist : Bool
  reopened_event_ids : ReadOnlyArray[String]
}

///|
priv struct ManifestGuardTrace {
  future_version : Int32
  layout_mismatch_seen : Bool
  unsupported_ver_seen : Bool
}

///|
priv struct TornTailRecoveryTrace {
  clean_log_size : Int64
  strict_failed : Bool
  strict_left_dirty : Bool
  repaired_size : Int64
  incomplete_batch_strict_failed : Bool
  incomplete_batch_repaired_size : Int64
  post_repair_ver : @eventing.StreamVersion?
}

///|
priv struct MidFileCorruptionTrace {
  failed : Bool
  bytes_unchanged : Bool
}

///|
priv struct CrossHandleSyncTrace {
  handle_a_saw_external : Bool
  stale_conflict_seen : Bool
}

///|
priv struct LockTimeoutTrace {
  timeout_ms : Int32
  open_timed_out_with_lock_timeout : Bool
  append_timed_out_with_storage_error : Bool
}

///|
priv struct JsonlAcceptanceTraces {
  single_log : SingleLogDurabilityTrace
  per_stream : PerStreamIsolationTrace
  manifest_guard : ManifestGuardTrace
  torn_tail : TornTailRecoveryTrace
  mid_corrupt : MidFileCorruptionTrace
  cross_handle : CrossHandleSyncTrace
  lock_timeout : LockTimeoutTrace
}

///|
async fn run_single_log_durability() -> SingleLogDurabilityTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-single-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let store = @jsonl.JsonlStore::open(cfg)
  let sid = @eventing.StreamId("ledger-main")
  let meta = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(@eventing.CorrelationId("corr-acc")))
    .with_custom("env", "factory")
  let bin_bytes = Bytes::from_array([b'\x00', b'\x42', b'\xFF'])
  let ct = @eventing.ContentType("application/octet-stream")
  let res = store
    .event_store()
    .append(
      sid,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("acc-1"),
          event_type=@eventing.EventType("ledger.opened.v1"),
          payload=@eventing.Payload::Json({ "ok": true }),
          metadata=meta,
        ),
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("acc-2"),
          event_type=@eventing.EventType("ledger.blob.v1"),
          payload=@eventing.Payload::Binary(bin_bytes, content_type=ct),
        ),
      ],
      stream_type=Some(@eventing.StreamType("ledger")),
    )
  let last_pos = res.last_global_position().unwrap()
  store
  .checkpoint_store()
  .save(@eventing.ProjectionName("audit/proj:1"), last_pos)
  let snap = @eventing.Snapshot(
    stream_id=sid,
    stream_version=@eventing.StreamVersion(2L),
    payload=@eventing.Payload::Binary(bin_bytes, content_type=ct),
    recorded_at=clock.now(),
  )
  store.snapshot_store().save(snap)
  store.close()

  let reopened = @jsonl.JsonlStore::open(cfg)
  defer reopened.close()
  SingleLogDurabilityTrace::{
    reopened_events: reopened.event_store().read_stream(sid),
    reopened_cp: reopened
    .checkpoint_store()
    .load(@eventing.ProjectionName("audit/proj:1")),
    reopened_snap: reopened.snapshot_store().load(sid),
    expected_meta: meta,
    expected_snap: snap,
  }
}

///|
async fn run_per_stream_isolation() -> PerStreamIsolationTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-per-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::PerStream,
  )
  let ids : ReadOnlyArray[String] = [
    "session/Agent:42", "CON", "Session-A", "session-a",
  ]
  let store = @jsonl.JsonlStore::open(cfg)
  for i in 0..<ids.length() {
    ignore(
      store
      .event_store()
      .append(
        @eventing.StreamId(ids[i]),
        NoStream,
        [acc_proposed("ps-\{i + 1}", i + 1)],
        stream_type=Some(@eventing.StreamType("session")),
      ),
    )
  }
  store.close()

  let mut all_files_exist = true
  for raw_id in ids {
    let stem = @jsonl.SafeFileStem::for_stream(@eventing.StreamId(raw_id)).as_string()
    if !acc_exists("\{dir}/streams/\{stem}.jsonl") {
      all_files_exist = false
    }
  }
  let reopened = @jsonl.JsonlStore::open(cfg)
  defer reopened.close()
  let all = reopened.event_store().read_all()
  PerStreamIsolationTrace::{
    stream_ids: ids,
    all_files_exist,
    reopened_event_ids: ReadOnlyArray::from_array(
      all.map(e => e.event_id().as_string()),
    ),
  }
}

///|
async fn run_manifest_guards() -> ManifestGuardTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-manifest-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let per_cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::PerStream,
  )
  let store = @jsonl.JsonlStore::open(per_cfg)
  store.close()

  let mut layout_mismatch_seen = false
  try
    ignore(
      @jsonl.JsonlStore::open(
        @jsonl.JsonlConfig::directory(
          @jsonl.JsonlRootDir(dir),
          clock=clock.clock(),
          layout=@jsonl.JsonlLayout::SingleLog,
        ),
      ),
    )
  catch {
    @jsonl.JsonlOpenError::LayoutMismatch(
      expected=@jsonl.JsonlLayout::SingleLog,
      found=@jsonl.JsonlLayout::PerStream,
    ) => layout_mismatch_seen = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected LayoutMismatch")
  }

  let future_version = 99
  acc_write_raw(
    "\{dir}/manifest.json",
    Bytes::from_iter(
      "{\"format_version\":\{future_version},\"layout\":\"per_stream\"}"
      .iter()
      .map(ch => ch.to_int().to_byte()),
    ),
  )
  let mut unsupported_ver_seen = false
  try ignore(@jsonl.JsonlStore::open(per_cfg)) catch {
    @jsonl.JsonlOpenError::UnsupportedFormatVersion(found~, max_supported=1) =>
      unsupported_ver_seen = found == future_version
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected UnsupportedFormatVersion")
  }
  ManifestGuardTrace::{
    future_version,
    layout_mismatch_seen,
    unsupported_ver_seen,
  }
}

///|
async fn run_torn_tail_recovery() -> TornTailRecoveryTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-torn-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let store = @jsonl.JsonlStore::open(cfg)
  let sid = @eventing.StreamId("rec-1")
  ignore(
    store
    .event_store()
    .append(
      sid,
      NoStream,
      [acc_proposed("rec-e1", 1), acc_proposed("rec-e2", 2)],
      stream_type=None,
    ),
  )
  store.close()

  let log_path = "\{dir}/events.jsonl"
  let clean_log_size = acc_file_size(log_path)
  acc_append_raw(log_path, b"{\"v\":1,\"partial")

  let mut strict_failed = false
  try
    ignore(
      @jsonl.JsonlStore::open(
        cfg.with_recovery_policy(@jsonl.RecoveryPolicy::Strict),
      ),
    )
  catch {
    @jsonl.JsonlOpenError::CorruptLog(..) => strict_failed = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected Strict open failure")
  }
  let strict_left_dirty = acc_file_size(log_path) > clean_log_size

  let repaired = @jsonl.JsonlStore::open(cfg)
  let repaired_size = acc_file_size(log_path)
  repaired.close()

  // Also test an incomplete multi-event batch (index 0 of 2 without index 1) at EOF.
  let partial_batch_line = "{\"v\":1,\"global_position\":3,\"stream_id\":\"rec-1\",\"stream_version\":3,\"event_id\":\"rec-partial-0\",\"event_type\":\"acc.step.v1\",\"schema_version\":1,\"recorded_at\":1733600000000,\"payload\":{\"json\":{\"step\":99}},\"batch\":{\"index\":0,\"size\":2}}\n"
  acc_append_raw(
    log_path,
    Bytes::from_iter(partial_batch_line.iter().map(ch => ch.to_int().to_byte())),
  )
  let mut incomplete_batch_strict_failed = false
  try
    ignore(
      @jsonl.JsonlStore::open(
        cfg.with_recovery_policy(@jsonl.RecoveryPolicy::Strict),
      ),
    )
  catch {
    @jsonl.JsonlOpenError::CorruptLog(..) =>
      incomplete_batch_strict_failed = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected Strict open failure on incomplete batch")
  }

  let repaired_batch = @jsonl.JsonlStore::open(cfg)
  defer repaired_batch.close()
  let incomplete_batch_repaired_size = acc_file_size(log_path)
  let res = repaired_batch
    .event_store()
    .append(
      sid,
      Exact(@eventing.StreamVersion(2L)),
      [acc_proposed("rec-e3", 3)],
      stream_type=None,
    )
  TornTailRecoveryTrace::{
    clean_log_size,
    strict_failed,
    strict_left_dirty,
    repaired_size,
    incomplete_batch_strict_failed,
    incomplete_batch_repaired_size,
    post_repair_ver: res.next_expected_version(),
  }
}

///|
async fn run_mid_file_corruption() -> MidFileCorruptionTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-mid-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let store = @jsonl.JsonlStore::open(cfg)
  ignore(
    store
    .event_store()
    .append(
      @eventing.StreamId("mid-1"),
      NoStream,
      [acc_proposed("mid-e1", 1)],
      stream_type=None,
    ),
  )
  store.close()

  let log_path = "\{dir}/events.jsonl"
  let existing = acc_read_raw(log_path)
  let corrupt = Bytes::from_array(
    b"{bad-mid}\n".to_array() + existing.to_array(),
  )
  acc_write_raw(log_path, corrupt)

  let mut failed = false
  try ignore(@jsonl.JsonlStore::open(cfg)) catch {
    @jsonl.JsonlOpenError::CorruptLog(..) => failed = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected mid-file corruption error")
  }
  MidFileCorruptionTrace::{
    failed,
    bytes_unchanged: acc_read_raw(log_path) == corrupt,
  }
}

///|
async fn run_cross_handle_sync() -> CrossHandleSyncTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-sync-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::PerStream,
  )
  let a = @jsonl.JsonlStore::open(cfg)
  defer a.close()
  let b = @jsonl.JsonlStore::open(cfg)
  defer b.close()
  let sid = @eventing.StreamId("shared-session")

  ignore(a.event_store().append(sid, NoStream, [acc_proposed("h-1", 1)]))
  ignore(
    b
    .event_store()
    .append(sid, Exact(@eventing.StreamVersion(1L)), [acc_proposed("h-2", 2)]),
  )
  let handle_a_saw_external = a.event_store().stream_version(sid) ==
    Some(@eventing.StreamVersion(2L))

  let mut stale_conflict_seen = false
  try
    ignore(
      a
      .event_store()
      .append(sid, Exact(@eventing.StreamVersion(1L)), [
        acc_proposed("h-stale", 3),
      ]),
    )
  catch {
    @eventing.EventStoreError::ConcurrencyConflict(actual=Some(v), ..) =>
      stale_conflict_seen = v == @eventing.StreamVersion(2L)
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected ConcurrencyConflict")
  }
  CrossHandleSyncTrace::{ handle_a_saw_external, stale_conflict_seen, }
}

///|
async fn run_lock_timeout() -> LockTimeoutTrace {
  let dir = acc_mkdtemp("eventing-jsonl-acc-lock-")
  defer (@async.protect_from_cancel(() => acc_rmrf(dir)) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_733_600_000_000L),
  )
  let timeout_ms = 50
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let tight_cfg = cfg.with_lock_timeout(@jsonl.LockTimeout(timeout_ms))
  let open_store = @jsonl.JsonlStore::open(tight_cfg)
  defer open_store.close()

  let mut open_timed_out_with_lock_timeout = false
  let mut append_timed_out_with_storage_error = false
  acc_with_external_lock(dir, () => {
    try ignore(@jsonl.JsonlStore::open(tight_cfg)) catch {
      @jsonl.JsonlOpenError::LockTimeoutExceeded(..) =>
        open_timed_out_with_lock_timeout = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected LockTimeout")
    }
    try
      ignore(
        open_store
        .event_store()
        .append(
          @eventing.StreamId("contended-1"),
          NoStream,
          [acc_proposed("blocked-1", 1)],
          stream_type=None,
        ),
      )
    catch {
      @eventing.EventStoreError::StorageError(..) =>
        append_timed_out_with_storage_error = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected StorageError on contended open store")
    }
  })
  LockTimeoutTrace::{
    timeout_ms,
    open_timed_out_with_lock_timeout,
    append_timed_out_with_storage_error,
  }
}

///|
priv struct JsonlAccWorld {
  traces : JsonlAcceptanceTraces
  mut active_ids : ReadOnlyArray[String]
  mut active_future_ver : Int32
  mut active_timeout_ms : Int32
}

///|
impl @moonspec.World for JsonlAccWorld with fn configure(self, setup) {
  setup.given0("a fresh temporary JSONL store directory", () => ())

  setup.when0(
    "I append JSON and binary events to a SingleLog store, save a checkpoint and snapshot, and reopen",
    () => (),
  )
  setup.then0(
    "the reopened SingleLog store preserves all events, metadata, checkpoints, and snapshots losslessly",
    () => {
      let t = self.traces.single_log
      @expect.expect_all(s => {
        s.expect(t.reopened_events.length()).to_equal(2)
        s.expect(t.reopened_events[0].metadata()).to_equal(t.expected_meta)
        s
        .expect(t.reopened_events[1].data())
        .to_equal(
          @eventing.Payload::Binary(
            Bytes::from_array([b'\x00', b'\x42', b'\xFF']),
            content_type=@eventing.ContentType("application/octet-stream"),
          ),
        )
        s.expect(t.reopened_cp).to_equal(Some(@eventing.GlobalPosition(2L)))
        s.expect(t.reopened_snap).to_equal(Some(t.expected_snap))
      })
    },
  )

  setup.when4(
    "I append events to streams {string}, {string}, {string}, and {string} in a PerStream store and reopen",
    (a : String, b : String, c : String, d : String) => {
      self.active_ids = [a, b, c, d]
    },
  )
  setup.then0(
    "each stream is stored in its own safe JSONL file and global read_all returns all four events in commit order",
    () => {
      let t = self.traces.per_stream
      @expect.expect_all(s => {
        s.expect(self.active_ids).to_equal(t.stream_ids)
        s.expect(t.all_files_exist).to_be_true()
        s
        .expect(t.reopened_event_ids)
        .to_equal(["ps-1", "ps-2", "ps-3", "ps-4"])
      })
    },
  )

  setup.when1(
    "I initialize a PerStream store and attempt to reopen it with SingleLog or format version {int}",
    (future_ver : Int32) => self.active_future_ver = future_ver,
  )
  setup.then0(
    "layout mismatch raises LayoutMismatch and future format version raises UnsupportedFormatVersion",
    () => {
      let t = self.traces.manifest_guard
      @expect.expect_all(s => {
        s.expect(self.active_future_ver).to_equal(t.future_version)
        s.expect(t.layout_mismatch_seen).to_be_true()
        s.expect(t.unsupported_ver_seen).to_be_true()
      })
    },
  )

  setup.when0(
    "a committed SingleLog file ends with truncated trailing bytes or an incomplete multi-event batch",
    () => (),
  )
  setup.then0(
    "Strict open fails with CorruptLog without modifying the file while RepairTornTail restores the intact prefix and accepts new appends",
    () => {
      let t = self.traces.torn_tail
      @expect.expect_all(s => {
        s.expect(t.strict_failed).to_be_true()
        s.expect(t.strict_left_dirty).to_be_true()
        s.expect(t.repaired_size).to_equal(t.clean_log_size)
        s.expect(t.incomplete_batch_strict_failed).to_be_true()
        s.expect(t.incomplete_batch_repaired_size).to_equal(t.clean_log_size)
        s.expect(t.post_repair_ver).to_equal(Some(@eventing.StreamVersion(3L)))
      })
    },
  )

  setup.when0(
    "a SingleLog file contains a corrupt line before valid committed lines",
    () => (),
  )
  setup.then0(
    "reopening fails with CorruptLog under RepairTornTail and preserves the raw file bytes unmodified",
    () => {
      let t = self.traces.mid_corrupt
      @expect.expect_all(s => {
        s.expect(t.failed).to_be_true()
        s.expect(t.bytes_unchanged).to_be_true()
      })
    },
  )

  setup.when0(
    "handle A and handle B open the same PerStream directory and interleave appends",
    () => (),
  )
  setup.then0(
    "handle A observes handle B's external appends and rejects a stale ExpectedVersion with ConcurrencyConflict",
    () => {
      let t = self.traces.cross_handle
      @expect.expect_all(s => {
        s.expect(t.handle_a_saw_external).to_be_true()
        s.expect(t.stale_conflict_seen).to_be_true()
      })
    },
  )

  setup.when1(
    "an external writer holds the directory lock beyond a {int} ms LockTimeout",
    (ms : Int32) => self.active_timeout_ms = ms,
  )
  setup.then0(
    "opening raises LockTimeout and an already-open store append raises StorageError without hanging",
    () => {
      let t = self.traces.lock_timeout
      @expect.expect_all(s => {
        s.expect(self.active_timeout_ms).to_equal(t.timeout_ms)
        s.expect(t.open_timed_out_with_lock_timeout).to_be_true()
        s.expect(t.append_timed_out_with_storage_error).to_be_true()
      })
    },
  )
}

///|
async test "JSONL durability, layout, manifest, recovery, and cross-handle sync acceptance scenarios" {
  let traces = JsonlAcceptanceTraces::{
    single_log: run_single_log_durability(),
    per_stream: run_per_stream_isolation(),
    manifest_guard: run_manifest_guards(),
    torn_tail: run_torn_tail_recovery(),
    mid_corrupt: run_mid_file_corruption(),
    cross_handle: run_cross_handle_sync(),
    lock_timeout: run_lock_timeout(),
  }
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(
      "features/jsonl_durability_and_recovery.feature", jsonl_acceptance_feature,
    ),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(
    () => JsonlAccWorld::{
      traces,
      active_ids: [],
      active_future_ver: 0,
      active_timeout_ms: 0,
    },
    options,
  )
}
