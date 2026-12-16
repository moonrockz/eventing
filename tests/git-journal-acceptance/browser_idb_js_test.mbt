///|
#external
priv type JsFakeIdbReply

///|
extern "js" fn JsFakeIdbReply::ok(self : JsFakeIdbReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsFakeIdbReply::error_msg(self : JsFakeIdbReply) -> String =
  #|(r) => r.error || ""

///|
extern "js" fn JsFakeIdbReply::env(
  self : JsFakeIdbReply,
) -> @browser.BrowserIdbEnv =
  #|(r) => r.env

///|
extern "js" fn js_load_fake_idb_env() -> @js_async.Promise[JsFakeIdbReply] =
  #|async () => {
  #|  try {
  #|    const dir = typeof process !== "undefined" && process.env ? process.env.EVENTING_FAKE_IDB : "";
  #|    if (!dir) {
  #|      return { ok: false, error: "EVENTING_FAKE_IDB environment variable is not set" };
  #|    }
  #|    const path = await import("node:path");
  #|    const url = await import("node:url");
  #|    const entry = url.pathToFileURL(path.join(dir, "build/esm/index.js")).href;
  #|    const mod = await import(entry);
  #|    const factory = new mod.IDBFactory();
  #|    return { ok: true, env: { indexedDB: factory, IDBKeyRange: mod.IDBKeyRange } };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_seed_future_schema(
  env : @browser.BrowserIdbEnv,
  db_name : String,
  format_version : Int32,
) -> @js_async.Promise[JsFakeIdbReply] =
  #|(env, dbName, formatVersion) =>
  #|  new Promise((resolve) => {
  #|    const req = env.indexedDB.open(dbName, 1);
  #|    req.onupgradeneeded = () => {
  #|      const db = req.result;
  #|      for (const s of ["meta", "queues", "commits", "blobs"]) {
  #|        if (!db.objectStoreNames.contains(s)) db.createObjectStore(s);
  #|      }
  #|      req.transaction.objectStore("meta").put({ format: formatVersion }, "schema");
  #|    };
  #|    req.onerror = () => resolve({ ok: false, error: String(req.error) });
  #|    req.onsuccess = () => {
  #|      req.result.close();
  #|      resolve({ ok: true });
  #|    };
  #|  })

///|
extern "js" fn js_post_raw_broadcast(
  channel : String,
  payload : String,
) -> Unit =
  #|(channel, payload) => {
  #|  if (typeof globalThis.BroadcastChannel === "function") {
  #|    const ch = new globalThis.BroadcastChannel(channel);
  #|    if (typeof ch.unref === "function") ch.unref();
  #|    ch.postMessage(payload);
  #|    ch.close();
  #|  }
  #|}

///|
extern "js" fn js_sleep_ms(ms : Int32) -> @js_async.Promise[Unit] =
  #|(ms) => new Promise((resolve) => setTimeout(resolve, ms))

///|
async fn fresh_browser_idb_env() -> @browser.BrowserIdbEnv {
  let reply = @js_async.Promise::wait(js_load_fake_idb_env())
  if !reply.ok() {
    fail(reply.error_msg())
  }
  reply.env()
}

///|
async test "BrowserGitJournal passes full conformance, offline reload, schema guards, and BroadcastChannel sync on js" {
  let fake : Ref[@conformance.FakeGitHubServer] = Ref(
    @conformance.FakeGitHubServer(),
  )
  with_local_github_http(fake, api_base => {
    let gh_cfg = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_test_token_secret"),
      api_base~,
    )

    // 1. Run full shared GitJournalHarness conformance suite backed by fake-indexeddb + live HTTP.
    let seq : Ref[Int32] = Ref(0)
    let harness = @conformance.GitJournalHarness(create_fixture=branch => {
      fake.val = @conformance.FakeGitHubServer()
      seq.val += 1
      let env = fresh_browser_idb_env()
      let west_db = @browser_core.BrowserDbName("west-db-\{seq.val}")
      let east_db = @browser_core.BrowserDbName("east-db-\{seq.val}")
      let west = @browser.BrowserGitJournal::open(
        branch~,
        config=@browser_core.BrowserJournalConfig(
          database=west_db,
          github=gh_cfg,
        ),
        env~,
      )
      let east = @browser.BrowserGitJournal::open(
        branch~,
        config=@browser_core.BrowserJournalConfig(
          database=east_db,
          github=gh_cfg,
        ),
        env~,
      )
      let linked = @browser.BrowserGitJournal::open(
        branch~,
        config=@browser_core.BrowserJournalConfig(
          database=west_db,
          github=gh_cfg,
        ),
        env~,
      )
      @conformance.GitJournalFixture(
        branch~,
        west=west.as_core(),
        east=east.as_core(),
        linked=linked.as_core(),
        cleanup=() => {
          west.close()
          east.close()
          linked.close()
        },
      )
    })
    @conformance.run_all_conformance_checks(harness)

    // 2. Verify Unavailable environment and newer schema version rejection fail cleanly.
    let branch = @journal.Branch("__mission-control__")
    let unavailable_failed = try {
      ignore(
        @browser.BrowserGitJournal::open(
          branch~,
          config=@browser_core.BrowserJournalConfig(
            database=@browser_core.BrowserDbName("unavail-db"),
            github=gh_cfg,
          ),
          env=@browser.BrowserIdbEnv::unavailable(),
        ),
      )
      false
    } catch {
      @browser_core.BrowserStoreError::Unavailable(_) => true
      err => raise err
    }
    @expect.expect(unavailable_failed).to_be_true()

    let schema_env = fresh_browser_idb_env()
    let seed_reply = @js_async.Promise::wait(
      js_seed_future_schema(schema_env, "future-schema-db", 2),
    )
    @expect.expect(seed_reply.ok()).to_be_true()
    let future_failed = try {
      ignore(
        @browser.BrowserGitJournal::open(
          branch~,
          config=@browser_core.BrowserJournalConfig(
            database=@browser_core.BrowserDbName("future-schema-db"),
            github=gh_cfg,
          ),
          env=schema_env,
        ),
      )
      false
    } catch {
      @browser_core.BrowserStoreError::UnsupportedSchemaVersion(
        found=2,
        max_supported=1,
      ) => true
      err => raise err
    }
    @expect.expect(future_failed).to_be_true()

    // 3. Verify two-tab BroadcastChannel coordination, reopen durability, and offline reload after first sync.
    fake.val = @conformance.FakeGitHubServer()
    let env = fresh_browser_idb_env()
    let db_name = @browser_core.BrowserDbName("two-tab-idb")
    let ch_name = @browser_core.BrowserChannelName("two-tab-bc")
    let cfg = @browser_core.BrowserJournalConfig(
      database=db_name,
      broadcast_channel=ch_name,
      github=gh_cfg,
    )
    let stream = @eventing.StreamId("browser-streams")
    let tab_a = @browser.BrowserGitJournal::open(branch~, config=cfg, env~)
    let tab_b = @browser.BrowserGitJournal::open(branch~, config=cfg, env~)
    let seen_notifs : Array[@browser_core.QueueNotification] = []
    let unsub = tab_b.subscribe(n => seen_notifs.push(n))

    // Malformed BroadcastChannel message is silently ignored.
    js_post_raw_broadcast(ch_name.as_string(), "{not valid json")

    let b1 = @journal.Batch(
      @journal.BatchId("idb-1"),
      stream,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("ie-1"), b"persisted-in-idb")],
    )
    @expect.expect(tab_a.append(b1)).to_equal(@journal.Receipt::Queued(b1))
    @js_async.Promise::wait(js_sleep_ms(30))
    @expect.expect(seen_notifs.length()).to_equal(1)
    @expect.expect(seen_notifs[0].version()).to_equal(1L)
    @expect.expect(seen_notifs[0].published()).to_equal(None)
    @expect.expect(tab_b.pending()).to_equal([b1])

    let s1 = tab_a.sync()
    @expect.expect(s1.outcome is Confirmed).to_be_true()
    @js_async.Promise::wait(js_sleep_ms(30))
    @expect.expect(seen_notifs.length()).to_equal(2)
    @expect.expect(seen_notifs[1].published()).to_equal(s1.revision.tip_oid())
    unsub()
    tab_a.close()
    tab_b.close()
    @expect.expect(tab_a.is_closed()).to_be_true()

    // Take GitHub offline (503) and reopen a fresh handle: reads and appends work 100% offline.
    fake.val.set_force_status(Some(503))
    let tab_reloaded = @browser.BrowserGitJournal::open(
      branch~,
      config=cfg,
      env~,
    )
    defer tab_reloaded.close()
    @expect.expect(tab_reloaded.published().commit_id()).to_equal(
      s1.revision.commit_id(),
    )
    @expect.expect(tab_reloaded.pending().is_empty()).to_be_true()
    @expect.expect(tab_reloaded.preview(stream).length()).to_equal(1)

    let b2 = @journal.Batch(
      @journal.BatchId("idb-2-offline"),
      stream,
      s1.revision.history.tail(stream),
      [@journal.Event(@eventing.EventId("ie-2"), b"offline-reloaded")],
    )
    @expect.expect(tab_reloaded.append(b2)).to_equal(
      @journal.Receipt::Queued(b2),
    )
    @expect.expect(tab_reloaded.preview(stream).length()).to_equal(2)

    // Restore server and sync cleanly.
    fake.val.set_force_status(None)
    let s2 = tab_reloaded.sync()
    @expect.expect(s2.outcome is Confirmed).to_be_true()
    @expect.expect(s2.revision.history.read(stream).length()).to_equal(2)
  })
}
