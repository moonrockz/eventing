///|
fn in_memory_harness() -> @conformance.GitJournalHarness {
  @conformance.GitJournalHarness(create_fixture=branch => {
    let remote = @journal.InMemoryGitRemote()
    let west_backend = @journal.InMemoryGitBackend::connect(remote)
    let linked_backend = west_backend.share_queue()
    let east_backend = @journal.InMemoryGitBackend::connect(remote)
    @conformance.GitJournalFixture(
      branch~,
      west=@journal.Journal(branch, west_backend),
      east=@journal.Journal(branch, east_backend),
      linked=@journal.Journal(branch, linked_backend),
    )
  })
}

///|
fn split_in_memory_harness() -> @conformance.GitJournalHarness {
  @conformance.GitJournalHarness(create_fixture=branch => {
    let remote = @journal.InMemoryGitRemote()
    let west_q = @journal.InMemoryGitBackend::connect(remote)
    let west_r = @journal.InMemoryGitBackend::connect(remote)
    let linked_q = west_q.share_queue()
    let east_q = @journal.InMemoryGitBackend::connect(remote)
    let east_r = @journal.InMemoryGitBackend::connect(remote)
    @conformance.GitJournalFixture(
      branch~,
      west=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=west_q, remote=west_r),
      ),
      east=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=east_q, remote=east_r),
      ),
      linked=@journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=linked_q, remote=west_r),
      ),
    )
  })
}

///|
test "InMemoryGitBackend passes all shared GitBackend conformance checks on all four targets" {
  @testing.run_async_now(() => {
    @conformance.run_all_conformance_checks(in_memory_harness())
  })
}

///|
test "SplitGitBackend passes all shared GitBackend conformance checks on all four targets" {
  @testing.run_async_now(() => {
    @conformance.run_all_conformance_checks(split_in_memory_harness())
  })
}

///|
test "InMemoryGitBackend handles local CAS contention, Deferred pushes, HistoryReplaced, and invalid commits" {
  @testing.run_async_now(() => {
    let remote = @journal.InMemoryGitRemote()
    let branch = @journal.Branch("__mission-control__")
    let west_backend = @journal.InMemoryGitBackend::connect(remote)
    let east_backend = @journal.InMemoryGitBackend::connect(remote)
    let west = @journal.Journal(branch, west_backend)
    let east = @journal.Journal(branch, east_backend)

    // 1. Local CAS contention recovers within 8 retries, and fails with LocalContention if exhausted.
    let b1 = @journal.Batch(
      @journal.BatchId("b1"),
      @eventing.StreamId("s1"),
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e1"), b"one")],
    )
    west_backend.set_fail_next_queue_cas(3)
    @expect.expect(west.append(b1)).to_equal(@journal.Receipt::Queued(b1))
    west_backend.set_fail_next_queue_cas(10)
    let b2 = @journal.Batch(
      @journal.BatchId("b2"),
      @eventing.StreamId("s2"),
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e2"), b"two")],
    )
    let contended = try {
      ignore(west.append(b2))
      false
    } catch {
      @journal.GitError::LocalContention => true
      err => raise err
    }
    @expect.expect(contended).to_be_true()
    west_backend.set_fail_next_queue_cas(0)

    // 2. Refused pushes return Deferred and preserve pending queue; retry succeeds once unblocked.
    remote.set_reject_pushes(true)
    let deferred = west.sync(attempts=@journal.Attempts(1))
    @expect.expect(deferred.outcome is Deferred).to_be_true()
    @expect.expect(deferred.pending).to_equal([b1])
    remote.set_reject_pushes(false)
    let trusted = west.sync().revision
    guard trusted.tip_oid() is Some(tip) else { fail("missing published tip") }

    // 3. Rewritten or deleted remote branch raises HistoryReplaced and keeps last verified view.
    let rogue = remote.inject_commit(files={ "manifest.json": "{}" }, parents=[])
    remote.replace_branch(branch, Some(rogue))
    let bad_manifest = try {
      ignore(west.sync())
      false
    } catch {
      @journal.GitError::InvalidObject(_) => true
      err => raise err
    }
    @expect.expect(bad_manifest).to_be_true()
    remote.replace_branch(branch, None)
    let deleted_err = try {
      ignore(west.sync())
      false
    } catch {
      @journal.GitError::HistoryReplaced => true
      err => raise err
    }
    @expect.expect(deleted_err).to_be_true()
    @expect.expect(west.published().commit_id()).to_equal(trusted.commit_id())

    // 4. Merge commit and oversized commit/tree metadata are rejected before adoption.
    let merge = remote.inject_commit(files={}, parents=[tip, rogue])
    remote.replace_branch(branch, Some(merge))
    let merge_rejected = try {
      ignore(east.sync())
      false
    } catch {
      @journal.GitError::InvalidObject("merge commit") => true
      err => raise err
    }
    @expect.expect(merge_rejected).to_be_true()

    let huge_commit = remote.inject_commit(
      files={},
      parents=[],
      commit_bytes=@journal.max_commit_bytes + 1,
    )
    remote.replace_branch(branch, Some(huge_commit))
    let huge_rejected = try {
      ignore(east.sync())
      false
    } catch {
      @journal.JournalError::LimitExceeded("commit") => true
      err => raise err
    }
    @expect.expect(huge_rejected).to_be_true()
  })
}

///|
test "Journal::sync propagates IdentityConflict from replay callback without pushing unrelated streams" {
  @testing.run_async_now(() => {
    let remote = @journal.InMemoryGitRemote()
    let branch = @journal.Branch("__mission-control__")
    let west = @journal.Journal(
      branch,
      @journal.InMemoryGitBackend::connect(remote),
    )
    let east = @journal.Journal(
      branch,
      @journal.InMemoryGitBackend::connect(remote),
    )
    let stream_a = @eventing.StreamId("orders")
    let stream_b = @eventing.StreamId("invoices")
    let east_b = @journal.Batch(
      @journal.BatchId("east-1"),
      stream_a,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e-east-1"), b"east")],
    )
    ignore(east.append(east_b))
    ignore(east.sync())

    let unrelated = @journal.Batch(
      @journal.BatchId("west-inv"),
      stream_b,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e-inv-1"), b"inv")],
    )
    let conflicting = @journal.Batch(
      @journal.BatchId("west-ord"),
      stream_a,
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("e-ord-1"), b"west")],
    )
    ignore(west.append(unrelated))
    ignore(west.append(conflicting))

    let propagated = try {
      ignore(
        west.sync(replay=(_, _) => {
          raise @journal.JournalError::IdentityConflict("callback-identity")
        }),
      )
      false
    } catch {
      @journal.JournalError::IdentityConflict("callback-identity") => true
      err => raise err
    }
    @expect.expect(propagated).to_be_true()
    // Neither stream_b nor stream_a was pushed; remote still only has east_b.
    let remote_rev = east.sync().revision
    @expect.expect(remote_rev.history.read(stream_b).length()).to_equal(0)
    @expect.expect(west.pending().length()).to_equal(2)
  })
}
