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
#derive(ToJson, FromJson)
priv struct FileQueueEnvelope {
  format : Int32
  version : Int64
  published : String?
  pending_json : String
}

///|
/// Zero-CLI durable `LocalQueueStore` persisting one canonical JSON record per `LocalRef`
/// inside a `QueueDir` with per-ref lockfile coordination and atomic temp-file + rename writes.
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
  let sep = if base.has_suffix("/") || base.has_suffix("\\") { "" } else { "/" }
  let data_path = "\{base}\{sep}q-\{key}.json"
  let lock_path = "\{base}\{sep}q-\{key}.lock"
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
  let (data_path, lock_path) = self.queue_paths(local_ref)
  queue_fs_with_lock(lock_path, () => {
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
    queue_fs_write_atomic(tmp_path, data_path, encoded)
    true
  })
}
