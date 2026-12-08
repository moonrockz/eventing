///|
extern "js" fn js_mkdtemp(prefix : String) -> @js_async.Promise[String] =
  #|async (prefix) => {
  #|  const fs = await import("node:fs/promises");
  #|  const os = await import("node:os");
  #|  const path = await import("node:path");
  #|  return await fs.mkdtemp(path.join(os.tmpdir(), prefix));
  #|}

///|
extern "js" fn js_rmrf(dir : String) -> @js_async.Promise[Unit] =
  #|async (dir) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.rm(dir, { recursive: true, force: true });
  #|}

///|
extern "js" fn js_write_text(
  path : String,
  text : String,
) -> @js_async.Promise[Unit] =
  #|async (path, text) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.writeFile(path, text, "utf8");
  #|}

///|
extern "js" fn js_append_text(
  path : String,
  text : String,
) -> @js_async.Promise[Unit] =
  #|async (path, text) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.appendFile(path, text, "utf8");
  #|}

///|
extern "js" fn js_file_size(path : String) -> @js_async.Promise[Int32] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  const st = await fs.stat(path);
  #|  return st.size;
  #|}

///|
extern "js" fn js_current_pid() -> Int32 =
  #|() => process.pid

///|
extern "js" fn js_chmod(path : String, mode : Int32) -> @js_async.Promise[Unit] =
  #|async (path, mode) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.chmod(path, mode);
  #|}

///|
extern "js" fn js_file_exists(path : String) -> @js_async.Promise[Bool] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  try { await fs.stat(path); return true; } catch (_) { return false; }
  #|}

///|
extern "js" fn js_is_non_root_posix() -> Bool =
  #|() => process.platform !== "win32" && typeof process.getuid === "function" && process.getuid() !== 0

///|
fn js_sample_event(id : String, step : Int32) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType("js.step.v1"),
    payload=@eventing.Payload::Json({ "step": step.to_double() }),
  )
}

///|
async test "Node.js OsFileSystem persists, recovers torn tails, reclaims stale wx locks, and enforces LockTimeout" {
  let dir = js_mkdtemp("eventing-jsonl-js-").wait()
  defer (@async.protect_from_cancel(() => js_rmrf(dir).wait()) catch {
    _ => ()
  })
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let cfg = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir(dir),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::SingleLog,
  )
  let store = @jsonl.JsonlStore::open(cfg)
  let sid = @eventing.StreamId("node/session:1")
  ignore(
    store
    .event_store()
    .append(sid, NoStream, [js_sample_event("js-1", 1)], stream_type=None),
  )
  store.close()

  // Torn tail repair on Node.js
  let log_path = "\{dir}/events.jsonl"
  let clean_size = js_file_size(log_path).wait()
  js_append_text(log_path, "{\"v\":1,\"broken").wait()
  assert_true(js_file_size(log_path).wait() > clean_size)

  let repaired = @jsonl.JsonlStore::open(cfg)
  assert_eq(js_file_size(log_path).wait(), clean_size)
  repaired.close()

  // Stale wx lockfile owned by a dead PID (99999999) is reclaimed immediately.
  let wx_path = "\{dir}/store.lock.exclusive"
  js_write_text(wx_path, "{\"pid\":99999999,\"acquired_at_ms\":9999999999999}").wait()
  let after_dead_pid = @jsonl.JsonlStore::open(cfg)
  assert_eq(
    after_dead_pid.event_store().stream_version(sid),
    Some(@eventing.StreamVersion(1L)),
  )
  after_dead_pid.close()

  // Expired TTL wx lockfile owned by current PID is reclaimed once past StaleLockTtl.
  let my_pid = js_current_pid()
  js_write_text(wx_path, "{\"pid\":\{my_pid},\"acquired_at_ms\":1}").wait()
  let after_ttl = @jsonl.JsonlStore::open(
    cfg.with_stale_lock_ttl(@jsonl.StaleLockTtl(1_000)),
  )
  after_ttl.close()

  // Active non-stale wx lockfile owned by current PID causes LockTimeout on open and StorageError on append.
  let tight_cfg = cfg.with_lock_timeout(@jsonl.LockTimeout(60))
  let open_handle = @jsonl.JsonlStore::open(tight_cfg)
  defer open_handle.close()
  js_write_text(wx_path, "{\"pid\":\{my_pid},\"acquired_at_ms\":9999999999999}").wait()
  let mut saw_timeout = false
  try ignore(@jsonl.JsonlStore::open(tight_cfg)) catch {
    @jsonl.JsonlOpenError::LockTimeoutExceeded(..) => saw_timeout = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected lock timeout on active wx lockfile")
  }
  assert_true(saw_timeout)

  let mut saw_op_timeout = false
  try
    ignore(
      open_handle
      .event_store()
      .append(sid, Any, [js_sample_event("js-blocked", 9)], stream_type=None),
    )
  catch {
    @eventing.EventStoreError::StorageError(..) => saw_op_timeout = true
    other => fail("unexpected error: \{@debug.to_string(other)}")
  } noraise {
    _ => fail("expected StorageError on contended open handle")
  }
  assert_true(saw_op_timeout)

  // Clean up active lockfile, verify reclaim guard is absent after stale takeover, and verify
  // unremovable stale lockfile propagates IoError promptly instead of spinning indefinitely.
  assert_false(js_file_exists("\{wx_path}.reclaim").wait())
  if js_is_non_root_posix() {
    js_write_text(wx_path, "{\"pid\":99999999,\"acquired_at_ms\":1}").wait()
    js_chmod(dir, 0o555).wait()
    defer (@async.protect_from_cancel(() => js_chmod(dir, 0o755).wait()) catch {
      _ => ()
    })
    let mut saw_io_err = false
    try ignore(@jsonl.JsonlStore::open(tight_cfg)) catch {
      @jsonl.JsonlOpenError::IoError(..) => saw_io_err = true
      other => fail("expected IoError, got \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected IoError on read-only directory stale lock")
    }
    assert_true(saw_io_err)
  }
  ignore(@utf8.encode("ok"))
}
