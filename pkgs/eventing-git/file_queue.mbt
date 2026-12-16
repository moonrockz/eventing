///|
/// Validated local directory path for storing zero-CLI durable `FileQueueStore` records.
#derive(Eq, Compare, Hash, Debug)
pub struct QueueDir {
  priv path : String
}

///|
/// Construct a validated `QueueDir`. Rejects empty/whitespace-only paths and NUL bytes.
pub fn QueueDir::QueueDir(path : String) -> QueueDir raise GitError {
  guard !path.trim().is_empty() && !path.contains("\u{0000}") else {
    raise GitError::InvalidObject("queue directory")
  }
  { path, }
}

///|
/// Return the validated directory path string.
pub fn QueueDir::as_string(self : QueueDir) -> String {
  self.path
}

///|
fn join_queue_path(dir : String, name : String) -> String {
  let sep = if dir.has_suffix("/") || dir.has_suffix("\\") { "" } else { "/" }
  "\{dir}\{sep}\{name}"
}

///|
#derive(ToJson, FromJson)
priv struct QueueRuntimeMarker {
  format : Int32
  lock_protocol : String
}

///|
/// Verify that `dir` is initialized for this target's lock protocol (or claim it atomically
/// on first write). Rejects mixed-runtime access between `native`/`wasm` (`os-flock`) and
/// Node.js (`js-pid-lockfile`) before modifying the queue.
async fn ensure_compatible_queue_runtime(dir : String) -> Unit {
  let marker_path = join_queue_path(dir, "queue-runtime.json")
  match queue_fs_read(marker_path) {
    Some(raw) => {
      let marker : QueueRuntimeMarker = @json.from_json(@json.parse(raw)) catch {
        _ => raise GitError::InvalidObject("incompatible queue lock protocol")
      }
      guard marker.format == 1 && marker.lock_protocol == queue_lock_protocol else {
        raise GitError::InvalidObject("incompatible queue lock protocol")
      }
    }
    None => {
      let encoded = ToJson::to_json(QueueRuntimeMarker::{
        format: 1,
        lock_protocol: queue_lock_protocol,
      }).stringify()
      let created = queue_fs_create_exclusive(marker_path, encoded)
      if !created {
        // Another writer initialized the marker concurrently; verify it matches ours.
        let mut raw = ""
        for _ in 0..<5 {
          raw = queue_fs_read(marker_path).unwrap_or("")
          if !raw.trim().is_empty() {
            break
          }
        }
        let marker : QueueRuntimeMarker = @json.from_json(@json.parse(raw)) catch {
          _ => raise GitError::InvalidObject("incompatible queue lock protocol")
        }
        guard marker.format == 1 && marker.lock_protocol == queue_lock_protocol else {
          raise GitError::InvalidObject("incompatible queue lock protocol")
        }
      }
    }
  }
}

///|
#derive(ToJson, FromJson)
priv struct FileQueueEnvelope {
  format : Int32
  version : Int64
  published : String?
  pending_json : String
}

///|
/// Zero-CLI durable `LocalQueueStore` persisting one canonical JSON record per `LocalRef`
/// inside a `QueueDir` with runtime-scoped locking and atomic temp-file + rename writes.
pub struct FileQueueStore {
  priv dir : QueueDir
  priv mut next_tmp : Int64
}

///|
/// Bind a `FileQueueStore` to `dir`. The directory is created automatically on first write.
pub fn FileQueueStore::FileQueueStore(dir : QueueDir) -> FileQueueStore {
  { dir, next_tmp: 0L, }
}

///|
/// Return the configured `QueueDir`.
pub fn FileQueueStore::dir(self : FileQueueStore) -> QueueDir {
  self.dir
}

///|
fn FileQueueStore::queue_paths(
  self : FileQueueStore,
  local_ref : LocalRef,
) -> (String, String) {
  let key = @digest.sha256_hex(@utf8.encode(local_ref.as_string()))
  let base = self.dir.as_string()
  let data_path = join_queue_path(base, "q-\{key}.json")
  let lock_path = join_queue_path(base, "q-\{key}.lock")
  (data_path, lock_path)
}

///|
fn FileQueueStore::parse_envelope(
  raw : String,
) -> (QueueToken, Int64, Oid?, String) raise {
  let env : FileQueueEnvelope = @json.from_json(@json.parse(raw)) catch {
    _ => raise GitError::InvalidObject("queue record")
  }
  guard env.format == 1 && env.version >= 1L else {
    raise GitError::InvalidObject("queue record")
  }
  let published : Oid? = match env.published {
    Some(s) => Some(Oid(s))
    None => None
  }
  let hash = @digest.sha256_hex(@utf8.encode(raw))
  let token = QueueToken("file-\{env.version}-\{hash}")
  (token, env.version, published, env.pending_json)
}

///|
pub impl @journal.LocalQueueStore for FileQueueStore with fn load_queue(
  self,
  local_ref,
) {
  let (data_path, _) = self.queue_paths(local_ref)
  match queue_fs_read(data_path) {
    None => None
    Some(raw) => {
      let (token, _, published, pending_json) = FileQueueStore::parse_envelope(
        raw,
      )
      Some(QueueRecord(token~, published~, pending_json~))
    }
  }
}

///|
pub impl @journal.LocalQueueStore for FileQueueStore with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  queue_fs_mkdir_all(self.dir.as_string())
  ensure_compatible_queue_runtime(self.dir.as_string())
  let (data_path, lock_path) = self.queue_paths(local_ref)
  queue_fs_with_lock(lock_path, write_atomic => {
    let current = match queue_fs_read(data_path) {
      None => None
      Some(raw) => Some(FileQueueStore::parse_envelope(raw))
    }
    let (current_token, next_version) : (QueueToken?, Int64) = match current {
      None => (None, 1L)
      Some((tok, ver, _, _)) => (Some(tok), ver + 1L)
    }
    if current_token != expected {
      return false
    }
    let envelope : FileQueueEnvelope = {
      format: 1,
      version: next_version,
      published: published.map(o => o.as_string()),
      pending_json,
    }
    let encoded = ToJson::to_json(envelope).stringify()
    self.next_tmp += 1L
    let tmp_path = "\{data_path}.tmp.\{next_version}.\{self.next_tmp}"
    write_atomic(tmp_path, data_path, encoded)
    true
  })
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
}

///|
/// Durable content-addressed verified-object cache wrapping a `GitRemoteStore` inside `QueueDir/objects/`.
/// Serves pinned published revisions (`read_commit`, `read_blob`) offline across process restarts.
priv struct FileCachedRemoteStore {
  dir : QueueDir
  inner : &@journal.GitRemoteStore
  mut next_tmp : Int64
}

///|
fn FileCachedRemoteStore::new(
  dir : QueueDir,
  inner : &@journal.GitRemoteStore,
) -> FileCachedRemoteStore {
  { dir, inner, next_tmp: 0L, }
}

///|
fn FileCachedRemoteStore::objects_dir(self : FileCachedRemoteStore) -> String {
  join_queue_path(self.dir.as_string(), "objects")
}

///|
fn FileCachedRemoteStore::commit_path(
  self : FileCachedRemoteStore,
  oid : Oid,
) -> String {
  join_queue_path(self.objects_dir(), "c-\{oid.as_string()}.json")
}

///|
fn FileCachedRemoteStore::blob_path(
  self : FileCachedRemoteStore,
  oid : Oid,
) -> String {
  join_queue_path(self.objects_dir(), "b-\{oid.as_string()}.txt")
}

///|
fn parse_cached_commit(
  expected_oid : Oid,
  raw : String,
  max_tree_bytes : Int32,
  max_files : Int32,
) -> CommitInfo? {
  try {
    let wire : CachedCommitWire = @json.from_json(@json.parse(raw))
    guard wire.format == 1 && wire.oid == expected_oid.as_string() else {
      return None
    }
    guard wire.entries.length() <= max_files else { return None }
    let parent : Oid? = match wire.parent {
      Some(p) => Some(Oid(p))
      None => None
    }
    let entries : Array[TreeEntry] = []
    let mut tree_bytes = 0
    for e in wire.entries {
      let entry_oid = Oid(e.oid)
      let entry_bytes = 7 +
        @utf8.encode(e.path).length() +
        1 +
        entry_oid.as_string().length() / 2
      guard entry_bytes <= max_tree_bytes - tree_bytes else { return None }
      tree_bytes += entry_bytes
      entries.push(TreeEntry(path=e.path, oid=entry_oid, size=e.size))
    }
    Some(CommitInfo(oid=expected_oid, parent~, entries~))
  } catch {
    _ => None
  }
}

///|
fn encode_cached_commit(info : CommitInfo) -> String {
  let entries : Array[CachedTreeEntryWire] = []
  for e in info.entries() {
    entries.push({ path: e.path(), oid: e.oid().as_string(), size: e.size(), })
  }
  ToJson::to_json(CachedCommitWire::{
    format: 1,
    oid: info.oid().as_string(),
    parent: info.parent().map(p => p.as_string()),
    entries,
  }).stringify()
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn fetch_remote_tip(
  self,
  branch,
) {
  @journal.GitRemoteStore::fetch_remote_tip(self.inner, branch)
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn read_commit(
  self,
  tip,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  let path = self.commit_path(tip)
  let cached : CommitInfo? = match (queue_fs_read(path) catch { _ => None }) {
    Some(raw) => parse_cached_commit(tip, raw, max_tree_bytes, max_files)
    None => None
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
  queue_fs_mkdir_all(self.objects_dir()) catch {
    _ => ()
  }
  self.next_tmp += 1L
  let tmp = "\{path}.tmp.\{self.next_tmp}"
  queue_fs_write_atomic(tmp, path, encode_cached_commit(info)) catch {
    _ => ()
  }
  info
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  let path = self.blob_path(oid)
  match (queue_fs_read(path) catch { _ => None }) {
    Some(raw) if @utf8.encode(raw).length() <= max_bytes => return raw
    _ => ()
  }
  let content = @journal.GitRemoteStore::read_blob(self.inner, oid, max_bytes~)
  queue_fs_mkdir_all(self.objects_dir()) catch {
    _ => ()
  }
  self.next_tmp += 1L
  let tmp = "\{path}.tmp.\{self.next_tmp}"
  queue_fs_write_atomic(tmp, path, content) catch {
    _ => ()
  }
  content
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  @journal.GitRemoteStore::is_ancestor(self.inner, older~, newer~)
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn create_commit(
  self,
  files~,
  parent~,
) {
  @journal.GitRemoteStore::create_commit(self.inner, files~, parent~)
}

///|
impl @journal.GitRemoteStore for FileCachedRemoteStore with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  @journal.GitRemoteStore::cas_push(self.inner, branch, tip~, expected~)
}
