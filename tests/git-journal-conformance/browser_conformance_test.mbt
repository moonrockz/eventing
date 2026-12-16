///|
fn browser_conformance_harness() -> @conformance.GitJournalHarness {
  @conformance.GitJournalHarness(create_fixture=branch => {
    let server = @conformance.FakeGitHubServer()
    let config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_test_token_secret"),
    )
    let gh_remote = @github.GitHubRemoteStore(config~, transport=server)
    let west_db = @browser_core.InMemoryBrowserQueueDb()
    let linked_db = west_db.share()
    let east_db = @browser_core.InMemoryBrowserQueueDb()
    let db_name = @browser_core.BrowserDbName("browser-conformance")
    @conformance.GitJournalFixture(
      branch~,
      west=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(
          queue=@browser_core.BrowserQueueStore(
            west_db,
            database=db_name,
            branch~,
          ),
          remote=@browser_core.BrowserCachedRemoteStore(
            db=west_db,
            inner=gh_remote,
          ),
        ),
      ),
      east=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(
          queue=@browser_core.BrowserQueueStore(
            east_db,
            database=db_name,
            branch~,
          ),
          remote=@browser_core.BrowserCachedRemoteStore(
            db=east_db,
            inner=gh_remote,
          ),
        ),
      ),
      linked=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(
          queue=@browser_core.BrowserQueueStore(
            linked_db,
            database=db_name,
            branch~,
          ),
          remote=@browser_core.BrowserCachedRemoteStore(
            db=linked_db,
            inner=gh_remote,
          ),
        ),
      ),
    )
  })
}

///|
test "BrowserQueueStore and BrowserCachedRemoteStore pass all shared GitBackend conformance checks on all four targets" {
  @testing.run_async_now(() => {
    @conformance.run_all_conformance_checks(browser_conformance_harness())
  })
}

///|
test "BrowserCachedRemoteStore serves offline reads and appends across handle reopen while GitHub returns 503" {
  @testing.run_async_now(() => {
    let server = @conformance.FakeGitHubServer()
    let config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_test_token_secret"),
    )
    let branch = @journal.Branch("__mission-control__")
    let stream = @eventing.StreamId("browser-orders")
    let db_name = @browser_core.BrowserDbName("offline-reload-db")
    let db1 = @browser_core.InMemoryBrowserQueueDb()
    let notifications : Array[@browser_core.QueueNotification] = []

    let tab1 = @journal.Journal::with_backend(
      branch,
      @journal.SplitGitBackend(
        queue=@browser_core.BrowserQueueStore(db1, database=db_name, branch~, on_commit=n => {
          notifications.push(n)
        }),
        remote=@browser_core.BrowserCachedRemoteStore(
          db=db1,
          inner=@github.GitHubRemoteStore(config~, transport=server),
        ),
      ),
    )
    let b1 = @journal.Batch(
      @journal.BatchId("br-1"),
      stream,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("be-1"), b"tab1-first")],
    )
    @expect.expect(tab1.append(b1)).to_equal(@journal.Receipt::Queued(b1))
    let s1 = tab1.sync()
    @expect.expect(s1.outcome is Confirmed).to_be_true()
    @expect.expect(notifications.length()).to_equal(2)
    @expect.expect(notifications[1].published()).to_equal(s1.revision.tip_oid())

    // Close Tab 1, take GitHub offline (503), and open a brand-new Tab 2 on the same DB.
    @browser_core.BrowserQueueDb::close(db1)
    server.set_force_status(Some(503))

    let db2 = db1.share()
    let tab2 = @journal.Journal::with_backend(
      branch,
      @journal.SplitGitBackend(
        queue=@browser_core.BrowserQueueStore(db2, database=db_name, branch~),
        remote=@browser_core.BrowserCachedRemoteStore(
          db=db2,
          inner=@github.GitHubRemoteStore(config~, transport=server),
        ),
      ),
    )
    @expect.expect(tab2.published().commit_id()).to_equal(
      s1.revision.commit_id(),
    )
    @expect.expect(tab2.pending().is_empty()).to_be_true()
    @expect.expect(tab2.preview(stream).length()).to_equal(1)

    let b2 = @journal.Batch(
      @journal.BatchId("br-2-offline"),
      stream,
      s1.revision.history.tail(stream),
      [@journal.Event(@eventing.EventId("be-2"), b"tab2-offline")],
    )
    @expect.expect(tab2.append(b2)).to_equal(@journal.Receipt::Queued(b2))
    @expect.expect(tab2.pending()).to_equal([b2])
    @expect.expect(tab2.preview(stream).length()).to_equal(2)

    // Restore connectivity and verify sync publishes b2 cleanly.
    server.set_force_status(None)
    let s2 = tab2.sync()
    @expect.expect(s2.outcome is Confirmed).to_be_true()
    @expect.expect(s2.revision.history.read(stream).length()).to_equal(2)
  })
}

///|
test "CallbackBrowserQueueDb and CallbackHttpTransport complete a full GitHub sync via suspended continuations on all four targets" {
  let server = @conformance.FakeGitHubServer()
  let pending_jobs : Array[() -> Unit] = []
  let queues : Map[String, String] = Map([])
  let commits : Map[String, String] = Map([])
  let blobs : Map[String, String] = Map([])

  let db = @browser_core.CallbackBrowserQueueDb(
    on_get_queue=(k, resolve) => {
      pending_jobs.push(() => resolve(Ok(queues.get(k))))
    },
    on_cas_queue=(k, expected, next, resolve) => {
      pending_jobs.push(() => {
        if queues.get(k) == expected {
          queues[k] = next
          resolve(Ok(true))
        } else {
          resolve(Ok(false))
        }
      })
    },
    on_get_commit=(k, resolve) => {
      pending_jobs.push(() => resolve(Ok(commits.get(k))))
    },
    on_put_commit=(k, v, resolve) => {
      pending_jobs.push(() => {
        commits[k] = v
        resolve(Ok(()))
      })
    },
    on_get_blob=(k, resolve) => {
      pending_jobs.push(() => resolve(Ok(blobs.get(k))))
    },
    on_put_blob=(k, v, resolve) => {
      pending_jobs.push(() => {
        blobs[k] = v
        resolve(Ok(()))
      })
    },
  )
  let http = @browser_core.CallbackHttpTransport((req, resolve) => {
    pending_jobs.push(() => {
      let mut auth : String? = None
      for h in req.headers {
        if h.0 == "Authorization" {
          auth = Some(h.1)
        }
      }
      let meth = match req.meth {
        Get => "GET"
        Post => "POST"
        Patch => "PATCH"
      }
      let path = match req.url.find("/repos/") {
        Some(idx) => req.url[idx:].to_owned()
        None => req.url
      }
      let (status, body) = server.handle(meth, path, auth, req.body)
      resolve(Ok(@github.HttpResponse(status~, body~)))
    })
  })

  let config = @github.GitHubConfig(
    owner=@github.GitHubOwner("moonrockz"),
    repo=@github.GitHubRepo("eventing-test"),
    token=@github.GitHubToken("ghp_test_token_secret"),
  )
  let branch = @journal.Branch("__mission-control__")
  let stream = @eventing.StreamId("wasm-gc-orders")
  let journal = @journal.Journal::with_backend(
    branch,
    @journal.SplitGitBackend(
      queue=@browser_core.BrowserQueueStore(db),
      remote=@browser_core.BrowserCachedRemoteStore(
        db~,
        inner=@github.GitHubRemoteStore(config~, transport=http),
      ),
    ),
  )
  let batch = @journal.Batch(
    @journal.BatchId("wgc-1"),
    stream,
    @journal.Prefix::empty(),
    [@journal.Event(@eventing.EventId("wgc-e1"), b"wasm-gc-sync")],
  )
  let sync_res : Ref[Result[@journal.SyncResult, Error]?] = Ref(None)
  @browser_core.run_host_async(
    async fn() {
      ignore(journal.append(batch))
      journal.sync()
    },
    r => sync_res.val = Some(r),
  )
  while !pending_jobs.is_empty() {
    let job = pending_jobs.remove(0)
    job()
  }
  match sync_res.val {
    Some(Ok(synced)) => {
      @expect.expect(synced.outcome is Confirmed).to_be_true()
      @expect.expect(synced.revision.history.read(stream).length()).to_equal(1)
    }
    _ => fail("expected wasm-gc callback sync to succeed")
  }
}
