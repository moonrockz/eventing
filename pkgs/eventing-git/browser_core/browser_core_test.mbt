///|
test "BrowserDbName, BrowserChannelName, BrowserJournalConfig, and QueueNotification enforce bounds and redact tokens" {
  let db = @browser_core.BrowserDbName("mission-control-browser")
  assert_eq(db.as_string(), "mission-control-browser")
  let ch = @browser_core.BrowserChannelName("mc-sync")
  assert_eq(ch.as_string(), "mc-sync")

  // Invalid database and channel names fail with typed BrowserStoreError.
  for bad in ["", "   ", "bad\u{0000}name", "line\nbreak", "a".repeat(129)] {
    let db_err : Result[
      @browser_core.BrowserDbName,
      @browser_core.BrowserStoreError,
    ] = Ok(@browser_core.BrowserDbName(bad)) catch { e => Err(e) }
    assert_true(db_err is Err(InvalidDatabaseName(_)))
    let ch_err : Result[
      @browser_core.BrowserChannelName,
      @browser_core.BrowserStoreError,
    ] = Ok(@browser_core.BrowserChannelName(bad)) catch { e => Err(e) }
    assert_true(ch_err is Err(InvalidChannelName(_)))
  }

  // BrowserJournalConfig Debug output always redacts the GitHub token.
  let secret = "ghp_browser_secret_token_4242"
  let gh = @github.GitHubConfig(
    owner=@github.GitHubOwner("moonrockz"),
    repo=@github.GitHubRepo("eventing"),
    token=@github.GitHubToken(secret),
  )
  let cfg = @browser_core.BrowserJournalConfig(
    database=db,
    broadcast_channel=ch,
    github=gh,
  )
  assert_eq(cfg.database(), db)
  assert_eq(cfg.broadcast_channel(), Some(ch))
  assert_true(!@debug.to_string(cfg).contains(secret))

  // QueueNotification round-trips cleanly and rejects spoofed or malformed untrusted JSON.
  let branch = @journal.Branch("__mission-control__")
  let tip = @journal.Oid("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  let notif = @browser_core.QueueNotification(
    database=db,
    branch~,
    published=Some(tip),
    version=7L,
  )
  let encoded = notif.encode_json()
  assert_eq(
    @browser_core.QueueNotification::parse_untrusted(encoded),
    Some(notif),
  )
  assert_eq(@browser_core.QueueNotification::parse_untrusted("not json"), None)
  assert_eq(
    @browser_core.QueueNotification::parse_untrusted(
      "{\"format\":2,\"database\":\"x\",\"branch\":\"main\",\"local_ref\":\"refs/eventing/journals/x\",\"published\":null,\"version\":\"1\"}",
    ),
    None,
  )
  assert_eq(
    @browser_core.QueueNotification::parse_untrusted(
      "{\"format\":1,\"database\":\"x\",\"branch\":\"main\",\"local_ref\":\"refs/eventing/journals/wrong\",\"published\":null,\"version\":\"1\"}",
    ),
    None,
  )
}

///|
test "CallbackBrowserQueueDb and CallbackHttpTransport drive async Journal through suspended continuations on all four targets" {
  // Simulate a deferred JS/wasm-gc host event queue that resumes continuations asynchronously.
  let pending_jobs : Array[() -> Unit] = []
  let queues : Map[String, String] = Map([])
  let commits : Map[String, String] = Map([])
  let blobs : Map[String, String] = Map([])

  let db = @browser_core.CallbackBrowserQueueDb(
    on_get_queue=(key, resolve) => {
      pending_jobs.push(() => {
        // Call resolve twice to verify one-shot guard ignores duplicate resumes.
        resolve(Ok(queues.get(key)))
        resolve(Err(@journal.GitError::CommandFailed("duplicate", 99)))
      })
    },
    on_cas_queue=(key, expected, next, resolve) => {
      pending_jobs.push(() => {
        if queues.get(key) == expected {
          queues[key] = next
          resolve(Ok(true))
        } else {
          resolve(Ok(false))
        }
      })
    },
    on_get_commit=(oid, resolve) => {
      pending_jobs.push(() => resolve(Ok(commits.get(oid))))
    },
    on_put_commit=(oid, payload, resolve) => {
      pending_jobs.push(() => {
        commits[oid] = payload
        resolve(Ok(()))
      })
    },
    on_get_blob=(oid, resolve) => {
      pending_jobs.push(() => resolve(Ok(blobs.get(oid))))
    },
    on_put_blob=(oid, content, resolve) => {
      pending_jobs.push(() => {
        blobs[oid] = content
        resolve(Ok(()))
      })
    },
  )

  let http = @browser_core.CallbackHttpTransport((req, resolve) => {
    pending_jobs.push(() => {
      // Return 404 for ref lookup to verify empty-branch fetch path through suspended HTTP.
      if req.meth is Get && req.url.contains("/git/ref/heads/") {
        resolve(Ok(@github.HttpResponse(status=404, body="{}")))
      } else {
        resolve(Err(@journal.GitError::CommandFailed("unexpected", 500)))
      }
    })
  })

  let notifications : Array[@browser_core.QueueNotification] = []
  let db_name = @browser_core.BrowserDbName("wasm-gc-host")
  let branch = @journal.Branch("__mission-control__")
  let gh_cfg = @github.GitHubConfig(
    owner=@github.GitHubOwner("moonrockz"),
    repo=@github.GitHubRepo("eventing"),
    token=@github.GitHubToken("ghp_wasm_gc_token"),
  )
  let queue = @browser_core.BrowserQueueStore(db, database=db_name, branch~, on_commit=n => {
    notifications.push(n)
  })
  let remote = @browser_core.BrowserCachedRemoteStore(
    db~,
    inner=@github.GitHubRemoteStore(config=gh_cfg, transport=http),
  )
  let journal = @journal.Journal::with_backend(
    branch,
    @journal.SplitGitBackend(queue~, remote~),
  )
  let stream = @eventing.StreamId("orders")
  let batch = @journal.Batch(
    @journal.BatchId("cb-1"),
    stream,
    @journal.Prefix::empty(),
    [@journal.Event(@eventing.EventId("cb-e1"), b"from-wasm-gc-host")],
  )

  let result : Ref[Result[@journal.Receipt, Error]?] = Ref(None)
  @browser_core.run_host_async(() => journal.append(batch), r => {
    result.val = Some(r)
  })
  while !pending_jobs.is_empty() {
    let job = pending_jobs.remove(0)
    job()
  }
  assert_true(result.val is Some(Ok(@journal.Receipt::Queued(_))))
  assert_eq(notifications.length(), 1)
  assert_eq(notifications[0].version(), 1L)
  assert_eq(notifications[0].branch(), branch)

  // Verify CallbackHttpTransport suspends and resumes with 404 -> None remote tip.
  let tip_res : Ref[Result[@journal.Oid?, Error]?] = Ref(None)
  @browser_core.run_host_async(
    () => @journal.GitRemoteStore::fetch_remote_tip(remote, branch),
    r => tip_res.val = Some(r),
  )
  while !pending_jobs.is_empty() {
    let job = pending_jobs.remove(0)
    job()
  }
  assert_true(tip_res.val is Some(Ok(None)))

  // Closing the callback DB rejects subsequent operations cleanly.
  @browser_core.BrowserQueueDb::close(db)
  assert_true(@browser_core.BrowserQueueDb::is_closed(db))
  let closed_res : Ref[Result[ReadOnlyArray[@journal.Batch], Error]?] = Ref(
    None,
  )
  @browser_core.run_host_async(() => journal.pending(), r => {
    closed_res.val = Some(r)
  })
  assert_true(
    closed_res.val
    is Some(Err(@journal.GitError::CommandFailed("idb_closed", 1))),
  )
}
