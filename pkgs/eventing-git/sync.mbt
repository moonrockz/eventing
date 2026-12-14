///|
/// Bound network races separately from local ref contention.
pub struct Attempts {
  priv count : Int32
}

///|
/// Permit one to sixteen publication attempts in one sync call.
pub fn Attempts::Attempts(count : Int32) -> Attempts raise GitError {
  if count < 1 || count > 16 {
    raise InvalidAttempts(count)
  }
  { count, }
}

///|
/// Try at most three times by default.
pub fn Attempts::default() -> Attempts {
  { count: 3, }
}

///|
/// The selected batches and conflicts are fixed at preparation time.
/// Later local appends never enter this publication.
pub struct Publication {
  priv journal : Journal
  priv parent : Revision
  priv candidate : Revision
  plan : @journal.Plan
}

///|
/// A positive response still requires local acknowledgment. A negative
/// response can mean a race or a lost reply. Fetch again in either case.
pub(all) enum Push {
  NoChange
  Sent
  Unconfirmed
}

///|
/// Capture a local queue before network I/O. Build one child of the
/// observed tip, or an independent root for a missing branch.
pub async fn Journal::prepare(
  self : Journal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision = (
    _,
    _,
  ) => RejectReplay,
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> Publication {
  self.prepare_snapshot(self.snapshot(), replay~, archives~)
}

///|
async fn Journal::prepare_snapshot(
  self : Journal,
  state : Snapshot,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision,
  archives~ : ReadOnlyArray[@archives.Archive],
) -> Publication {
  let parent = self.load(self.fetch())
  self.require_extension(state.published, parent)
  let records = parent.archives.iter().collect()
  for record in archives {
    if records.contains(record) {
      continue
    }
    guard record.source().identity() == self.branch.value &&
      Some(record.source().locator()) == parent.commit_id() else {
      raise GitError::InvalidObject("archive source revision")
    }
    ignore(
      record.restore(
        Some(parent.history.archive_entries(record.stream(), record.through())),
      ),
    )
    records.push(record)
  }
  let selected = ReadOnlyArray::from_array(records)
  let reserve = self.reservations({ ..parent, archives: selected, })
  let plan = parent.history.plan(state.pending, replay~, reserve~)
  if plan.additions.is_empty() && records.length() == parent.archives.length() {
    return { journal: self, parent, candidate: parent, plan, }
  }
  let draft : Revision = {
    tip: None,
    history: plan.history,
    archives: selected,
  }
  let commit = self.commit(self.files(draft), parent.tip)
  { journal: self, parent, candidate: { ..draft, tip: Some(commit), }, plan, }
}

///|
/// Send exactly one prepared change. The only proposed commit is an
/// immediate child of the expected parent. The exact lease also protects
/// first publication from a simultaneous creator. No local receipt changes.
pub async fn Publication::push(self : Publication) -> Push {
  guard self.candidate.tip != self.parent.tip && self.candidate.tip is Some(tip) else {
    return NoChange
  }
  let branch = self.journal.remote()
  let expected = self.parent.commit_id().unwrap_or("")
  let (code, _) = self.journal.run([
    "push",
    "--porcelain",
    "--no-follow-tags",
    "--recurse-submodules=no",
    "--force-with-lease=" + branch + ":" + expected,
    "origin",
    tip.0 + ":" + branch,
  ])
  if code == 0 {
    Sent
  } else {
    Unconfirmed
  }
}

///|
/// The result distinguishes an exhausted attempt budget from application
/// conflicts. Each result includes any unacknowledged local proposals.
pub(all) enum Outcome {
  Confirmed
  Deferred
  Conflicted(ReadOnlyArray[@journal.Conflict])
}

///|
/// A sync result pins the revision used to acknowledge local proposals.
pub struct SyncResult {
  revision : Revision
  pending : ReadOnlyArray[@journal.Batch]
  outcome : Outcome
}

///|
/// Reconcile and publish. Same-stream replay is denied unless the caller
/// approves the specific proposal against the observed stream. A network
/// failure leaves all unconfirmed proposals in the local ref.
pub async fn Journal::sync(
  self : Journal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision = (
    _,
    _,
  ) => RejectReplay,
  attempts~ : Attempts = Attempts::default(),
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> SyncResult {
  // Freeze the selection once. Later appends stay pending even if a
  // competing publisher forces us to retry against a new remote tip.
  let mut state = self.snapshot()
  for i in 0..<attempts.count {
    let publication = self.prepare_snapshot(state, replay~, archives~)
    let sent = publication.push()
    let revision = if sent is NoChange {
      publication.parent
    } else {
      self.load(self.fetch())
    }
    self.require_extension(publication.parent, revision)
    let accepted = if sent is Unconfirmed {
      revision.tip == publication.candidate.tip ||
      (
        publication.plan.additions
        .iter()
        .all(batch => {
          (revision.history.find(batch) catch { _ => None }) is Some(_)
        }) &&
        archives.iter().all(a => revision.archives.contains(a))
      )
    } else {
      self.require_extension(publication.candidate, revision)
      true
    }
    let pending = self.adopt(revision)
    if accepted {
      let conflicts = remaining_conflicts(publication.plan, pending)
      let outcome : Outcome = if conflicts.is_empty() {
        Confirmed
      } else {
        Conflicted(conflicts)
      }
      return { revision, pending, outcome, }
    }
    state = { ..state, published: revision, }
    if i + 1 == attempts.count {
      return { revision, pending, outcome: Deferred, }
    }
  }
  raise GitError::LocalContention
}

///|
/// A sibling can publish a rejected proposal while we wait for readback.
/// Report only proposals still present after exact-receipt reconciliation.
fn remaining_conflicts(
  plan : @journal.Plan,
  pending : ReadOnlyArray[@journal.Batch],
) -> ReadOnlyArray[@journal.Conflict] {
  if plan.conflicts.is_empty() || pending.is_empty() {
    return []
  }
  let indexed = Map([])
  for batch in pending {
    indexed[batch.id] = batch
  }
  ReadOnlyArray::from_array(
    plan.conflicts
    .iter()
    .filter(c => indexed.get(c.proposal.id) == Some(c.proposal))
    .collect(),
  )
}
