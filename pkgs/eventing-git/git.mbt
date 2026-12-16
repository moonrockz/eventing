///|
pub using @journal {
  type Attempts,
  type Branch,
  type CommitInfo,
  type GitError,
  type InMemoryGitBackend,
  type InMemoryGitRemote,
  type LocalRef,
  type MemoryQueueStore,
  type Oid,
  type Outcome,
  type Publication,
  type Push,
  type QueueRecord,
  type QueueToken,
  type Receipt,
  type Revision,
  type SplitGitBackend,
  type SyncResult,
  type TreeEntry,
  trait GitBackend,
  trait GitRemoteStore,
  trait LocalQueueStore,
}

///|
/// Server `GitBackend` executing Git plumbing against a local repository on `native`, `wasm`, and `js`.
pub struct CliGitBackend {
  priv repo : String
}

///|
/// Bind a `CliGitBackend` to a local Git repository working directory.
pub fn CliGitBackend::CliGitBackend(directory : String) -> CliGitBackend {
  { repo: directory, }
}

///|
async fn CliGitBackend::run(
  self : CliGitBackend,
  args : Array[String],
  input? : String,
) -> (Int32, String) {
  run_git_process(self.repo, args, input?)
}

///|
async fn CliGitBackend::git(
  self : CliGitBackend,
  args : Array[String],
  input? : String,
) -> String {
  let (code, output) = self.run(args, input?)
  if code != 0 {
    raise GitError::CommandFailed(args[0], code)
  }
  output.trim_end(chars="\r\n").to_owned()
}

///|
async fn CliGitBackend::read_ref_oid(
  self : CliGitBackend,
  local_ref : LocalRef,
) -> Oid? {
  let (code, result) = self.run([
    "rev-parse",
    "--verify",
    "--quiet",
    local_ref.as_string(),
  ])
  match code {
    0 => Some(Oid(result.trim().to_owned()))
    1 => None
    _ => raise GitError::CommandFailed("rev-parse", code)
  }
}

///|
async fn CliGitBackend::check_object(
  self : CliGitBackend,
  id : Oid,
  kind : String,
  limit : Int32,
) -> Int32 {
  guard self.git(["cat-file", "-t", id.as_string()]) == kind else {
    raise GitError::InvalidObject(kind)
  }
  let raw = self.git(["cat-file", "-s", id.as_string()])
  let size = @string.parse_int(raw) catch {
    _ => raise GitError::InvalidObject("object size")
  }
  guard size >= 0 && size <= limit else {
    raise @journal.JournalError::LimitExceeded(kind)
  }
  size
}

///|
async fn CliGitBackend::commit_parent(
  self : CliGitBackend,
  tip : Oid,
  max_commit_bytes : Int32,
) -> Oid? {
  ignore(self.check_object(tip, "commit", max_commit_bytes))
  let line = self.git(["rev-list", "--parents", "-n", "1", tip.as_string()])
  match line.split(" ").collect() {
    [_] => None
    [_, parent] => Some(Oid(parent.to_owned()))
    _ => raise GitError::InvalidObject("merge commit")
  }
}

///|
pub impl LocalQueueStore for CliGitBackend with fn load_queue(self, local_ref) {
  let observed = self.read_ref_oid(local_ref)
  guard observed is Some(tip) else { return None }
  let info = GitRemoteStore::read_commit(
    self,
    tip,
    max_commit_bytes=@journal.max_commit_bytes,
    max_tree_bytes=@journal.max_tree_bytes,
    max_files=@journal.max_tree_files,
  )
  let entries = info.entries()
  guard entries.length() == 1 && entries[0].path() == "pending.json" else {
    raise GitError::InvalidObject("pending manifest")
  }
  let pending_json = GitRemoteStore::read_blob(
    self,
    entries[0].oid(),
    max_bytes=@journal.max_blob_bytes,
  )
  guard @utf8.encode(pending_json).length() == entries[0].size() else {
    raise GitError::InvalidObject("blob bytes")
  }
  Some(
    QueueRecord(
      token=QueueToken::from_oid(tip),
      published=info.parent(),
      pending_json~,
    ),
  )
}

///|
pub impl LocalQueueStore for CliGitBackend with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  let tip = GitRemoteStore::create_commit(
    self,
    files={ "pending.json": pending_json },
    parent=published,
  )
  let old = match expected {
    Some(token) => token.as_string()
    None => ""
  }
  let (code, _) = self.run([
    "update-ref",
    local_ref.as_string(),
    tip.as_string(),
    old,
  ])
  if code == 0 {
    return true
  }
  let current = self.read_ref_oid(local_ref).map(QueueToken::from_oid)
  if current == expected {
    raise GitError::CommandFailed("update-ref", code)
  }
  false
}

///|
pub impl GitRemoteStore for CliGitBackend with fn fetch_remote_tip(self, branch) {
  let branch_name = branch.remote_ref()
  let line = self.git(["ls-remote", "--refs", "origin", branch_name])
  if line == "" {
    return None
  }
  guard line.split("\t").collect() is [name, found] && found == branch_name else {
    raise GitError::InvalidObject("remote ref")
  }
  let tip = Oid(name.to_owned())
  ignore(
    self.git([
      "fetch",
      "--no-write-fetch-head",
      "--no-tags",
      "--no-recurse-submodules",
      "--refmap=",
      "origin",
      tip.as_string(),
    ]),
  )
  Some(tip)
}

///|
pub impl GitRemoteStore for CliGitBackend with fn read_commit(
  self,
  oid,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  let parent = self.commit_parent(oid, max_commit_bytes)
  let root = Oid(
    self.git(["rev-parse", "--verify", oid.as_string() + "^{tree}"]),
  )
  ignore(self.check_object(root, "tree", max_tree_bytes))
  let listing = self.git(["ls-tree", "-z", root.as_string()])
  let entries : Array[TreeEntry] = []
  let seen : Map[String, Bool] = Map([])
  let mut remaining = @journal.max_tree_total_bytes
  for line in listing.split("\u0000") {
    if line.is_empty() {
      continue
    }
    guard entries.length() < max_files &&
      line.split_once("\t") is Some((head, path)) &&
      head.split(" ").collect() is ["100644", "blob", raw] &&
      !seen.contains(path.to_owned()) else {
      raise GitError::InvalidObject("tree entry")
    }
    let blob_oid = Oid(raw.to_owned())
    let size = self.check_object(
      blob_oid,
      "blob",
      @journal.max_blob_bytes.min(remaining),
    )
    remaining -= size
    let entry = TreeEntry(path=path.to_owned(), oid=blob_oid, size~)
    seen[entry.path()] = true
    entries.push(entry)
  }
  CommitInfo(oid~, parent~, entries~)
}

///|
pub impl GitRemoteStore for CliGitBackend with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  let size = self.check_object(oid, "blob", max_bytes)
  let (status, content) = self.run(["cat-file", "blob", oid.as_string()])
  guard status == 0 && @utf8.encode(content).length() == size else {
    raise GitError::InvalidObject("blob bytes")
  }
  content
}

///|
pub impl GitRemoteStore for CliGitBackend with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  let (status, _) = self.run([
    "merge-base",
    "--is-ancestor",
    older.as_string(),
    newer.as_string(),
  ])
  status == 0
}

///|
pub impl GitRemoteStore for CliGitBackend with fn create_commit(
  self,
  files~,
  parent~,
) {
  let tree = StringBuilder()
  for name, content in files {
    let blob = Oid(self.git(["hash-object", "-w", "--stdin"], input=content))
    tree.write_string("100644 blob \{blob.as_string()}\t\{name}\n")
  }
  let root = Oid(self.git(["mktree"], input=tree.to_string()))
  let args = ["commit-tree", root.as_string(), "-m", "Record journal batches"]
  if parent is Some(tip) {
    args.push("-p")
    args.push(tip.as_string())
  }
  Oid(self.git(args))
}

///|
pub impl GitRemoteStore for CliGitBackend with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  let remote_branch = branch.remote_ref()
  let expected_str = match expected {
    Some(id) => id.as_string()
    None => ""
  }
  let (code, _) = self.run([
    "push",
    "--porcelain",
    "--no-follow-tags",
    "--recurse-submodules=no",
    "--force-with-lease=" + remote_branch + ":" + expected_str,
    "origin",
    tip.as_string() + ":" + remote_branch,
  ])
  code == 0
}

///|
pub impl GitBackend for CliGitBackend

///|
/// Repository location and journal branch. Linked worktrees share the local ref.
pub struct Journal {
  priv inner : @journal.Journal
}

///|
/// Bind to a local Git repository using `CliGitBackend`. Git resolves the supplied working directory.
pub fn Journal::Journal(directory : String, branch : Branch) -> Journal {
  { inner: @journal.Journal(branch, CliGitBackend(directory)), }
}

///|
/// Construct a `Journal` backed by an explicit `GitBackend` (such as `InMemoryGitBackend` or a custom host).
pub fn Journal::with_backend(branch : Branch, backend : &GitBackend) -> Journal {
  { inner: @journal.Journal(branch, backend), }
}

///|
/// Construct a zero-CLI `Journal` backed by GitHub's Git Data REST API via `AsyncHttpTransport`.
/// Uses `FileQueueStore(dir)` + durable verified-object caching inside `dir` when `queue_dir` is
/// supplied (preserving full offline reads and appends across restarts), or `MemoryQueueStore()`
/// with in-memory object caching otherwise.
pub fn Journal::github(
  branch~ : Branch,
  config~ : @github.GitHubConfig,
  queue_dir? : QueueDir,
) -> Journal {
  let inner = match queue_dir {
    Some(dir) => {
      let remote = FileCachedRemoteStore::new(
        dir,
        @github.GitHubRemoteStore(
          config~,
          transport=@github_http.AsyncHttpTransport(),
        ),
      )
      @journal.Journal::with_backend(
        branch,
        @journal.SplitGitBackend(queue=FileQueueStore(dir), remote~),
      )
    }
    None => @github_http.github_journal(branch~, config~)
  }
  { inner, }
}

///|
/// Return the underlying portable `@journal.Journal`.
pub fn Journal::as_core(self : Journal) -> @journal.Journal {
  self.inner
}

///|
/// Read the last published revision observed by this clone without network access.
pub async fn Journal::published(self : Journal) -> Revision {
  self.inner.published()
}

///|
/// Read every unacknowledged proposal in local acceptance order, including conflicts.
pub async fn Journal::pending(self : Journal) -> ReadOnlyArray[@journal.Batch] {
  self.inner.pending()
}

///|
/// Read a local stream with its pending proposals.
pub async fn Journal::preview(
  self : Journal,
  stream : @eventing.StreamId,
) -> ReadOnlyArray[@journal.Entry] {
  self.inner.preview(stream)
}

///|
/// Record a complete proposal offline.
pub async fn Journal::append(self : Journal, batch : @journal.Batch) -> Receipt {
  self.inner.append(batch)
}

///|
/// Capture a local queue before network I/O.
pub async fn Journal::prepare(
  self : Journal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision raise = (
    _,
    _,
  ) => RejectReplay,
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> Publication {
  self.inner.prepare(replay~, archives~)
}

///|
/// Reconcile and publish pending proposals to the remote branch.
pub async fn Journal::sync(
  self : Journal,
  replay~ : (@journal.Batch, ReadOnlyArray[@journal.Entry]) -> @journal.Decision raise = (
    _,
    _,
  ) => RejectReplay,
  attempts~ : Attempts = Attempts::default(),
  archives~ : ReadOnlyArray[@archives.Archive] = [],
) -> SyncResult {
  self.inner.sync(replay~, attempts~, archives~)
}
