///|
extern "js" fn js_conf_mkdtemp(prefix : String) -> @js_async.Promise[String] =
  #|async (prefix) => {
  #|  const fs = await import("node:fs/promises");
  #|  const os = await import("node:os");
  #|  const path = await import("node:path");
  #|  return await fs.mkdtemp(path.join(os.tmpdir(), prefix));
  #|}

///|
extern "js" fn js_conf_rmrf(dir : String) -> @js_async.Promise[Unit] =
  #|async (dir) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.rm(dir, { recursive: true, force: true });
  #|}

///|
extern "js" fn js_conf_exists(dir : String) -> @js_async.Promise[Bool] =
  #|async (dir) => {
  #|  const fs = await import("node:fs/promises");
  #|  try { await fs.stat(dir); return true; } catch (_) { return false; }
  #|}

///|
async test "JsonlStore (Node.js disk, SingleLog) passes all 7 shared Phase 1 conformance checks" {
  let created_dirs : Array[String] = []
  let cleaned_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = js_conf_mkdtemp("eventing-jsonl-js-single-").wait()
    errdefer (@async.protect_from_cancel(() => js_conf_rmrf(dir).wait()) catch {
      _ => ()
    })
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
        js_conf_rmrf(dir).wait()
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  let mut any_left = false
  for dir in created_dirs {
    if js_conf_exists(dir).wait() {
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
async test "JsonlStore (Node.js disk, PerStream) passes all 7 shared Phase 1 conformance checks" {
  let created_dirs : Array[String] = []
  let cleaned_count = Ref(0)
  let harness = @event-store-conformance.ConformanceHarness(create_fixture=() => {
    let dir = js_conf_mkdtemp("eventing-jsonl-js-perstream-").wait()
    errdefer (@async.protect_from_cancel(() => js_conf_rmrf(dir).wait()) catch {
      _ => ()
    })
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
        js_conf_rmrf(dir).wait()
        cleaned_count.val += 1
      },
    )
  })
  @event-store-conformance.run_all_conformance_checks(harness)
  let mut any_left = false
  for dir in created_dirs {
    if js_conf_exists(dir).wait() {
      any_left = true
    }
  }
  @expect.expect_all(s => {
    s.expect(created_dirs.length()).to_equal(7)
    s.expect(cleaned_count.val).to_equal(7)
    s.expect(any_left).to_be_false()
  })
}
