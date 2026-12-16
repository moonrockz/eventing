///|
fn make_batch(
  stream : String,
  name : String,
  base~ : @journal.Prefix = @journal.Prefix::empty(),
) -> @journal.Batch raise {
  @journal.Batch(@journal.BatchId(name), @eventing.StreamId(stream), base, [
    @journal.Event(@eventing.EventId(name + "-1"), b"first"),
    @journal.Event(@eventing.EventId(name + "-2"), b"\x00\xff\x10"),
  ])
}

///|
/// Verify offline append, idempotent retries, identity conflicts, preview, and linked-worktree queue sharing.
pub async fn check_offline_queue_and_linked_worktree(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("events"), f => {
    let first = make_batch("team/A", "b1")
    @expect.expect(f.west.append(first)).to_equal(
      @journal.Receipt::Queued(first),
    )
    @expect.expect(f.west.append(first)).to_equal(
      @journal.Receipt::Queued(first),
    )
    let altered = @journal.Batch(
      @journal.BatchId("b1"),
      @eventing.StreamId("team/A"),
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId("b1-1"), b"changed")],
    )
    let id_conflict = try {
      ignore(f.west.append(altered))
      false
    } catch {
      @journal.JournalError::IdentityConflict(_) => true
      err => raise err
    }
    @expect.expect(id_conflict).to_be_true()
    let preview = f.linked.preview(first.stream)
    @expect.expect(preview.length()).to_equal(1)
    let second = make_batch("team/A", "b2", base=preview[0].tail)
    @expect.expect(f.linked.append(second)).to_equal(
      @journal.Receipt::Queued(second),
    )
    @expect.expect(f.west.pending()).to_equal([first, second])
    @expect.expect(f.west.published().history.streams().length()).to_equal(0)
  })
}

///|
/// Verify publication, lost-acknowledgment recovery, and bidirectional sync on leading-underscore orphan branches.
pub async fn check_orphan_branch_and_lost_ack(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("__mission-control__"), f => {
    let first = make_batch("mission/run-1", "mc-1")
    @expect.expect(f.west.append(first)).to_equal(
      @journal.Receipt::Queued(first),
    )
    let pub_attempt = f.west.prepare()
    @expect.expect(pub_attempt.push() is Sent).to_be_true()
    @expect.expect(f.west.pending()).to_equal([first])
    let east_sync = f.east.sync()
    let observed = east_sync.revision.history.read(first.stream)
    @expect.expect(observed.length()).to_equal(1)
    let west_retry = f.west.sync()
    @expect.expect(west_retry.outcome is Confirmed).to_be_true()
    @expect.expect(west_retry.pending.is_empty()).to_be_true()
    @expect.expect(west_retry.revision.commit_id()).to_equal(
      east_sync.revision.commit_id(),
    )
    @expect.expect(f.west.append(first)).to_equal(
      @journal.Receipt::Published(observed[0]),
    )
    let second = make_batch(
      "mission/run-1",
      "mc-2",
      base=east_sync.revision.history.tail(first.stream),
    )
    @expect.expect(f.east.append(second)).to_equal(
      @journal.Receipt::Queued(second),
    )
    @expect.expect(f.east.sync().outcome is Confirmed).to_be_true()
    let final_entries = f.west.sync().revision.history.read(first.stream)
    @expect.expect(final_entries.length()).to_equal(2)
    @expect.expect_all(s => {
      s.expect(final_entries.map(e => e.batch)).to_equal([first, second])
      s
      .expect(final_entries[1].tail.version)
      .to_equal(Some(@eventing.StreamVersion(4L)))
    })
  })
}

///|
/// Verify concurrent root creation, stale lease rejection, and late linked-worktree appends.
pub async fn check_concurrent_roots_and_lease_race(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("events"), f => {
    let a = make_batch("A", "west")
    let b = make_batch("B", "east")
    let extra = make_batch("C", "late")
    ignore(f.west.append(a))
    ignore(f.east.append(b))
    let stale = f.west.prepare()
    let winner = f.east.sync().revision
    @expect.expect(stale.push() is Unconfirmed).to_be_true()
    @expect.expect(f.west.pending()).to_equal([a])
    let retry = f.west.prepare()
    ignore(f.linked.append(extra))
    @expect.expect(retry.push() is Sent).to_be_true()
    let after = f.east.sync().revision
    @expect.expect(
      after.scan(after=winner.history.cursor()).0.map(e => e.batch.id),
    ).to_equal([a.id])
    @expect.expect(f.west.pending()).to_equal([a, extra])
    let next = f.west.sync()
    @expect.expect(next.pending.is_empty()).to_be_true()
    @expect.expect(f.linked.published().commit_id()).to_equal(
      next.revision.commit_id(),
    )
    let all_ids = f.east.sync().revision.scan().0.map(e => e.batch.id)
    @expect.expect(all_ids).to_equal([a.id, b.id, extra.id])
  })
}

///|
/// Verify same-stream conflict reporting, dependent-batch blocking, and explicit replay approval.
pub async fn check_conflict_and_replay_approval(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("events"), f => {
    let start = make_batch("orders", "start")
    ignore(f.west.append(start))
    let initial = f.west.sync().revision
    ignore(f.east.sync())
    let base = initial.history.tail(start.stream)
    let west = make_batch("orders", "west", base~)
    let east = make_batch("orders", "east", base~)
    ignore(f.west.append(west))
    let preview = f.west.preview(start.stream)
    let last = make_batch("orders", "close", base=preview[1].tail)
    ignore(f.west.append(last))
    ignore(f.east.append(east))
    let sibling = f.east.sync().revision
    let independent = make_batch("other", "separate")
    ignore(f.west.append(independent))
    let rejected = f.west.sync()
    guard rejected.outcome is Conflicted(failures) else {
      fail("expected explicit conflicts")
    }
    @expect.expect(failures.length()).to_equal(2)
    @expect.expect_all(s => {
      s.expect(failures[0].reason).to_equal(@journal.Block::Incompatible)
      s.expect(failures[1].reason).to_equal(@journal.Block::Dependency(west.id))
      s.expect(rejected.pending).to_equal([west, last])
      s
      .expect(rejected.revision.history.read(independent.stream).length())
      .to_equal(1)
      s
      .expect(rejected.revision.history.read(start.stream))
      .to_equal(sibling.history.read(start.stream))
    })
    let approved = f.west.sync(replay=(batch, seen) => {
      if (batch == west && seen.length() == 2 && seen[1].batch == east) ||
        (batch == last && seen.length() == 3 && seen[2].batch == west) {
        AcceptReplay
      } else {
        RejectReplay
      }
    })
    @expect.expect(approved.pending.is_empty()).to_be_true()
    let entries = f.east.sync().revision.history.read(start.stream)
    @expect.expect(entries.map(e => e.batch)).to_equal([start, east, west, last])
  })
}

///|
/// Verify capacity limits reject oversized appends and isolate capacity conflicts from unrelated streams.
pub async fn check_capacity_limits_and_isolation(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("events"), f => {
    let stream = @eventing.StreamId("full")
    let payload = Bytes::make(3145728, b'x')
    let large = (name : String, base : @journal.Prefix) => {
      @journal.Batch(@journal.BatchId(name), stream, base, [
        @journal.Event(@eventing.EventId(name), payload),
      ])
    }
    let west = large("large-west", @journal.Prefix::empty())
    let east = large("large-east", @journal.Prefix::empty())
    let independent = make_batch("other", "small")
    ignore(f.west.append(west))
    ignore(f.west.append(independent))
    ignore(f.east.append(east))
    let published = f.east.sync().revision
    let rejected = try {
      ignore(f.east.append(large("too-large", published.history.tail(stream))))
      false
    } catch {
      @journal.JournalError::LimitExceeded(_) => true
      err => raise err
    }
    @expect.expect(rejected).to_be_true()
    let result = f.west.sync(replay=(_, _) => AcceptReplay)
    guard result.outcome is Conflicted(blocks) else {
      fail("missing capacity conflict")
    }
    @expect.expect(blocks.length()).to_equal(1)
    @expect.expect_all(s => {
      s.expect(blocks[0].reason).to_equal(@journal.Block::Capacity)
      s.expect(result.pending.map(b => b.id)).to_equal([west.id])
      s
      .expect(result.revision.history.read(independent.stream)[0].batch)
      .to_equal(independent)
    })
  })
}

///|
/// Verify archive sealing, publication, cross-clone verification, restore, and subsequent tail appends.
pub async fn check_archive_sealing_and_restore(
  harness : GitJournalHarness,
) -> Unit {
  with_fixture(harness, @journal.Branch("__mission-control__"), f => {
    let batch = make_batch("A", "a1")
    ignore(f.west.append(batch))
    let base = f.west.sync().revision
    guard base.commit_id() is Some(locator) else { fail("no publication") }
    let version = @eventing.StreamVersion(2L)
    let entries = base.history.archive_entries(batch.stream, version)
    let archive = @archives.seal(
      source=@archives.Source(identity=f.branch.as_string(), locator~),
      stream=batch.stream,
      entries~,
      schema=@eventing.SchemaVersion(1),
      summary=b"two",
    )
    ignore(f.west.sync(archives=[archive]))
    ignore(f.east.sync())
    ignore(
      f.east.append(make_batch("A", "a2", base=base.history.tail(batch.stream))),
    )
    let latest = f.east.sync().revision
    @expect.expect(latest.archives).to_equal([archive])
    @expect.expect(latest.archives[0].restore(Some(entries)).detail()).to_equal(
      entries,
    )
    @expect.expect(latest.scan(after=base.history.cursor()).0.length()).to_equal(
      1,
    )
  })
}

///|
/// Execute all shared `GitBackend` conformance checks against `harness`.
pub async fn run_all_conformance_checks(harness : GitJournalHarness) -> Unit {
  check_offline_queue_and_linked_worktree(harness)
  check_orphan_branch_and_lost_ack(harness)
  check_concurrent_roots_and_lease_race(harness)
  check_conflict_and_replay_approval(harness)
  check_capacity_limits_and_isolation(harness)
  check_archive_sealing_and_restore(harness)
}
