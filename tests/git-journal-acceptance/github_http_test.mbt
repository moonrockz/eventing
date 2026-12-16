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

    // A stateless MemoryQueueStore reader via @github_http.github_journal sees the published revision over live HTTP.
    let edge_reader = @github_http.github_journal(branch~, config~)
    let edge_sync = edge_reader.sync()
    @expect.expect(edge_sync.revision.history.read(stream).length()).to_equal(1)
    @expect.expect(edge_sync.revision.commit_id()).to_equal(
      synced.revision.commit_id(),
    )
  })
}
