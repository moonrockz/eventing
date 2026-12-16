///|
#derive(ToJson, FromJson)
priv struct Manifest {
  format : Int32
  branch : String
  streams : Array[(String, String)]
  archives : Array[String]
}

///|
/// A pinned published view. A fresh offline journal has no commit.
pub struct Revision {
  priv tip : Oid?
  history : History
  archives : ReadOnlyArray[@archives.Archive]
}

///|
/// The Git commit that supplied this view, or None before publication.
pub fn Revision::commit_id(self : Revision) -> String? {
  self.tip.map(oid => oid.as_string())
}

///|
/// The validated Git commit OID that supplied this view, or None before publication.
pub fn Revision::tip_oid(self : Revision) -> Oid? {
  self.tip
}

///|
/// Resume one reader on this revision. Persist the new cursor only after
/// all returned entries have been applied.
pub fn Revision::scan(
  self : Revision,
  after~ : Cursor = Cursor::start(),
) -> (ReadOnlyArray[Entry], Cursor) raise JournalError {
  (self.history.since(after), self.history.cursor())
}

///|
/// A local receipt is provisional. Only Published contains a final placement.
#derive(Eq, Debug)
pub(all) enum Receipt {
  Queued(Batch)
  Published(Entry)
}

///|
/// A positive response still requires local acknowledgment. A negative
/// response can mean a race or a lost reply. Fetch again in either case.
#derive(Eq, Debug)
pub(all) enum Push {
  NoChange
  Sent
  Unconfirmed
}

///|
/// The result distinguishes an exhausted attempt budget from application
/// conflicts. Each result includes any unacknowledged local proposals.
pub(all) enum Outcome {
  Confirmed
  Deferred
  Conflicted(ReadOnlyArray[Conflict])
}

///|
/// A sync result pins the revision used to acknowledge local proposals.
pub struct SyncResult {
  revision : Revision
  pending : ReadOnlyArray[Batch]
  outcome : Outcome
}

///|
/// Portable four-target Git journal coordinating offline pending proposals,
/// canonical tree verification, archive lineage checks, and CAS publication
/// against any `GitBackend`.
pub struct Journal {
  priv branch : Branch
  priv local_ref : LocalRef
  priv backend : &GitBackend
}

///|
/// Construct a portable `Journal` bound to `branch` and `backend`.
pub fn Journal::Journal(branch : Branch, backend : &GitBackend) -> Journal {
  { branch, local_ref: LocalRef::for_branch(branch), backend, }
}

///|
/// Construct a portable `Journal` bound to `branch` and `backend`.
pub fn Journal::with_backend(branch : Branch, backend : &GitBackend) -> Journal {
  Journal(branch, backend)
}

///|
/// Return the configured journal branch.
pub fn Journal::branch(self : Journal) -> Branch {
  self.branch
}

///|
/// Return the canonical local queue reference for this journal.
pub fn Journal::local_ref(self : Journal) -> LocalRef {
  self.local_ref
}

///|
/// The selected batches and conflicts are fixed at preparation time.
/// Later local appends never enter this publication.
pub struct Publication {
  priv journal : Journal
  priv parent : Revision
  priv candidate : Revision
  plan : Plan
}

///|
fn archive_file(id : String) -> String {
  "a-" + id + ".json"
}

///|
fn Journal::files(
  self : Journal,
  revision : Revision,
) -> Map[String, String] raise {
  let files = Map([])
  let streams = []
  let archives = []
  for stream in revision.history.streams() {
    let file = file_name(stream)
    if files.contains(file) {
      raise GitError::InvalidObject("stream path collision")
    }
    let batches = revision.history
      .read(stream)
      .iter()
      .map(e => e.batch)
      .collect()
    files[file] = encode(batches)
    streams.push((stream.as_string(), revision.history.tail(stream).digest))
  }
  for record in revision.archives {
    let id = record.identity().hex()
    let file = archive_file(id)
    if files.contains(file) {
      raise GitError::InvalidObject("duplicate archive")
    }
    files[file] = record.encode()
    archives.push(id)
  }
  archives.sort()
  let manifest : Manifest = {
    format: 1,
    branch: self.branch.as_string(),
    streams,
    archives,
  }
  files["manifest.json"] = ToJson::to_json(manifest).stringify()
  check_limits(files)
  files
}

///|
fn check_limits(files : Map[String, String]) -> Unit raise JournalError {
  guard files.length() <= max_tree_files else {
    raise LimitExceeded("tree entries")
  }
  let mut remaining = max_tree_total_bytes
  for _, content in files {
    let size = @utf8.encode(content).length()
    guard size <= max_blob_bytes && size <= remaining else {
      raise LimitExceeded("journal size")
    }
    remaining -= size
  }
}

///|
/// Reserve the exact encoded growth of each accepted batch in the current
/// draft. The log wrapper and manifest digest are fixed-width. Adding an
/// existing stream therefore grows only its batch array by a comma and the
/// new record. A new stream additionally claims a file and a manifest row.
fn Journal::reservations(
  self : Journal,
  revision : Revision,
) -> ((Batch) -> Bool) raise {
  let files = self.files(revision)
  let sizes = Map([])
  let mut total = 0
  for path, text in files {
    let size = @utf8.encode(text).length()
    sizes[path] = size
    total += size
  }
  let mut manifest = sizes["manifest.json"]
  let mut count = revision.history.streams().length()
  let wrapper = @utf8.encode(encode([])).length()
  let digest = Prefix::empty().digest
  batch => {
    let name = file_name(batch.stream)
    let size = @utf8.encode(encode([batch])).length()
    match sizes.get(name) {
      Some(previous) => {
        let growth = size - wrapper + 1
        guard previous + growth <= max_blob_bytes &&
          total + growth <= max_tree_total_bytes else {
          return false
        }
        sizes[name] = previous + growth
        total += growth
      }
      None => {
        let row = ToJson::to_json((batch.stream.as_string(), digest)).stringify()
        let extra = @utf8.encode(row).length() +
          (if count == 0 { 0 } else { 1 })
        guard sizes.length() < max_tree_files &&
          size <= max_blob_bytes &&
          manifest + extra <= max_blob_bytes &&
          total + size + extra <= max_tree_total_bytes else {
          return false
        }
        sizes[name] = size
        total += size + extra
        manifest += extra
        count += 1
      }
    }
    true
  }
}

///|
async fn Journal::load_files(self : Journal, tip : Oid) -> Map[String, String] {
  let info = GitRemoteStore::read_commit(
    self.backend,
    tip,
    max_commit_bytes~,
    max_tree_bytes~,
    max_files=max_tree_files,
  )
  let files : Map[String, String] = Map([])
  let mut remaining = max_tree_total_bytes
  for entry in info.entries() {
    let limit = max_blob_bytes.min(remaining)
    guard entry.size() <= limit else {
      raise JournalError::LimitExceeded("blob")
    }
    let content = GitRemoteStore::read_blob(
      self.backend,
      entry.oid(),
      max_bytes=limit,
    )
    guard @utf8.encode(content).length() == entry.size() else {
      raise GitError::InvalidObject("blob bytes")
    }
    remaining -= entry.size()
    files[entry.path()] = content
  }
  files
}

///|
/// Compare exact canonical trees after parsing, including unknown files,
/// the stream-to-path mapping, field order, identities and prefix digests.
async fn Journal::load_tree(self : Journal, tip : Oid?) -> Revision {
  guard tip is Some(id) else {
    return { tip: None, history: History::from_committed([]), archives: [], }
  }
  let files = self.load_files(id)
  guard files.get("manifest.json") is Some(text) else {
    raise GitError::InvalidObject("missing manifest")
  }
  let manifest : Manifest = @json.from_json(@json.parse(text)) catch {
    _ => raise GitError::InvalidObject("manifest encoding")
  }
  guard manifest.format == 1 &&
    manifest.branch == self.branch.as_string() &&
    manifest.streams.length() + manifest.archives.length() + 1 == files.length() else {
    raise GitError::InvalidObject("manifest format or journal")
  }
  let batches = []
  let seen = Map([])
  for pair in manifest.streams {
    let stream = @eventing.StreamId(pair.0)
    let name = file_name(stream)
    guard !seen.contains(name) && files.get(name) is Some(content) else {
      raise GitError::InvalidObject("stream file")
    }
    seen[name] = true
    let log = decode(content)
    guard !log.is_empty() && log.all(b => b.stream == stream) else {
      raise GitError::InvalidObject("stream identity")
    }
    batches.append(log)
  }
  let history = History::from_committed(batches)
  let archives = []
  for key in manifest.archives {
    let name = archive_file(key)
    guard !seen.contains(name) && files.get(name) is Some(content) else {
      raise GitError::InvalidObject("archive file")
    }
    seen[name] = true
    let record = @archives.decode(content)
    guard record.identity().hex() == key &&
      record.source().identity() == self.branch.as_string() else {
      raise GitError::InvalidObject("archive identity")
    }
    ignore(
      record.restore(
        Some(history.archive_entries(record.stream(), record.through())),
      ),
    )
    archives.push(record)
  }
  let view : Revision = {
    tip,
    history,
    archives: ReadOnlyArray::from_array(archives),
  }
  for path, encoded in self.files(view) {
    guard files.get(path) == Some(encoded) else {
      raise GitError::InvalidObject("tree mismatch")
    }
  }
  view
}

///|
/// A published archive must actually be recoverable from its named ancestor.
/// Check a shared source only once and release each tree before opening the next.
async fn Journal::load(self : Journal, tip : Oid?) -> Revision {
  let view = self.load_tree(tip)
  let sources : Map[String, Array[@archives.Archive]] = Map([])
  for record in view.archives {
    let locator = record.source().locator()
    match sources.get(locator) {
      Some(group) => group.push(record)
      None => sources[locator] = [record]
    }
  }
  for locator, records in sources {
    let source = Oid(locator)
    guard Some(source) != tip else {
      raise GitError::InvalidObject("archive source revision")
    }
    let original = self.load_tree(Some(source))
    self.require_extension(original, view)
    for record in records {
      ignore(
        record.restore(
          Some(
            original.history.archive_entries(record.stream(), record.through()),
          ),
        ),
      )
    }
  }
  view
}

///|
async fn Journal::require_extension(
  self : Journal,
  previous : Revision,
  next : Revision,
) -> Unit {
  guard previous.tip is Some(old) else { return }
  if previous.tip == next.tip {
    return
  }
  guard next.tip is Some(tip) else { raise GitError::HistoryReplaced }
  let ancestor = GitRemoteStore::is_ancestor(self.backend, older=old, newer=tip)
  guard ancestor && previous.archives.iter().all(a => next.archives.contains(a)) else {
    raise GitError::HistoryReplaced
  }
  ignore(next.history.since(previous.history.cursor()))
}

///|
priv struct Snapshot {
  observed : QueueToken?
  published : Revision
  pending : Array[Batch]
}

///|
async fn Journal::snapshot(self : Journal) -> Snapshot {
  let record = LocalQueueStore::load_queue(self.backend, self.local_ref)
  guard record is Some(q) else {
    return { observed: None, published: self.load(None), pending: [], }
  }
  let pending = decode(q.pending_json)
  // A successful adoption already checked archive ancestry. The pinned
  // published OID retains the same verified objects during offline reads.
  return {
    observed: Some(q.token),
    published: self.load_tree(q.published),
    pending,
  }
}

///|
async fn Journal::save(
  self : Journal,
  observed : QueueToken?,
  published : Oid?,
  pending : Array[Batch],
) -> Bool {
  let encoded = encode(pending)
  guard @utf8.encode(encoded).length() <= max_blob_bytes else {
    raise JournalError::LimitExceeded("pending batches")
  }
  LocalQueueStore::cas_queue(
    self.backend,
    self.local_ref,
    expected=observed,
    published~,
    pending_json=encoded,
  )
}

///|
/// Read the last published revision observed by this clone without network access.
pub async fn Journal::published(self : Journal) -> Revision {
  self.snapshot().published
}

///|
/// Read every unacknowledged proposal in local acceptance order, including
/// conflicts. Keep this queue separate from the published reader cursor.
pub async fn Journal::pending(self : Journal) -> ReadOnlyArray[Batch] {
  ReadOnlyArray::from_array(self.snapshot().pending)
}

///|
/// Read a local stream with its pending proposals. A conflict blocks that
/// stream until resolved. Unrelated streams remain readable.
pub async fn Journal::preview(
  self : Journal,
  stream : @eventing.StreamId,
) -> ReadOnlyArray[Entry] {
  let state = self.snapshot()
  state.preview(stream).read(stream)
}

///|
fn Snapshot::preview(
  self : Snapshot,
  stream : @eventing.StreamId,
) -> History raise JournalError {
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
/// Record a complete proposal offline. An identical retry returns its
/// existing receipt. A changed retry is an identity conflict.
pub async fn Journal::append(self : Journal, batch : Batch) -> Receipt {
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
        raise JournalError::IdentityConflict(batch.id.as_string())
      }
      for event in prior.events {
        if proposed_ids.contains(event.id) {
          raise JournalError::IdentityConflict(event.id.as_string())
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
            raise JournalError::LimitExceeded("published stream or tree")
          Identity(key) => raise JournalError::IdentityConflict(key)
          _ => raise JournalError::ChangedPrefix(batch.stream)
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
) -> ReadOnlyArray[Batch] {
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

///|
/// Capture a local queue before network I/O. Build one child of the
/// observed tip, or an independent root for a missing branch.
pub async fn Journal::prepare(
  self : Journal,
  replay~ : (Batch, ReadOnlyArray[Entry]) -> Decision raise = (_, _) => {
    RejectReplay
  },
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> Publication {
  self.prepare_snapshot(self.snapshot(), replay~, archives~)
}

///|
async fn Journal::prepare_snapshot(
  self : Journal,
  state : Snapshot,
  replay~ : (Batch, ReadOnlyArray[Entry]) -> Decision raise,
  archives~ : ReadOnlyArray[@archives.Archive],
) -> Publication {
  let parent = self.load(
    GitRemoteStore::fetch_remote_tip(self.backend, self.branch),
  )
  self.require_extension(state.published, parent)
  let records = parent.archives.iter().collect()
  for record in archives {
    if records.contains(record) {
      continue
    }
    guard record.source().identity() == self.branch.as_string() &&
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
  let plan = parent.history.plan_checked(state.pending, replay~, reserve~)
  if plan.additions.is_empty() && records.length() == parent.archives.length() {
    return { journal: self, parent, candidate: parent, plan, }
  }
  let draft : Revision = {
    tip: None,
    history: plan.history,
    archives: selected,
  }
  let commit = GitRemoteStore::create_commit(
    self.backend,
    files=self.files(draft),
    parent=parent.tip,
  )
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
  if GitRemoteStore::cas_push(
      self.journal.backend,
      self.journal.branch,
      tip~,
      expected=self.parent.tip,
    ) {
    Sent
  } else {
    Unconfirmed
  }
}

///|
/// Reconcile and publish. Same-stream replay is denied unless the caller
/// approves the specific proposal against the observed stream. A network
/// failure leaves all unconfirmed proposals in the local ref.
pub async fn Journal::sync(
  self : Journal,
  replay~ : (Batch, ReadOnlyArray[Entry]) -> Decision raise = (_, _) => {
    RejectReplay
  },
  attempts~ : Attempts = Attempts::default(),
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> SyncResult {
  // Freeze the selection once. Later appends stay pending even if a
  // competing publisher forces us to retry against a new remote tip.
  let mut state = self.snapshot()
  for i in 0..<attempts.as_int32() {
    let publication = self.prepare_snapshot(state, replay~, archives~)
    let sent = publication.push()
    let revision = if sent is NoChange {
      publication.parent
    } else {
      self.load(GitRemoteStore::fetch_remote_tip(self.backend, self.branch))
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
    if i + 1 == attempts.as_int32() {
      return { revision, pending, outcome: Deferred, }
    }
  }
  raise GitError::LocalContention
}

///|
/// A sibling can publish a rejected proposal while we wait for readback.
/// Report only proposals still present after exact-receipt reconciliation.
fn remaining_conflicts(
  plan : Plan,
  pending : ReadOnlyArray[Batch],
) -> ReadOnlyArray[Conflict] {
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
