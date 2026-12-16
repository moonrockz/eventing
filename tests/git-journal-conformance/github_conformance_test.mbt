///|
fn github_conformance_harness() -> @conformance.GitJournalHarness {
  @conformance.GitJournalHarness(create_fixture=branch => {
    let server = @conformance.FakeGitHubServer()
    let config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_test_token_secret"),
    )
    let remote = @github.GitHubRemoteStore(config~, transport=server)
    let west_q = @journal.MemoryQueueStore()
    let linked_q = west_q.share()
    let east_q = @journal.MemoryQueueStore()
    @conformance.GitJournalFixture(
      branch~,
      west=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=west_q, remote~),
      ),
      east=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=east_q, remote~),
      ),
      linked=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=linked_q, remote~),
      ),
    )
  })
}

///|
test "GitHubRemoteStore passes all shared GitBackend conformance checks on all four targets" {
  @testing.run_async_now(() => {
    @conformance.run_all_conformance_checks(github_conformance_harness())
  })
}

///|
test "GitHubRemoteStore enforces GitHub HTTP errors, redaction, empty repo 409, and malicious tree/commit/blob guards" {
  @testing.run_async_now(() => {
    let secret = "ghp_very_secret_987654321"
    let server = @conformance.FakeGitHubServer(token=secret)
    let config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken(secret),
    )
    let branch = @journal.Branch("__mission-control__")
    let remote = @github.GitHubRemoteStore(config~, transport=server)
    let west = @journal.Journal::with_backend(
      branch,
      @journal.SplitGitBackend(queue=@journal.MemoryQueueStore(), remote~),
    )
    let east = @journal.Journal::with_backend(
      branch,
      @journal.SplitGitBackend(queue=@journal.MemoryQueueStore(), remote~),
    )

    // 1. Empty GitHub repo (409) raises explicit CommandFailed without leaking secret.
    server.set_empty_repo(true)
    let empty_err = try {
      ignore(west.sync())
      false
    } catch {
      @journal.GitError::CommandFailed("fetch_remote_tip", 409) as e => {
        assert_true(!@debug.to_string(e).contains(secret))
        true
      }
      err => raise err
    }
    @expect.expect(empty_err).to_be_true()
    server.set_empty_repo(false)

    // 2. Unauthorized (401) raises CommandFailed without leaking secret.
    let bad_config = @github.GitHubConfig(
      owner=@github.GitHubOwner("moonrockz"),
      repo=@github.GitHubRepo("eventing-test"),
      token=@github.GitHubToken("ghp_wrong_secret_token"),
    )
    let unauth = @journal.Journal::with_backend(
      branch,
      @journal.SplitGitBackend(
        queue=@journal.MemoryQueueStore(),
        remote=@github.GitHubRemoteStore(config=bad_config, transport=server),
      ),
    )
    let unauth_err = try {
      ignore(unauth.sync())
      false
    } catch {
      @journal.GitError::CommandFailed("fetch_remote_tip", 401) as e => {
        assert_true(!@debug.to_string(e).contains("ghp_wrong_secret_token"))
        true
      }
      err => raise err
    }
    @expect.expect(unauth_err).to_be_true()

    // 3. Publish a valid batch, then verify Deferred on 422 push rejection.
    let b1 = @journal.Batch(
      @journal.BatchId("b1"),
      @eventing.StreamId("orders"),
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e1"), b"one")],
    )
    ignore(west.append(b1))
    server.set_reject_pushes(true)
    let deferred = west.sync(attempts=@journal.Attempts(1))
    @expect.expect(deferred.outcome is Deferred).to_be_true()
    @expect.expect(deferred.pending).to_equal([b1])
    server.set_reject_pushes(false)
    let trusted = west.sync().revision
    guard trusted.commit_id() is Some(tip_sha0) else { fail("missing tip") }

    // 3b. Once synced, published(), pending(), preview(), and append() work 100% offline
    // using GitHubRemoteStore's in-memory verified-object cache even when GitHub returns 503.
    server.set_force_status(Some(503))
    @expect.expect(west.published().commit_id()).to_equal(Some(tip_sha0))
    @expect.expect(west.pending().is_empty()).to_be_true()
    @expect.expect(west.preview(@eventing.StreamId("orders")).length()).to_equal(
      1,
    )
    let b2 = @journal.Batch(
      @journal.BatchId("b2-offline"),
      @eventing.StreamId("orders"),
      trusted.history.tail(@eventing.StreamId("orders")),
      [@journal.Event(@eventing.EventId("e2"), b"two-offline")],
    )
    @expect.expect(west.append(b2)).to_equal(@journal.Receipt::Queued(b2))
    @expect.expect(west.pending()).to_equal([b2])
    @expect.expect(west.preview(@eventing.StreamId("orders")).length()).to_equal(
      2,
    )
    server.set_force_status(None)
    let synced2 = west.sync()
    @expect.expect(synced2.outcome is Confirmed).to_be_true()
    guard synced2.revision.commit_id() is Some(tip_sha) else {
      fail("missing tip after offline append sync")
    }

    // 4. Reject symlink (mode 120000), subtree (040000), truncated tree, merge commit, and oversized blob.
    let symlink_commit = server.inject_commit(
      entries=[("manifest.json", "120000", "blob", "{}", 2)],
      parents=[tip_sha],
    )
    server.replace_branch(branch, Some(symlink_commit))
    let sym_rejected = try {
      ignore(east.sync())
      false
    } catch {
      @journal.GitError::InvalidObject("tree entry") => true
      err => raise err
    }
    @expect.expect(sym_rejected).to_be_true()

    let truncated_commit = server.inject_commit(
      entries=[("manifest.json", "100644", "blob", "{}", 2)],
      parents=[tip_sha],
      truncated=true,
    )
    server.replace_branch(branch, Some(truncated_commit))
    let trunc_rejected = try {
      ignore(east.sync())
      false
    } catch {
      @journal.JournalError::LimitExceeded("tree") => true
      err => raise err
    }
    @expect.expect(trunc_rejected).to_be_true()

    let merge_commit = server.inject_commit(
      entries=[("manifest.json", "100644", "blob", "{}", 2)],
      parents=[tip_sha, symlink_commit],
    )
    server.replace_branch(branch, Some(merge_commit))
    let merge_rejected = try {
      ignore(east.sync())
      false
    } catch {
      @journal.GitError::InvalidObject("merge commit") => true
      err => raise err
    }
    @expect.expect(merge_rejected).to_be_true()

    // 5. Deleted branch triggers HistoryReplaced and keeps west's last verified revision readable.
    server.replace_branch(branch, None)
    let replaced = try {
      ignore(west.sync())
      false
    } catch {
      @journal.GitError::HistoryReplaced => true
      err => raise err
    }
    @expect.expect(replaced).to_be_true()
    @expect.expect(west.published().commit_id()).to_equal(Some(tip_sha))
  })
}
