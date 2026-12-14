///|
/// Model the host's committed cache pointer separately from work in progress.
/// The retained history has no operation that can remove a stored event.
priv struct ArchiveWorld {
  mut retained : @journal.History?
  mut published : @archives.Publication?
  mut visible : @archives.Cache?
  mut prepared : @archives.Cache?
  mut proof : @archives.VerifiedArchive?
  mut report : Int32?
}

///|
fn ArchiveWorld::create() -> ArchiveWorld {
  {
    retained: None,
    published: None,
    visible: None,
    prepared: None,
    proof: None,
    report: None,
  }
}

///|
fn ArchiveWorld::initialize(self : ArchiveWorld) -> Unit raise {
  let stream = @eventing.StreamId("A")
  let batch = @journal.Batch(
    @journal.BatchId("b1"),
    stream,
    @journal.Prefix::empty(),
    [
      @journal.Event(@eventing.EventId("e1"), b"open"),
      @journal.Event(@eventing.EventId("e2"), b"close"),
    ],
  )
  let history = @journal.History::from_committed([batch])
  let entries = history.archive_entries(stream, @eventing.StreamVersion(2L))
  let record = @archives.seal(
    source=@archives.Source(identity="team", locator="tip-1"),
    stream~,
    entries~,
    schema=@eventing.SchemaVersion::first(),
    summary=b"two",
  )
  self.retained = Some(history)
  self.published = Some(
    Published(
      revision=@archives.Revision("rev-1"),
      archive_id=record.identity(),
    ),
  )
  self.visible = Some(@archives.decode(record.encode()).restore(Some(entries)))
}

///|
fn ArchiveWorld::read(
  self : ArchiveWorld,
) -> ReadOnlyArray[@archives.Entry] raise {
  let archive = self.visible.unwrap().archive()
  self.retained.unwrap().archive_entries(archive.stream(), archive.through())
}

///|
fn ArchiveWorld::verify(self : ArchiveWorld) -> Unit raise {
  let archive = self.visible.unwrap().archive()
  let entries = self.read()
  self.proof = Some(
    archive.verify(
      published=self.published.unwrap(),
      supported=@eventing.SchemaVersion::first(),
      read=(source, stream, through) => {
        if source.identity() == "team" &&
          source.locator() == "tip-1" &&
          stream == archive.stream() &&
          through == entries[1].version {
          Some(entries)
        } else {
          None
        }
      },
      compare=(summary, prefix) => {
        if summary == b"two" && prefix.length() == 2 {
          Reproduced
        } else {
          Mismatch
        }
      },
    ),
  )
}

///|
fn ArchiveWorld::prepare_eviction(self : ArchiveWorld) -> Unit raise {
  self.prepared = Some(
    self.visible
    .unwrap()
    .evict(
      self.proof.unwrap(),
      retention=EvictLocalCopy,
      current=self.published.unwrap(),
    ),
  )
}

///|
fn ArchiveWorld::commit(self : ArchiveWorld) -> Unit {
  self.visible = Some(self.prepared.unwrap())
  self.prepared = None
  self.proof = None
}

///|
fn ArchiveWorld::unavailable(self : ArchiveWorld) -> Unit raise {
  let cache = self.visible.unwrap()
  let result = Ok(cache.detail()) catch { err => Err(err) }
  @expect.expect_all(s => {
    s.expect(result is Err(DetailUnavailable)).to_be_true()
    s
    .expect(cache.archive().summary(@eventing.SchemaVersion::first()))
    .to_equal(b"two")
    s.expect(self.read().length()).to_equal(2)
  })
}

///|
impl @moonspec.World for ArchiveWorld with fn configure(self, setup) {
  setup.given0("a published summary of two events", () => self.initialize())
  setup.given0("a verified retained prefix", () => self.verify())
  setup.given0("an evicted local copy", () => {
    self.initialize()
    self.verify()
    self.prepare_eviction()
    self.commit()
  })
  setup.when0("the host prepares eviction", () => self.prepare_eviction())
  setup.when0("the host prepares restore", () => {
    self.prepared = Some(
      self.visible.unwrap().archive().restore(Some(self.read())),
    )
  })
  setup.when0("the host commits the replacement", () => self.commit())
  setup.when0("the host restarts", () => {
    self.prepared = None
    self.proof = None
  })
  setup.then0("readers see the original events and their summary", () => {
    let cache = self.visible.unwrap()
    let entries = cache.detail()
    @expect.expect_all(s => {
      s.expect(entries).to_equal(self.read())
      s.expect(entries[0].id.as_string()).to_equal("e1")
      s.expect(entries[1].id.as_string()).to_equal("e2")
      s.expect(entries[0].canonical).to_equal(b"open")
      s.expect(entries[1].canonical).to_equal(b"close")
      s
      .expect(cache.archive().summary(@eventing.SchemaVersion::first()))
      .to_equal(b"two")
    })
  })
  setup.then0("only the summary is available locally", () => self.unavailable())
  setup.when0("the retained reader returns no data or an incomplete prefix", () => {
    let archive = self.visible.unwrap().archive()
    let entries = self.read()
    let offline = Ok(archive.restore(None)) catch { err => Err(err) }
    let partial = Ok(archive.restore(Some([entries[0]]))) catch {
      err => Err(err)
    }
    let changed = Ok(
      archive.restore(
        Some([entries[0], { ..entries[1], canonical: b"changed", }]),
      ),
    ) catch {
      err => Err(err)
    }
    @expect.expect_all(s => {
      s.expect(offline is Err(DetailUnavailable)).to_be_true()
      s.expect(partial is Err(PrefixMismatch)).to_be_true()
      s.expect(changed is Err(PrefixMismatch)).to_be_true()
    })
  })
  setup.when0("report verification fails", () => {
    let archive = self.visible.unwrap().archive()
    let entries = self.read()
    let result = Ok(
      archive.verify(
        published=self.published.unwrap(),
        supported=@eventing.SchemaVersion::first(),
        read=(_, _, _) => Some(entries),
        compare=(_, _) => Mismatch,
      ),
    ) catch {
      err => Err(err)
    }
    @expect.expect(result is Err(ReportMismatch)).to_be_true()
  })
  setup.when0("verification cannot read the retained copy", () => {
    let archive = self.visible.unwrap().archive()
    let called = Ref(false)
    let entries = self.read()
    let changed : ReadOnlyArray[@archives.Entry] = [
      entries[0],
      { ..entries[1], canonical: b"changed", },
    ]
    let verify = fn(copy : ReadOnlyArray[@archives.Entry]?) {
      Ok(
        archive.verify(
          published=self.published.unwrap(),
          supported=@eventing.SchemaVersion::first(),
          read=(_, _, _) => copy,
          compare=(_, _) => {
            called.val = true
            Reproduced
          },
        ),
      ) catch {
        err => Err(err)
      }
    }
    @expect.expect_all(s => {
      s.expect(verify(None) is Err(DetailUnavailable)).to_be_true()
      s.expect(verify(Some(changed)) is Err(PrefixMismatch)).to_be_true()
      s.expect(called.val).to_be_false()
    })
  })
  setup.when0("the publication or retention decision changes before eviction", () => {
    let cache = self.visible.unwrap()
    let archive = cache.archive()
    let proof = self.proof.unwrap()
    let attempt = fn(
      current : @archives.Publication,
      retention : @archives.Retention,
    ) {
      Ok(cache.evict(proof, retention~, current~)) catch {
        err => Err(err)
      }
    }
    let changed : @archives.Publication = Published(
      revision=@archives.Revision("rev-2"),
      archive_id=archive.identity(),
    )
    let mismatched : @archives.Publication = Published(
      revision=@archives.Revision("rev-1"),
      archive_id=archive.summary_digest(),
    )
    @expect.expect_all(s => {
      s
      .expect(attempt(self.published.unwrap(), Hold) is Err(RetentionHold))
      .to_be_true()
      s
      .expect(attempt(Pending, EvictLocalCopy) is Err(PendingEvents))
      .to_be_true()
      s
      .expect(attempt(Conflicted, EvictLocalCopy) is Err(UnresolvedConflict))
      .to_be_true()
      s
      .expect(attempt(changed, EvictLocalCopy) is Err(RevisionChanged))
      .to_be_true()
      s
      .expect(attempt(mismatched, EvictLocalCopy) is Err(ManifestMismatch))
      .to_be_true()
    })
  })
  setup.when0("a third event is published", () => {
    let archive = self.visible.unwrap().archive()
    let stream = archive.stream()
    let history = self.retained.unwrap()
    let next = history.append(
      @journal.Batch(@journal.BatchId("b2"), stream, history.tail(stream), [
        @journal.Event(@eventing.EventId("e3"), b"reopen"),
      ]),
    )
    let events = next.archive_entries(stream, @eventing.StreamVersion(3L))
    self.retained = Some(next)
    let at_boundary = @archives.seal(
      source=archive.source(),
      stream~,
      schema=archive.schema(),
      entries=self.read(),
      summary=b"two",
    )
    self.report = Some(
      archive.report(
        supported=@eventing.SchemaVersion::first(),
        prefix_digest=at_boundary.prefix_digest(),
        tail=ReadOnlyArray::from_array(events[archive.count().to_int():]),
        combine=(summary, events) => {
          if summary == b"two" {
            2 + events.length()
          } else {
            0
          }
        },
      ),
    )
  })
  setup.then0("the report counts the third event exactly once", () => {
    let archive = self.visible.unwrap().archive()
    @expect.expect_all(s => {
      s.expect(self.report).to_equal(Some(3))
      s
      .expect(archive.covers(archive.stream(), @eventing.StreamVersion(3L)))
      .to_be_false()
      s
      .expect(self.retained.unwrap().tail(archive.stream()).version)
      .to_equal(Some(@eventing.StreamVersion(3L)))
    })
  })
}

///|
let scenarios : String =
  #|Feature: A retained stream stays recoverable
  #|  Scenario: Interruption before local eviction
  #|    Given a published summary of two events
  #|    And a verified retained prefix
  #|    When the host prepares eviction
  #|    And the host restarts
  #|    Then readers see the original events and their summary
  #|
  #|  Scenario: Interruption after local eviction
  #|    Given a published summary of two events
  #|    And a verified retained prefix
  #|    When the host prepares eviction
  #|    And the host commits the replacement
  #|    And the host restarts
  #|    Then only the summary is available locally
  #|
  #|  Scenario: Interruption before restore
  #|    Given an evicted local copy
  #|    When the host prepares restore
  #|    And the host restarts
  #|    Then only the summary is available locally
  #|
  #|  Scenario: Interruption after restore
  #|    Given an evicted local copy
  #|    When the host prepares restore
  #|    And the host commits the replacement
  #|    And the host restarts
  #|    Then readers see the original events and their summary
  #|
  #|  Scenario: Offline or invalid restore
  #|    Given an evicted local copy
  #|    When the retained reader returns no data or an incomplete prefix
  #|    Then only the summary is available locally
  #|
  #|  Scenario: Required reports cannot be reproduced
  #|    Given a published summary of two events
  #|    When report verification fails
  #|    Then readers see the original events and their summary
  #|
  #|  Scenario: Missing or corrupt retained history
  #|    Given a published summary of two events
  #|    When verification cannot read the retained copy
  #|    Then readers see the original events and their summary
  #|
  #|  Scenario: Hold, new revision, changed manifest, pending work or conflict
  #|    Given a published summary of two events
  #|    And a verified retained prefix
  #|    When the publication or retention decision changes before eviction
  #|    Then readers see the original events and their summary
  #|
  #|  Scenario: A newer event follows the summary
  #|    Given an evicted local copy
  #|    When a third event is published
  #|    Then the report counts the third event exactly once

///|
test "verified local eviction, recovery and tail replay" {
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text("stream_archives.feature", scenarios),
  ])
  options.no_color(true)
  @moonspec.run_or_fail_sync(ArchiveWorld::create, options)
}
