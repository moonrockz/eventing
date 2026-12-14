///|
/// Published data and pending proposals come from one atomic local ref.
/// Its parent pins the verified remote revision against local Git GC.
priv struct Snapshot {
  observed : Oid?
  published : Revision
  pending : Array[@journal.Batch]
}

///|
async fn Journal::snapshot(self : Journal) -> Snapshot {
  let observed = self.head()
  guard observed is Some(tip) else {
    return { observed, published: self.load(None), pending: [], }
  }
  let parent = self.parents(tip)
  let files = self.load_files(tip)
  guard files.length() == 1 && files.get("pending.json") is Some(content) else {
    raise GitError::InvalidObject("pending manifest")
  }
  let pending = @journal.decode(content)
  // A successful adoption already checked archive ancestry. The immutable
  // parent pins the same verified objects during offline reads.
  return { observed, published: self.load_tree(parent), pending, }
}

///|
/// Read the last published revision observed by this clone without network access.
pub async fn Journal::published(self : Journal) -> Revision {
  self.snapshot().published
}

///|
/// Read every unacknowledged proposal in local acceptance order, including
/// conflicts. Keep this queue separate from the published reader cursor.
pub async fn Journal::pending(self : Journal) -> ReadOnlyArray[@journal.Batch] {
  ReadOnlyArray::from_array(self.snapshot().pending)
}

///|
/// Read a local stream with its pending proposals. A conflict blocks that
/// stream until resolved. Unrelated streams remain readable.
pub async fn Journal::preview(
  self : Journal,
  stream : @eventing.StreamId,
) -> ReadOnlyArray[@journal.Entry] {
  let state = self.snapshot()
  state.preview(stream).read(stream)
}

///|
/// Plan the local stream in one pass without copying the entire published
/// history for each queued proposal.
fn Snapshot::preview(
  self : Snapshot,
  stream : @eventing.StreamId,
) -> @journal.History raise @journal.JournalError {
  let proposals = self.pending.filter(batch => batch.stream == stream)
  if proposals.is_empty() {
    return self.published.history
  }
  let plan = self.published.history.plan(proposals)
  if !plan.conflicts.is_empty() {
    match plan.conflicts[0].reason {
      Identity(key) => raise IdentityConflict(key)
      _ => raise ChangedPrefix(stream)
    }
  }
  plan.history
}

///|
/// A local receipt is provisional. Only Published contains a final placement.
#derive(Eq, Debug)
pub(all) enum Receipt {
  Queued(@journal.Batch)
  Published(@journal.Entry)
}

///|
/// Record a complete proposal offline. An identical retry returns its
/// existing receipt. A changed retry is an identity conflict.
pub async fn Journal::append(self : Journal, batch : @journal.Batch) -> Receipt {
  for _ in 0..<8 {
    let state = self.snapshot()
    if state.published.history.find(batch) is Some(entry) {
      return Published(entry)
    }
    let proposed_ids = Map([])
    for event in batch.events {
      proposed_ids[event.id] = true
    }
    for prior in state.pending {
      if prior.id == batch.id {
        if prior == batch {
          return Queued(prior)
        }
        raise @journal.JournalError::IdentityConflict(batch.id.as_string())
      }
      for event in prior.events {
        if proposed_ids.contains(event.id) {
          raise @journal.JournalError::IdentityConflict(event.id.as_string())
        }
      }
    }
    state.pending.push(batch)
    let reserve = self.reservations(state.published)
    let plan = state.published.history.plan(state.pending, reserve~)
    for rejected in plan.conflicts {
      if rejected.proposal.id == batch.id {
        match rejected.reason {
          Capacity =>
            raise @journal.JournalError::LimitExceeded(
              "published stream or tree",
            )
          Identity(key) => raise @journal.JournalError::IdentityConflict(key)
          _ => raise @journal.JournalError::ChangedPrefix(batch.stream)
        }
      }
    }
    if self.save(state.observed, state.published.tip, state.pending) {
      return Queued(batch)
    }
  }
  raise GitError::LocalContention
}

///|
/// Re-read the local queue after remote I/O. Drop only exact receipts, never
/// a proposal that arrived concurrently or merely reused the same key.
async fn Journal::adopt(
  self : Journal,
  revision : Revision,
) -> ReadOnlyArray[@journal.Batch] {
  for _ in 0..<8 {
    let current = self.snapshot()
    self.require_extension(current.published, revision)
    let remaining = []
    for batch in current.pending {
      let found = revision.history.find(batch) catch {
        IdentityConflict(_) => None
        error => raise error
      }
      if found is None {
        remaining.push(batch)
      }
    }
    if (
        current.published.tip == revision.tip &&
        remaining.length() == current.pending.length()
      ) ||
      self.save(current.observed, revision.tip, remaining) {
      return ReadOnlyArray::from_array(remaining)
    }
  }
  raise GitError::LocalContention
}
