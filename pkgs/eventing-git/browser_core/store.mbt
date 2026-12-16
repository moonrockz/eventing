///|
/// Open four-target async key-value database port for browser Git journal persistence.
/// Implementations provide single-transaction atomic CAS on the `queues` store and
/// content-addressed storage for verified `commits` and `blobs`.
pub(open) trait BrowserQueueDb {
  async fn get_queue(Self, String) -> String?
  async fn cas_queue_raw(
    Self,
    String,
    expected_raw~ : String?,
    next_raw~ : String,
  ) -> Bool
  async fn get_commit(Self, String) -> String?
  async fn put_commit(Self, String, String) -> Unit
  async fn get_blob(Self, String) -> String?
  async fn put_blob(Self, String, String) -> Unit
  fn is_closed(Self) -> Bool
  fn close(Self) -> Unit
}

///|
priv struct SharedMemoryDbState {
  queues : Map[String, String]
  commits : Map[String, String]
  blobs : Map[String, String]
}

///|
/// Deterministic four-target in-memory `BrowserQueueDb` for conformance testing,
/// offline reload simulation, and `wasm-gc` verification.
pub struct InMemoryBrowserQueueDb {
  priv state : SharedMemoryDbState
  priv mut closed : Bool
}

///|
/// Create an empty `InMemoryBrowserQueueDb`.
pub fn InMemoryBrowserQueueDb::InMemoryBrowserQueueDb() -> InMemoryBrowserQueueDb {
  {
    state: { queues: Map([]), commits: Map([]), blobs: Map([]), },
    closed: false,
  }
}

///|
/// Open another handle sharing the same underlying in-memory stores with independent close state
/// (simulates multiple browser tabs or reopen after close).
pub fn InMemoryBrowserQueueDb::share(
  self : InMemoryBrowserQueueDb,
) -> InMemoryBrowserQueueDb {
  { state: self.state, closed: false, }
}

///|
fn InMemoryBrowserQueueDb::ensure_open(
  self : InMemoryBrowserQueueDb,
) -> Unit raise @journal.GitError {
  if self.closed {
    raise @journal.GitError::CommandFailed("idb_closed", 1)
  }
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn get_queue(
  self,
  local_ref,
) {
  self.ensure_open()
  self.state.queues.get(local_ref)
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn cas_queue_raw(
  self,
  local_ref,
  expected_raw~,
  next_raw~,
) {
  self.ensure_open()
  let current = self.state.queues.get(local_ref)
  if current != expected_raw {
    return false
  }
  self.state.queues[local_ref] = next_raw
  true
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn get_commit(self, oid) {
  self.ensure_open()
  self.state.commits.get(oid)
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn put_commit(
  self,
  oid,
  payload,
) {
  self.ensure_open()
  self.state.commits[oid] = payload
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn get_blob(self, oid) {
  self.ensure_open()
  self.state.blobs.get(oid)
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn put_blob(
  self,
  oid,
  content,
) {
  self.ensure_open()
  self.state.blobs[oid] = content
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn is_closed(self) {
  self.closed
}

///|
pub impl BrowserQueueDb for InMemoryBrowserQueueDb with fn close(self) {
  self.closed = true
}

///|
#derive(ToJson, FromJson)
priv struct BrowserQueueEnvelope {
  format : Int32
  version : Int64
  published : String?
  pending_json : String
}

///|
fn parse_queue_envelope(
  raw : String,
) -> (@journal.QueueToken, Int64, @journal.Oid?, String) raise {
  let env : BrowserQueueEnvelope = @json.from_json(@json.parse(raw)) catch {
    _ => raise @journal.GitError::InvalidObject("queue record")
  }
  guard env.format == browser_schema_format_version && env.version >= 1L else {
    raise @journal.GitError::InvalidObject("queue record")
  }
  let published : @journal.Oid? = match env.published {
    Some(s) => Some(@journal.Oid(s))
    None => None
  }
  let hash = @digest.sha256_hex(@utf8.encode(raw))
  let token = @journal.QueueToken("idb-\{env.version}-\{hash}")
  (token, env.version, published, env.pending_json)
}

///|
/// Four-target `LocalQueueStore` persisting canonical queue envelopes over any `BrowserQueueDb`
/// with atomic single-transaction CAS and optional post-commit `QueueNotification` delivery.
pub struct BrowserQueueStore {
  priv db : &BrowserQueueDb
  priv database : BrowserDbName?
  priv branch : @journal.Branch?
  priv on_commit : ((QueueNotification) -> Unit)?
}

///|
/// Construct a `BrowserQueueStore` bound to `db`.
pub fn BrowserQueueStore::BrowserQueueStore(
  db : &BrowserQueueDb,
  database? : BrowserDbName,
  branch? : @journal.Branch,
  on_commit? : (QueueNotification) -> Unit,
) -> BrowserQueueStore {
  { db, database, branch, on_commit, }
}

///|
pub impl @journal.LocalQueueStore for BrowserQueueStore with fn load_queue(
  self,
  local_ref,
) {
  match BrowserQueueDb::get_queue(self.db, local_ref.as_string()) {
    None => None
    Some(raw) => {
      let (token, _, published, pending_json) = parse_queue_envelope(raw)
      Some(@journal.QueueRecord(token~, published~, pending_json~))
    }
  }
}

///|
pub impl @journal.LocalQueueStore for BrowserQueueStore with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  let key = local_ref.as_string()
  let current_raw = BrowserQueueDb::get_queue(self.db, key)
  let (current_token, next_version) : (@journal.QueueToken?, Int64) = match
    current_raw {
    None => (None, 1L)
    Some(raw) => {
      let (tok, ver, _, _) = parse_queue_envelope(raw)
      (Some(tok), ver + 1L)
    }
  }
  if current_token != expected {
    return false
  }
  let encoded = ToJson::to_json(BrowserQueueEnvelope::{
    format: browser_schema_format_version,
    version: next_version,
    published: published.map(o => o.as_string()),
    pending_json,
  }).stringify()
  let committed = BrowserQueueDb::cas_queue_raw(
    self.db,
    key,
    expected_raw=current_raw,
    next_raw=encoded,
  )
  if committed {
    match (self.on_commit, self.database, self.branch) {
      (Some(cb), Some(database), Some(branch)) => {
        let notif_opt : QueueNotification? = Some(
          QueueNotification(
            database~,
            branch~,
            published~,
            version=next_version,
          ),
        ) catch {
          _ => None
        }
        if notif_opt is Some(notif) {
          cb(notif)
        }
      }
      _ => ()
    }
  }
  committed
}

///|
#derive(ToJson, FromJson)
priv struct CachedTreeEntryWire {
  path : String
  oid : String
  size : Int32
}

///|
#derive(ToJson, FromJson)
priv struct CachedCommitWire {
  format : Int32
  oid : String
  parent : String?
  entries : Array[CachedTreeEntryWire]
  verified_max_commit_bytes : Int32
}

///|
fn parse_cached_commit(
  expected_oid : @journal.Oid,
  raw : String,
  max_commit_bytes : Int32,
  max_tree_bytes : Int32,
  max_files : Int32,
) -> @journal.CommitInfo? {
  try {
    let wire : CachedCommitWire = @json.from_json(@json.parse(raw))
    guard wire.format == browser_schema_format_version &&
      wire.oid == expected_oid.as_string() &&
      wire.verified_max_commit_bytes >= 0 &&
      wire.verified_max_commit_bytes <= max_commit_bytes else {
      return None
    }
    guard wire.entries.length() <= max_files else { return None }
    let parent : @journal.Oid? = match wire.parent {
      Some(p) => Some(@journal.Oid(p))
      None => None
    }
    let entries : Array[@journal.TreeEntry] = []
    let mut tree_bytes = 0
    for e in wire.entries {
      let entry_oid = @journal.Oid(e.oid)
      let entry_bytes = 7 +
        @utf8.encode(e.path).length() +
        1 +
        entry_oid.as_string().length() / 2
      guard entry_bytes <= max_tree_bytes - tree_bytes else { return None }
      tree_bytes += entry_bytes
      entries.push(@journal.TreeEntry(path=e.path, oid=entry_oid, size=e.size))
    }
    Some(@journal.CommitInfo(oid=expected_oid, parent~, entries~))
  } catch {
    _ => None
  }
}

///|
fn encode_cached_commit(
  info : @journal.CommitInfo,
  verified_max_commit_bytes : Int32,
) -> String {
  let entries : Array[CachedTreeEntryWire] = []
  for e in info.entries() {
    entries.push({ path: e.path(), oid: e.oid().as_string(), size: e.size(), })
  }
  ToJson::to_json(CachedCommitWire::{
    format: browser_schema_format_version,
    oid: info.oid().as_string(),
    parent: info.parent().map(p => p.as_string()),
    entries,
    verified_max_commit_bytes,
  }).stringify()
}

///|
/// Four-target verified-object cache wrapping any `GitRemoteStore` over a `BrowserQueueDb`.
/// Serves pinned published revisions (`read_commit`, `read_blob`) offline across browser reloads.
pub struct BrowserCachedRemoteStore {
  priv db : &BrowserQueueDb
  priv inner : &@journal.GitRemoteStore
}

///|
/// Construct a `BrowserCachedRemoteStore` backed by `db` and `inner`.
pub fn BrowserCachedRemoteStore::BrowserCachedRemoteStore(
  db~ : &BrowserQueueDb,
  inner~ : &@journal.GitRemoteStore,
) -> BrowserCachedRemoteStore {
  { db, inner, }
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn fetch_remote_tip(
  self,
  branch,
) {
  @journal.GitRemoteStore::fetch_remote_tip(self.inner, branch)
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn read_commit(
  self,
  tip,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  let oid_str = tip.as_string()
  let cached : @journal.CommitInfo? = if !BrowserQueueDb::is_closed(self.db) {
    match (BrowserQueueDb::get_commit(self.db, oid_str) catch { _ => None }) {
      Some(raw) =>
        parse_cached_commit(
          tip, raw, max_commit_bytes, max_tree_bytes, max_files,
        )
      None => None
    }
  } else {
    None
  }
  if cached is Some(info) {
    return info
  }
  let info = @journal.GitRemoteStore::read_commit(
    self.inner,
    tip,
    max_commit_bytes~,
    max_tree_bytes~,
    max_files~,
  )
  if !BrowserQueueDb::is_closed(self.db) {
    BrowserQueueDb::put_commit(
      self.db,
      oid_str,
      encode_cached_commit(info, max_commit_bytes),
    ) catch {
      _ => ()
    }
  }
  info
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  let oid_str = oid.as_string()
  if !BrowserQueueDb::is_closed(self.db) {
    match (BrowserQueueDb::get_blob(self.db, oid_str) catch { _ => None }) {
      Some(raw) if @utf8.encode(raw).length() <= max_bytes => return raw
      _ => ()
    }
  }
  let content = @journal.GitRemoteStore::read_blob(self.inner, oid, max_bytes~)
  if !BrowserQueueDb::is_closed(self.db) {
    BrowserQueueDb::put_blob(self.db, oid_str, content) catch {
      _ => ()
    }
  }
  content
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  @journal.GitRemoteStore::is_ancestor(self.inner, older~, newer~)
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn create_commit(
  self,
  files~,
  parent~,
) {
  @journal.GitRemoteStore::create_commit(self.inner, files~, parent~)
}

///|
pub impl @journal.GitRemoteStore for BrowserCachedRemoteStore with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  @journal.GitRemoteStore::cas_push(self.inner, branch, tip~, expected~)
}
