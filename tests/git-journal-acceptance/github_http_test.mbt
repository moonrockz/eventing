///|
async test "AsyncHttpTransport + GitHubRemoteStore + FileQueueStore pass full conformance over live local HTTP on native, wasm, and js" {
  let fake : Ref[@conformance.FakeGitHubServer] = Ref(
    @conformance.FakeGitHubServer(),
  )
  let roots : Array[String] = []
  defer (for root in roots {
    remove_tree(root)
  })
  with_local_github_http(fake, api_base => {
    let config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_test_token_secret"),
      api_base~,
    )
    // 1. Run full conformance suite with FileQueueStore over live HTTP (zero git CLI!).
    let harness = @conformance.GitJournalHarness(create_fixture=branch => {
      fake.val = @conformance.FakeGitHubServer()
      let root = make_temp_dir("eventing-git-fileq-")
      roots.push(root)
      let west_dir = @git.QueueDir(root + "/west")
      let east_dir = @git.QueueDir(root + "/east")
      @conformance.GitJournalFixture(
        branch~,
        west=@git.Journal::github(branch~, config~, queue_dir=west_dir).as_core(),
        east=@git.Journal::github(branch~, config~, queue_dir=east_dir).as_core(),
        linked=@git.Journal::github(branch~, config~, queue_dir=west_dir).as_core(),
      )
    })
    @conformance.run_all_conformance_checks(harness)

    // 2. Verify durable FileQueueStore survives reopen before sync and converges on __mission-control__.
    fake.val = @conformance.FakeGitHubServer()
    let root = make_temp_dir("eventing-git-reopen-")
    roots.push(root)
    let qdir = @git.QueueDir(root + "/durable")
    let branch = @git.Branch("__mission-control__")
    let stream = @eventing.StreamId("mission-events")
    let writer1 = @git.Journal::github(branch~, config~, queue_dir=qdir)
    let b1 = @journal.Batch(
      @journal.BatchId("durable-1"),
      stream,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("de-1"), b"persisted-offline")],
    )
    @expect.expect(writer1.append(b1)).to_equal(@git.Receipt::Queued(b1))

    // Reopen a brand-new Journal against the same QueueDir without syncing first.
    let writer2 = @git.Journal::github(branch~, config~, queue_dir=qdir)
    @expect.expect(writer2.pending()).to_equal([b1])
    let synced = writer2.sync()
    @expect.expect(synced.outcome is Confirmed).to_be_true()
    @expect.expect(synced.pending.is_empty()).to_be_true()

    // 3. Simulate an abandoned lockfile left behind by a crashed writer (dead PID + stale timestamp)
    // and verify FileQueueStore recovers automatically without manual lockfile deletion.
    let lref = @git.LocalRef::for_branch(branch)
    let lock_hash = @digest.sha256_hex(@utf8.encode(lref.as_string()))
    let lock_path = root + "/durable/q-" + lock_hash + ".lock"
    write_file_text(
      lock_path, "{\"pid\":99999999,\"acquired_at_ms\":1,\"token\":\"crashed-writer\"}",
    )
    let b2 = @journal.Batch(
      @journal.BatchId("durable-2"),
      stream,
      synced.revision.history.tail(stream),
      [@journal.Event(@eventing.EventId("de-2"), b"recovered-after-crash")],
    )
    let writer3 = @git.Journal::github(branch~, config~, queue_dir=qdir)
    @expect.expect(writer3.append(b2)).to_equal(@git.Receipt::Queued(b2))
    let synced2 = writer3.sync()
    @expect.expect(synced2.outcome is Confirmed).to_be_true()

    // 4. Verify offline operations work across process reopen after first sync using durable
    // verified-object caching inside QueueDir/objects/ even when GitHub returns 503.
    fake.val.set_force_status(Some(503))
    let offline_reopened = @git.Journal::github(
      branch~,
      config~,
      queue_dir=qdir,
    )
    @expect.expect(offline_reopened.published().commit_id()).to_equal(
      synced2.revision.commit_id(),
    )
    @expect.expect(offline_reopened.pending().is_empty()).to_be_true()
    @expect.expect(offline_reopened.preview(stream).length()).to_equal(2)
    let b3 = @journal.Batch(
      @journal.BatchId("durable-3-offline"),
      stream,
      synced2.revision.history.tail(stream),
      [@journal.Event(@eventing.EventId("de-3"), b"offline-after-reopen")],
    )
    @expect.expect(offline_reopened.append(b3)).to_equal(
      @git.Receipt::Queued(b3),
    )
    @expect.expect(offline_reopened.pending()).to_equal([b3])
    @expect.expect(offline_reopened.preview(stream).length()).to_equal(3)
    fake.val.set_force_status(None)
    let synced3 = offline_reopened.sync()
    @expect.expect(synced3.outcome is Confirmed).to_be_true()
    @expect.expect(synced3.revision.history.read(stream).length()).to_equal(3)

    // 5. Verify mixed-runtime QueueDir access is rejected fail-closed before modifying the queue.
    let mixed_root = make_temp_dir("eventing-git-mixed-")
    roots.push(mixed_root)
    write_file_text(
      mixed_root + "/queue-runtime.json",
      "{\"format\":1,\"lock_protocol\":\"foreign-lock-protocol\"}",
    )
    let mixed_journal = @git.Journal::github(
      branch~,
      config~,
      queue_dir=@git.QueueDir(mixed_root),
    )
    let mixed_rejected = try {
      ignore(mixed_journal.append(b1))
      false
    } catch {
      @git.GitError::InvalidObject("incompatible queue lock protocol") => true
      err => raise err
    }
    @expect.expect(mixed_rejected).to_be_true()
    @expect.expect(mixed_journal.pending().is_empty()).to_be_true()

    // A stateless MemoryQueueStore reader via @github_http.github_journal sees all three published revisions over live HTTP.
    let edge_reader = @github_http.github_journal(branch~, config~)
    let edge_sync = edge_reader.sync()
    @expect.expect(edge_sync.revision.history.read(stream).length()).to_equal(3)
    @expect.expect(edge_sync.revision.commit_id()).to_equal(
      synced3.revision.commit_id(),
    )
  })
}
