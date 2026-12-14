///|
async test "simultaneous roots, a linked worktree and a late append retain each batch exactly once" {
  with_clones(c => {
    let a = proposal("A", "west")
    let b = proposal("B", "east")
    let extra = proposal("C", "late")
    ignore(c.west.append(a))
    ignore(c.east.append(b))
    let stale = c.west.prepare()
    let winner = c.east.sync().revision
    @expect.expect(stale.push() is Unconfirmed).to_be_true()
    @expect.expect(c.west.pending()).to_equal([a])
    let retry = c.west.prepare()
    ignore(
      git(c.root + "/west", ["worktree", "add", "--detach", "../linked", "HEAD"]),
    )
    let linked = @git.Journal(c.root + "/linked", @git.Branch("events"))
    ignore(linked.append(extra))
    @expect.expect(retry.push() is Sent).to_be_true()
    let after = c.east.sync().revision
    @expect.expect(
      after.scan(after=winner.history.cursor()).0.map(e => e.batch.id),
    ).to_equal([a.id])
    @expect.expect(c.west.pending()).to_equal([a, extra])
    let next = c.west.sync()
    @expect.expect(next.pending.is_empty()).to_be_true()
    @expect.expect(linked.published().commit_id()).to_equal(
      next.revision.commit_id(),
    )
    let final_view = c.east.sync().revision
    @expect.expect(final_view.scan().0.map(e => e.batch.id)).to_equal([
      a.id,
      b.id,
      extra.id,
    ])
  })
}

///|
async test "sibling publication blocks dependent work until the caller approves replay" {
  with_clones(c => {
    let start = proposal("orders", "start")
    ignore(c.west.append(start))
    let initial = c.west.sync().revision
    ignore(c.east.sync())
    let base = initial.history.tail(start.stream)
    let west = proposal("orders", "west", base~)
    let east = proposal("orders", "east", base~)
    ignore(c.west.append(west))
    let preview = c.west.preview(start.stream)
    let last = proposal("orders", "close", base=preview[1].tail)
    ignore(c.west.append(last))
    let conflict = try {
      ignore(c.west.append(proposal("orders", "late", base~)))
      false
    } catch {
      @journal.JournalError::ChangedPrefix(_) => true
      err => raise err
    }
    @expect.expect(conflict).to_be_true()
    @expect.expect(c.west.pending()).to_equal([west, last])
    let stale = c.west.prepare()
    ignore(c.east.append(east))
    let sibling = c.east.sync().revision
    @expect.expect(stale.push() is Unconfirmed).to_be_true()
    let independent = proposal("other", "separate")
    ignore(c.west.append(independent))
    let rejected = c.west.sync()
    guard rejected.outcome is Conflicted(failures) else {
      fail("expected explicit conflicts")
    }
    @expect.expect(failures.length()).to_equal(2)
    @expect.expect_all(s => {
      s.expect(failures[0].reason).to_equal(Incompatible)
      s
      .expect(failures[0].observed)
      .to_equal(sibling.history.tail(start.stream))
      s.expect(failures[0].proposal.base).to_equal(base)
      s.expect(failures[1].reason).to_equal(Dependency(west.id))
      s.expect(rejected.pending).to_equal([west, last])
      s
      .expect(rejected.revision.history.read(start.stream))
      .to_equal(sibling.history.read(start.stream))
      s
      .expect(rejected.revision.history.read(independent.stream).length())
      .to_equal(1)
    })
    let approved = c.west.sync(replay=(batch, seen) => {
      if (batch == west && seen.length() == 2 && seen[1].batch == east) ||
        (batch == last && seen.length() == 3 && seen[2].batch == west) {
        AcceptReplay
      } else {
        RejectReplay
      }
    })
    @expect.expect(approved.pending.is_empty()).to_be_true()
    let entries = c.east.sync().revision.history.read(start.stream)
    @expect.expect(entries.map(e => e.batch)).to_equal([start, east, west, last])
    @expect.expect(entries[3].tail.version).to_equal(
      Some(@eventing.StreamVersion(8L)),
    )
    @expect.expect(c.west.append(west)).to_equal(Published(entries[2]))
  })
}

///|
async test "refused first push leaves an entire local batch recoverable" {
  with_clones(c => {
    let batch = proposal("A", "retry")
    ignore(c.west.append(batch))
    let remote = c.root + "/origin.git"
    ignore(git(remote, ["config", "receive.hideRefs", "refs/heads/events"]))
    let result = c.west.sync(attempts=@git.Attempts(1))
    @expect.expect(result.outcome is Deferred).to_be_true()
    @expect.expect(result.pending).to_equal([batch])
    @expect.expect(c.west.published().commit_id()).to_equal(None)
    ignore(git(remote, ["config", "--unset", "receive.hideRefs"]))
    @expect.expect(c.west.sync().outcome is Confirmed).to_be_true()
    @expect.expect(c.east.sync().revision.history.read(batch.stream)[0].batch).to_equal(
      batch,
    )
  })
}

///|
async test "remote reuse of an event identity stays a conflict even with replay approval" {
  with_clones(c => {
    let first = proposal("A", "same")
    let second = proposal("B", "same")
    ignore(c.west.append(first))
    ignore(c.east.append(second))
    ignore(c.west.sync())
    let result = c.east.sync(replay=(_, _) => AcceptReplay)
    guard result.outcome is Conflicted(failures) else {
      fail("expected identity conflict")
    }
    @expect.expect(failures[0].reason).to_equal(Identity("same"))
    @expect.expect(result.pending).to_equal([second])
    @expect.expect(result.revision.history.streams()).to_equal([first.stream])
  })
}

///|
async test "a full remote stream cannot stall an unrelated publication or accept an oversized local append" {
  with_clones(c => {
    let stream = @eventing.StreamId("full")
    let payload = Bytes::make(3145728, b'x')
    let large = (name : String, base : @journal.Prefix) => {
      @journal.Batch(@journal.BatchId(name), stream, base, [
        @journal.Event(@eventing.EventId(name), payload),
      ])
    }
    let west = large("large-west", @journal.Prefix::empty())
    let east = large("large-east", @journal.Prefix::empty())
    let independent = proposal("other", "small")
    ignore(c.west.append(west))
    ignore(c.west.append(independent))
    ignore(c.east.append(east))
    let published = c.east.sync().revision
    let rejected = try {
      ignore(c.east.append(large("too-large", published.history.tail(stream))))
      false
    } catch {
      @journal.JournalError::LimitExceeded(_) => true
      err => raise err
    }
    @expect.expect(rejected).to_be_true()
    @expect.expect(c.east.pending().is_empty()).to_be_true()
    let result = c.west.sync(replay=(_, _) => AcceptReplay)
    guard result.outcome is Conflicted(blocks) else {
      fail("missing capacity conflict")
    }
    @expect.expect_all(s => {
      s.expect(blocks.length()).to_equal(1)
      s.expect(blocks[0].reason).to_equal(Capacity)
      s.expect(result.pending.map(batch => batch.id)).to_equal([west.id])
      s
      .expect(result.revision.history.tail(stream))
      .to_equal(published.history.tail(stream))
      s
      .expect(result.revision.history.read(independent.stream)[0].batch)
      .to_equal(independent)
    })
  })
}
