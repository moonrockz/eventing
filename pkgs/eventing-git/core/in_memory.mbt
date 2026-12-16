///|
priv struct MemCommit {
  oid : Oid
  parents : Array[Oid]
  files : Map[String, (Oid, Int32)]
  commit_bytes : Int32
  tree_bytes : Int32
}

///|
/// Shared in-memory Git object store and remote branch table for four-target testing.
/// Multiple `InMemoryGitBackend` instances can connect to one `InMemoryGitRemote` to
/// simulate independent clones synchronizing through a shared `origin`.
pub struct InMemoryGitRemote {
  priv blobs : Map[Oid, String]
  priv commits : Map[Oid, MemCommit]
  priv refs : Map[String, Oid]
  priv mut next_seq : Int64
  priv mut reject_pushes : Bool
}

///|
/// Create an empty `InMemoryGitRemote`.
pub fn InMemoryGitRemote::InMemoryGitRemote() -> InMemoryGitRemote {
  {
    blobs: Map([]),
    commits: Map([]),
    refs: Map([]),
    next_seq: 0L,
    reject_pushes: false,
  }
}

///|
fn InMemoryGitRemote::store_blob(
  self : InMemoryGitRemote,
  content : String,
) -> (Oid, Int32) {
  let bytes = @utf8.encode(content)
  let digest = @digest.sha256_hex(bytes)
  let id : Oid = { value: digest, }
  self.blobs[id] = content
  (id, bytes.length())
}

///|
fn InMemoryGitRemote::store_commit(
  self : InMemoryGitRemote,
  files : Map[String, String],
  parents : Array[Oid],
  commit_bytes~ : Int32 = 256,
  tree_bytes~ : Int32 = 0,
) -> Oid {
  let entries : Map[String, (Oid, Int32)] = Map([])
  let paths = files.keys().collect()
  paths.sort()
  let header = StringBuilder()
  self.next_seq += 1L
  header.write_string("seq:\{self.next_seq}\n")
  for p in parents {
    header.write_string("parent:\{p.as_string()}\n")
  }
  let mut computed_tree = 0
  for path in paths {
    let content = files[path]
    let (blob_oid, size) = self.store_blob(content)
    entries[path] = (blob_oid, size)
    let line = "100644 blob \{blob_oid.as_string()}\t\{path}\n"
    // Match Git's binary tree entry format: `"100644 " + filename + NUL + raw OID bytes`.
    computed_tree += 7 +
      @utf8.encode(path).length() +
      1 +
      blob_oid.as_string().length() / 2
    header.write_string(line)
  }
  let digest = @digest.sha256_hex(@utf8.encode(header.to_string()))
  let id : Oid = { value: digest, }
  self.commits[id] = {
    oid: id,
    parents: parents.copy(),
    files: entries,
    commit_bytes,
    tree_bytes: if tree_bytes > 0 {
      tree_bytes
    } else {
      computed_tree
    },
  }
  id
}

///|
/// Return the current remote tip OID of `branch`, if present.
pub fn InMemoryGitRemote::branch_tip(
  self : InMemoryGitRemote,
  branch : Branch,
) -> Oid? {
  self.refs.get(branch.remote_ref())
}

///|
/// Force-replace or delete `branch` on this remote (used by conformance tests to exercise `HistoryReplaced`).
pub fn InMemoryGitRemote::replace_branch(
  self : InMemoryGitRemote,
  branch : Branch,
  tip : Oid?,
) -> Unit {
  match tip {
    Some(id) => self.refs[branch.remote_ref()] = id
    None => self.refs.remove(branch.remote_ref())
  }
}

///|
/// Inject a raw commit with custom `files`, `parents`, and optional synthetic size metadata for negative tests.
pub fn InMemoryGitRemote::inject_commit(
  self : InMemoryGitRemote,
  files~ : Map[String, String],
  parents~ : ArrayView[Oid] = [],
  commit_bytes~ : Int32 = 256,
  tree_bytes~ : Int32 = 0,
) -> Oid {
  self.store_commit(files, parents.to_owned(), commit_bytes~, tree_bytes~)
}

///|
/// Configure whether subsequent `cas_push` calls are refused (`Deferred` / `Unconfirmed` testing).
pub fn InMemoryGitRemote::set_reject_pushes(
  self : InMemoryGitRemote,
  reject : Bool,
) -> Unit {
  self.reject_pushes = reject
}

///|
priv struct MemQueueCell {
  records : Map[String, QueueRecord]
  mut token_seq : Int64
  mut fail_next_cas : Int32
  mut fail_writes : Bool
}

///|
/// Deterministic four-target `GitBackend` backed by an `InMemoryGitRemote` and an in-memory local queue.
pub struct InMemoryGitBackend {
  priv remote : InMemoryGitRemote
  priv queue : MemQueueCell
}

///|
/// Connect a fresh clone with its own isolated local queue to `remote`.
pub fn InMemoryGitBackend::connect(
  remote : InMemoryGitRemote,
) -> InMemoryGitBackend {
  {
    remote,
    queue: {
      records: Map([]),
      token_seq: 0L,
      fail_next_cas: 0,
      fail_writes: false,
    },
  }
}

///|
/// Create a linked-worktree backend that shares the exact same local queue and remote as `self`.
pub fn InMemoryGitBackend::share_queue(
  self : InMemoryGitBackend,
) -> InMemoryGitBackend {
  { remote: self.remote, queue: self.queue, }
}

///|
/// Force the next `count` `cas_queue` calls on this local queue to return `false` (simulating CAS contention).
pub fn InMemoryGitBackend::set_fail_next_queue_cas(
  self : InMemoryGitBackend,
  count : Int32,
) -> Unit {
  self.queue.fail_next_cas = count
}

///|
/// Configure whether local queue writes fail with `GitError::CommandFailed("update-ref", 1)`.
pub fn InMemoryGitBackend::set_fail_queue_writes(
  self : InMemoryGitBackend,
  fail : Bool,
) -> Unit {
  self.queue.fail_writes = fail
}

///|
pub impl LocalQueueStore for InMemoryGitBackend with fn load_queue(
  self,
  local_ref,
) {
  self.queue.records.get(local_ref.as_string())
}

///|
pub impl LocalQueueStore for InMemoryGitBackend with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  if self.queue.fail_writes {
    raise GitError::CommandFailed("update-ref", 1)
  }
  if self.queue.fail_next_cas > 0 {
    self.queue.fail_next_cas -= 1
    return false
  }
  let key = local_ref.as_string()
  let current = self.queue.records.get(key).map(r => r.token)
  if current != expected {
    return false
  }
  self.queue.token_seq += 1L
  let token = QueueToken("mem-\{self.queue.token_seq}")
  self.queue.records[key] = QueueRecord(token~, published~, pending_json~)
  true
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn fetch_remote_tip(
  self,
  branch,
) {
  self.remote.refs.get(branch.remote_ref())
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn read_commit(
  self,
  oid,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  guard self.remote.commits.get(oid) is Some(commit) else {
    raise GitError::InvalidObject("commit")
  }
  guard commit.commit_bytes >= 0 && commit.commit_bytes <= max_commit_bytes else {
    raise JournalError::LimitExceeded("commit")
  }
  guard commit.tree_bytes >= 0 && commit.tree_bytes <= max_tree_bytes else {
    raise JournalError::LimitExceeded("tree")
  }
  let parent : Oid? = match commit.parents {
    [] => None
    [p] => Some(p)
    _ => raise GitError::InvalidObject("merge commit")
  }
  let paths = commit.files.keys().collect()
  paths.sort()
  guard paths.length() <= max_files else {
    raise GitError::InvalidObject("tree entry")
  }
  let entries : Array[TreeEntry] = []
  for path in paths {
    let (blob_oid, size) = commit.files[path]
    entries.push(TreeEntry(path~, oid=blob_oid, size~))
  }
  CommitInfo(oid=commit.oid, parent~, entries~)
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  guard self.remote.blobs.get(oid) is Some(content) else {
    raise GitError::InvalidObject("blob")
  }
  let size = @utf8.encode(content).length()
  guard size >= 0 && size <= max_bytes else {
    raise JournalError::LimitExceeded("blob")
  }
  content
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  let mut cursor : Oid? = Some(newer)
  while cursor is Some(id) {
    if id == older {
      return true
    }
    match self.remote.commits.get(id) {
      Some(commit) =>
        cursor = match commit.parents {
          [p] => Some(p)
          _ => None
        }
      None => return false
    }
  }
  false
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn create_commit(
  self,
  files~,
  parent~,
) {
  let parents = match parent {
    Some(p) => [p]
    None => []
  }
  self.remote.store_commit(files, parents)
}

///|
pub impl GitRemoteStore for InMemoryGitBackend with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  if self.remote.reject_pushes {
    return false
  }
  let key = branch.remote_ref()
  if self.remote.refs.get(key) != expected {
    return false
  }
  self.remote.refs[key] = tip
  true
}

///|
pub impl GitBackend for InMemoryGitBackend
