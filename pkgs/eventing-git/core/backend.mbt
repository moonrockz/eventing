///|
/// Maximum encoded byte length of a single journal blob (8 MiB).
pub let max_blob_bytes : Int32 = 8388608

///|
/// Maximum total encoded byte length across all blobs in a published tree (32 MiB).
pub let max_tree_total_bytes : Int32 = 33554432

///|
/// Maximum number of files in a published journal tree.
pub let max_tree_files : Int32 = 1024

///|
/// Maximum encoded byte length of a Git commit object inspected before loading (64 KiB).
pub let max_commit_bytes : Int32 = 65536

///|
/// Maximum encoded byte length of a Git tree object inspected before loading (128 KiB).
pub let max_tree_bytes : Int32 = 131072

///|
/// A Git journal transport or backend error. Never include private remote URLs or tokens.
#derive(Eq, Debug)
pub(all) suberror GitError {
  InvalidBranch(String)
  InvalidAttempts(Int32)
  CommandFailed(String, Int32)
  InvalidObject(String)
  LocalContention
  HistoryReplaced
}

///|
/// A validated full SHA-1 (40 hex) or SHA-256 (64 hex) Git object identifier.
#derive(Eq, Compare, Hash, Debug)
pub struct Oid {
  priv value : String
}

///|
/// Parse a full lowercase hexadecimal SHA-1 or SHA-256 object identifier.
pub fn Oid::Oid(text : String) -> Oid raise GitError {
  guard (text.length() == 40 || text.length() == 64) &&
    text.iter().all(c => c is ('0'..<='9' | 'a'..<='f')) else {
    raise InvalidObject("object name")
  }
  { value: text, }
}

///|
/// Return the validated hexadecimal object identifier string.
pub fn Oid::as_string(self : Oid) -> String {
  self.value
}

///|
/// Named branch for this journal on origin. Permit simple portable names.
#derive(Eq, Compare, Hash, Debug)
pub struct Branch {
  priv value : String
}

///|
/// Use 1 to 128 ASCII letters, digits, hyphens and underscores. Start with
/// a letter or underscore, and include at least one letter or digit. Use a
/// branch dedicated to journal data.
pub fn Branch::Branch(text : String) -> Branch raise GitError {
  guard text.length() >= 1 &&
    text.length() <= 128 &&
    text[0] is ('a'..<='z' | 'A'..<='Z' | '_') &&
    text
    .iter()
    .all(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '-' | '_')) &&
    text.iter().any(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9')) else {
    raise InvalidBranch(text)
  }
  { value: text, }
}

///|
/// Return the validated branch name string.
pub fn Branch::as_string(self : Branch) -> String {
  self.value
}

///|
/// Return the full remote branch reference (`refs/heads/<branch>`).
pub fn Branch::remote_ref(self : Branch) -> String {
  "refs/heads/" + self.value
}

///|
/// Validated local queue reference derived deterministically from a `Branch`.
#derive(Eq, Compare, Hash, Debug)
pub struct LocalRef {
  priv value : String
}

///|
/// Derive the canonical local queue reference for `branch`.
pub fn LocalRef::for_branch(branch : Branch) -> LocalRef {
  {
    value: "refs/eventing/journals/" +
    @digest.sha256_hex(@utf8.encode(branch.remote_ref())),
  }
}

///|
/// Return the canonical local reference string.
pub fn LocalRef::as_string(self : LocalRef) -> String {
  self.value
}

///|
/// Bound network races separately from local ref contention.
#derive(Eq, Compare, Hash, Debug)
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
/// Return the validated attempt count.
pub fn Attempts::as_int32(self : Attempts) -> Int32 {
  self.count
}

///|
/// A validated flat `100644` blob entry inside a journal commit root tree.
#derive(Eq, Debug)
pub struct TreeEntry {
  priv path : String
  priv oid : Oid
  priv size : Int32
}

///|
/// Construct a checked flat tree entry. Rejects non-portable paths and sizes outside `0..=max_blob_bytes`.
pub fn TreeEntry::TreeEntry(
  path~ : String,
  oid~ : Oid,
  size~ : Int32,
) -> TreeEntry raise {
  guard path.length() >= 1 &&
    path.length() <= 80 &&
    path.iter().all(c => c is ('a'..<='z' | '0'..<='9' | '-' | '.')) else {
    raise GitError::InvalidObject("tree entry")
  }
  guard size >= 0 && size <= max_blob_bytes else {
    raise JournalError::LimitExceeded("blob")
  }
  { path, oid, size, }
}

///|
/// Return the validated flat file name of this tree entry.
pub fn TreeEntry::path(self : TreeEntry) -> String {
  self.path
}

///|
/// Return the blob object identifier of this tree entry.
pub fn TreeEntry::oid(self : TreeEntry) -> Oid {
  self.oid
}

///|
/// Return the checked byte size of this tree entry's blob.
pub fn TreeEntry::size(self : TreeEntry) -> Int32 {
  self.size
}

///|
/// Verified single-parent commit metadata and flat root tree entries returned by a `GitRemoteStore`.
#derive(Eq, Debug)
pub struct CommitInfo {
  priv oid : Oid
  priv parent : Oid?
  priv entries : ReadOnlyArray[TreeEntry]
}

///|
/// Construct checked commit metadata. Rejects duplicate paths or entry counts exceeding `max_tree_files`.
pub fn CommitInfo::CommitInfo(
  oid~ : Oid,
  parent~ : Oid?,
  entries~ : ArrayView[TreeEntry],
) -> CommitInfo raise {
  guard entries.length() <= max_tree_files else {
    raise GitError::InvalidObject("tree entry")
  }
  let seen : Map[String, Bool] = Map([])
  let mut total = 0
  for entry in entries {
    guard !seen.contains(entry.path) else {
      raise GitError::InvalidObject("tree entry")
    }
    seen[entry.path] = true
    guard entry.size <= max_tree_total_bytes - total else {
      raise JournalError::LimitExceeded("blob")
    }
    total += entry.size
  }
  { oid, parent, entries: ReadOnlyArray::from_array(entries.to_owned()), }
}

///|
/// Return the commit object identifier.
pub fn CommitInfo::oid(self : CommitInfo) -> Oid {
  self.oid
}

///|
/// Return the optional single parent commit identifier.
pub fn CommitInfo::parent(self : CommitInfo) -> Oid? {
  self.parent
}

///|
/// Return the immutable flat root tree entries.
pub fn CommitInfo::entries(self : CommitInfo) -> ReadOnlyArray[TreeEntry] {
  self.entries
}

///|
/// Opaque compare-and-swap token representing the observed version of a local queue record.
#derive(Eq, Compare, Hash, Debug)
pub struct QueueToken {
  priv value : String
}

///|
/// Parse a non-empty queue concurrency token.
pub fn QueueToken::QueueToken(value : String) -> QueueToken raise GitError {
  guard !value.is_empty() else { raise InvalidObject("queue token") }
  { value, }
}

///|
/// Derive a `QueueToken` from a validated Git `Oid`.
pub fn QueueToken::from_oid(oid : Oid) -> QueueToken {
  { value: oid.value, }
}

///|
/// Return the raw token string.
pub fn QueueToken::as_string(self : QueueToken) -> String {
  self.value
}

///|
/// Atomic local queue snapshot pairing a CAS token, optional pinned published tip, and encoded pending batches.
#derive(Eq, Debug)
pub struct QueueRecord {
  token : QueueToken
  published : Oid?
  pending_json : String
}

///|
/// Construct a `QueueRecord`.
pub fn QueueRecord::QueueRecord(
  token~ : QueueToken,
  published~ : Oid?,
  pending_json~ : String,
) -> QueueRecord {
  { token, published, pending_json, }
}

///|
/// Open four-target port for atomic local pending queue persistence and compare-and-swap updates.
pub(open) trait LocalQueueStore {
  /// Load the current local queue record for `local_ref`, or `None` when absent.
  async fn load_queue(Self, LocalRef) -> QueueRecord?
  /// Atomically replace the local queue record for `local_ref` when its current token matches `expected`.
  /// Returns `true` when the CAS update succeeded and `false` on concurrent local contention.
  async fn cas_queue(
    Self,
    LocalRef,
    expected~ : QueueToken?,
    published~ : Oid?,
    pending_json~ : String,
  ) -> Bool
}

///|
/// Open four-target port for reading, verifying, creating, and CAS-pushing Git journal commits.
pub(open) trait GitRemoteStore {
  /// Query the remote branch tip and ensure its commit, tree, blobs, and ancestors are readable.
  async fn fetch_remote_tip(Self, Branch) -> Oid?
  /// Inspect a single-parent commit and its flat `100644` blob entries, checking object size limits before loading.
  async fn read_commit(
    Self,
    Oid,
    max_commit_bytes~ : Int32,
    max_tree_bytes~ : Int32,
    max_files~ : Int32,
  ) -> CommitInfo
  /// Read UTF-8 blob text for `oid`, enforcing `max_bytes` before materializing the payload.
  async fn read_blob(Self, Oid, max_bytes~ : Int32) -> String
  /// Return `true` when `older` is an ancestor of (or equal to) `newer`.
  async fn is_ancestor(Self, older~ : Oid, newer~ : Oid) -> Bool
  /// Create an immutable commit with flat blob `files` and optional single `parent`.
  async fn create_commit(Self, files~ : Map[String, String], parent~ : Oid?) -> Oid
  /// Atomically advance `branch` on the remote from `expected` (or absent when `None`) to `tip`.
  /// Returns `true` when acknowledged and `false` when unconfirmed or contested.
  async fn cas_push(Self, Branch, tip~ : Oid, expected~ : Oid?) -> Bool
}

///|
/// Composite four-target Git journal backend combining local queue storage and remote object transport.
pub(open) trait GitBackend: LocalQueueStore + GitRemoteStore {}

///|
/// Compose any `LocalQueueStore` and `GitRemoteStore` into one `GitBackend`.
pub struct SplitGitBackend[Q, R] {
  priv queue : Q
  priv remote : R
}

///|
/// Combine `queue` and `remote` into a `SplitGitBackend`.
pub fn[Q, R] SplitGitBackend::SplitGitBackend(
  queue~ : Q,
  remote~ : R,
) -> SplitGitBackend[Q, R] {
  { queue, remote, }
}

///|
pub impl[Q : LocalQueueStore, R] LocalQueueStore for SplitGitBackend[Q, R] with fn load_queue(
  self,
  local_ref,
) {
  self.queue.load_queue(local_ref)
}

///|
pub impl[Q : LocalQueueStore, R] LocalQueueStore for SplitGitBackend[Q, R] with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  self.queue.cas_queue(local_ref, expected~, published~, pending_json~)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn fetch_remote_tip(
  self,
  branch,
) {
  self.remote.fetch_remote_tip(branch)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn read_commit(
  self,
  oid,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  self.remote.read_commit(oid, max_commit_bytes~, max_tree_bytes~, max_files~)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  self.remote.read_blob(oid, max_bytes~)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  self.remote.is_ancestor(older~, newer~)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn create_commit(
  self,
  files~,
  parent~,
) {
  self.remote.create_commit(files~, parent~)
}

///|
pub impl[Q, R : GitRemoteStore] GitRemoteStore for SplitGitBackend[Q, R] with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  self.remote.cas_push(branch, tip~, expected~)
}

///|
pub impl[Q : LocalQueueStore, R : GitRemoteStore] GitBackend for SplitGitBackend[
  Q,
  R,
]
