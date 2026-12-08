///|
fn sample_event(id : String, step : Int32) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType("session.step.v1"),
    payload=@eventing.Payload::Json({ "step": step.to_double() }),
  )
}

///|
async test "OsFileSystem persists and recovers torn EOF tails and rejects Strict and mid-file corruption on disk" {
  let dir = @fs.tmpdir(prefix="eventing-jsonl-recover")
  defer (@fs.rmdir(dir, recursive=true) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let root = @jsonl.JsonlRootDir(dir)
  let cfg = @jsonl.JsonlConfig::directory(
    root,
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let store = @jsonl.JsonlStore::open(cfg)
  let sid = @eventing.StreamId("session/Agent:42")
  ignore(
    store
    .event_store()
    .append(
      sid,
      NoStream,
      [sample_event("d1", 1), sample_event("d2", 2)],
      stream_type=Some(@eventing.StreamType("agent_session")),
    ),
  )
  store.close()

  // Append torn partial bytes directly to events.jsonl.
  let log_path = "\{dir}/events.jsonl"
  let clean_size = @fs.file_size(log_path)
  @fs.write_file(
    log_path,
    b"{\"v\":1,\"partial",
    create_mode=OpenOrCreate,
    append=true,
  )
  assert_true(@fs.file_size(log_path) > clean_size)

  // Strict policy fails without modifying the file.
  let mut saw_strict_fail = false
  try
    ignore(
      @jsonl.JsonlStore::open(
        cfg.with_recovery_policy(@jsonl.RecoveryPolicy::Strict),
      ),
    )
  catch {
    @jsonl.JsonlOpenError::CorruptLog(..) => saw_strict_fail = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected Strict open failure")
  }
  assert_true(saw_strict_fail)
  assert_true(@fs.file_size(log_path) > clean_size)

  // RepairTornTail rewrites valid prefix via atomic tmp+rename and allows new appends.
  let repaired = @jsonl.JsonlStore::open(cfg)
  assert_eq(@fs.file_size(log_path), clean_size)
  let res = repaired
    .event_store()
    .append(
      sid,
      Exact(@eventing.StreamVersion(2L)),
      [sample_event("d3", 3)],
      stream_type=None,
    )
  assert_eq(res.next_expected_version(), Some(@eventing.StreamVersion(3L)))
  repaired.close()

  // Inject mid-file corruption and confirm both policies reject it.
  let original = @fs.read_file(log_path).binary()
  let corrupt = Bytes::from_array(
    @utf8.encode("{corrupt}\n").to_array() + original.to_array(),
  )
  @fs.write_file(log_path, corrupt, create_mode=CreateOrTruncate)
  let mut saw_mid_fail = false
  try ignore(@jsonl.JsonlStore::open(cfg)) catch {
    @jsonl.JsonlOpenError::CorruptLog(..) => saw_mid_fail = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected mid-file corruption failure")
  }
  assert_true(saw_mid_fail)
}

///|
async test "OsFileSystem synchronizes concurrent handles on PerStream and enforces LockTimeout on held OS lock" {
  let dir = @fs.tmpdir(prefix="eventing-jsonl-sync-lock")
  defer (@fs.rmdir(dir, recursive=true) catch { _ => () })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::PerStream,
  )
  let handle_a = @jsonl.JsonlStore::open(cfg)
  defer handle_a.close()
  let handle_b = @jsonl.JsonlStore::open(cfg)
  defer handle_b.close()

  let s1 = @eventing.StreamId("Session-A")
  let s2 = @eventing.StreamId("session-a")
  ignore(
    handle_a
    .event_store()
    .append(s1, NoStream, [sample_event("sa-1", 1)], stream_type=None),
  )
  ignore(
    handle_b
    .event_store()
    .append(s2, NoStream, [sample_event("sb-1", 2)], stream_type=None),
  )

  // Case-only stream IDs remain isolated in distinct PerStream files and ordered in read_all.
  let all = handle_a.event_store().read_all()
  assert_eq(all.map(e => e.event_id().as_string()), ["sa-1", "sb-1"])
  assert_eq(
    handle_a.event_store().stream_version(s1),
    Some(@eventing.StreamVersion(1L)),
  )
  assert_eq(
    handle_a.event_store().stream_version(s2),
    Some(@eventing.StreamVersion(1L)),
  )

  // Open a tight-timeout handle before taking the external lock to verify both open() and
  // already-open append() fail within LockTimeout.
  let tight_cfg = cfg.with_lock_timeout(@jsonl.LockTimeout(50))
  let open_handle = @jsonl.JsonlStore::open(tight_cfg)
  defer open_handle.close()

  // Hold OS exclusive lock externally on store.lock and confirm LockTimeout(50) fails fast.
  let ext_lock = @fs.open(
    "\{dir}/store.lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  )
  defer ext_lock.close()
  ext_lock.lock(Exclusive)
  defer ext_lock.unlock()

  let mut saw_timeout = false
  try ignore(@jsonl.JsonlStore::open(tight_cfg)) catch {
    @jsonl.JsonlOpenError::LockTimeoutExceeded(..) => saw_timeout = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected lock timeout failure")
  }
  assert_true(saw_timeout)

  let mut saw_op_timeout = false
  try
    ignore(
      open_handle
      .event_store()
      .append(s1, Any, [sample_event("blocked-op", 9)], stream_type=None),
    )
  catch {
    @eventing.EventStoreError::StorageError(..) => saw_op_timeout = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected StorageError on contended open handle")
  }
  assert_true(saw_op_timeout)
}
