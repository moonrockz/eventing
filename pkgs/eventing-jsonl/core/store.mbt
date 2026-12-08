///|
fn child_path(base : FsPath, segment : String) -> FsPath {
  let raw_base = base.as_string()
  let joined = if raw_base.has_suffix("/") || raw_base.has_suffix("\\") {
    "\{raw_base}\{segment}"
  } else {
    "\{raw_base}/\{segment}"
  }
  FsPath::{ value: joined, }
}

///|
fn manifest_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "manifest.json")
}

///|
fn lock_file_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "store.lock")
}

///|
fn single_log_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "events.jsonl")
}

///|
fn streams_dir_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "streams")
}

///|
fn stream_file_path(
  root : JsonlRootDir,
  stream_id : @eventing.StreamId,
) -> FsPath {
  let stem = SafeFileStem::for_stream(stream_id).as_string()
  child_path(streams_dir_path(root), "\{stem}.jsonl")
}

///|
fn checkpoints_dir_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "checkpoints")
}

///|
fn checkpoint_file_path(
  root : JsonlRootDir,
  projection : @eventing.ProjectionName,
) -> FsPath {
  let stem = SafeFileStem::for_projection(projection).as_string()
  child_path(checkpoints_dir_path(root), "\{stem}.json")
}

///|
fn snapshots_dir_path(root : JsonlRootDir) -> FsPath {
  child_path(FsPath::from_root_dir(root), "snapshots")
}

///|
fn snapshot_file_path(
  root : JsonlRootDir,
  stream_id : @eventing.StreamId,
) -> FsPath {
  let stem = SafeFileStem::for_stream(stream_id).as_string()
  child_path(snapshots_dir_path(root), "\{stem}.json")
}

///|
/// Lightweight byte-offset pointer into a JSONL log file (retains no event payload in RAM).
priv struct IndexedRecord {
  global_position : @eventing.GlobalPosition
  stream_id : @eventing.StreamId
  stream_type : @eventing.StreamType?
  stream_version : @eventing.StreamVersion
  event_id : @eventing.EventId
  file_path : FsPath
  byte_offset : ByteOffset
  byte_length : ByteLength
}

///|
priv struct StreamIndex {
  stream_type : @eventing.StreamType?
  records : Array[IndexedRecord]
}

///|
/// Shared incremental byte-offset index serving both `SingleLog` (1 file) and `PerStream` (N files).
priv struct LogIndex {
  watermarks : Map[FsPath, ByteOffset]
  streams : Map[@eventing.StreamId, StreamIndex]
  known_event_ids : Map[@eventing.EventId, Unit]
  known_positions : Map[@eventing.GlobalPosition, Unit]
  global_records : Array[IndexedRecord]
  mut max_global_position : @eventing.GlobalPosition?
}

///|
fn LogIndex::empty() -> LogIndex {
  LogIndex::{
    watermarks: Map([]),
    streams: Map([]),
    known_event_ids: Map([]),
    known_positions: Map([]),
    global_records: [],
    max_global_position: None,
  }
}

///|
fn LogIndex::clear(self : LogIndex) -> Unit {
  self.watermarks.clear()
  self.streams.clear()
  self.known_event_ids.clear()
  self.known_positions.clear()
  self.global_records.clear()
  self.max_global_position = None
}

///|
fn LogIndex::insert_record(
  self : LogIndex,
  rec : IndexedRecord,
) -> Unit raise @eventing.EventStoreError {
  if self.known_event_ids.contains(rec.event_id) {
    raise @eventing.EventStoreError::StorageError(
      reason="corrupt JSONL log: duplicate event_id '\{rec.event_id}'",
    )
  }
  if self.known_positions.contains(rec.global_position) {
    raise @eventing.EventStoreError::StorageError(
      reason="corrupt JSONL log: duplicate global_position \{rec.global_position}",
    )
  }
  let stream_entry = match self.streams.get(rec.stream_id) {
    Some(existing) => {
      if existing.stream_type != rec.stream_type {
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt JSONL log: inconsistent stream_type on stream '\{rec.stream_id}'",
        )
      }
      existing
    }
    None => {
      let created = StreamIndex::{ stream_type: rec.stream_type, records: [], }
      self.streams[rec.stream_id] = created
      created
    }
  }
  let expected_next_ver : Int64 = stream_entry.records.length().to_int64() + 1L
  if rec.stream_version.to_int64() != expected_next_ver {
    raise @eventing.EventStoreError::StorageError(
      reason="corrupt JSONL log: non-contiguous stream_version \{rec.stream_version} on stream '\{rec.stream_id}' (expected \{expected_next_ver})",
    )
  }
  stream_entry.records.push(rec)
  self.known_event_ids[rec.event_id] = ()
  self.known_positions[rec.global_position] = ()
  self.global_records.push(rec)
  match self.max_global_position {
    None => self.max_global_position = Some(rec.global_position)
    Some(prev) =>
      if rec.global_position > prev {
        self.max_global_position = Some(rec.global_position)
      }
  }
}

///|
fn LogIndex::sort_global_records(self : LogIndex) -> Unit {
  self.global_records.sort_by((a, b) => {
    Compare::compare(a.global_position, b.global_position)
  })
}

///|
fn LogIndex::stream_head(
  self : LogIndex,
  stream_id : @eventing.StreamId,
) -> (
  @eventing.StreamVersion?,
  @eventing.GlobalPosition?,
  @eventing.StreamType?,
) {
  match self.streams.get(stream_id) {
    Some(entry) =>
      match entry.records.last() {
        Some(last) =>
          (
            Some(last.stream_version),
            Some(last.global_position),
            entry.stream_type,
          )
        None => (None, None, entry.stream_type)
      }
    None => (None, None, None)
  }
}

///|
fn fs_error_to_store_error(err : JsonlFsError) -> @eventing.EventStoreError {
  @eventing.EventStoreError::StorageError(reason=@debug.to_string(err))
}

///|
fn fs_error_to_open_error(err : JsonlFsError) -> JsonlOpenError {
  match err {
    JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~) =>
      JsonlOpenError::LockTimeoutExceeded(lock_path~, timeout~)
    other => JsonlOpenError::IoError(reason=@debug.to_string(other))
  }
}

///|
priv suberror SyncError {
  CorruptLog(path~ : FsPath, reason~ : String)
  Fs(err~ : JsonlFsError)
}

///|
fn sync_error_to_store_error(err : SyncError) -> @eventing.EventStoreError {
  match err {
    SyncError::CorruptLog(path~, reason~) =>
      @eventing.EventStoreError::StorageError(
        reason="corrupt log '\{path}': \{reason}",
      )
    SyncError::Fs(err~) => fs_error_to_store_error(err)
  }
}

///|
fn sync_error_to_open_error(err : SyncError) -> JsonlOpenError {
  match err {
    SyncError::CorruptLog(path~, reason~) =>
      JsonlOpenError::CorruptLog(path~, reason~)
    SyncError::Fs(err~) => fs_error_to_open_error(err)
  }
}

///|
/// Execute `action` while holding the `JsonlFileSystem` lock in `mode`.
///
/// Lock cleanup is owned by `JsonlFileSystem::with_lock`, guaranteeing cancellation-safe release.
async fn[FS : JsonlFileSystem, R] with_fs_lock(
  fs : FS,
  config : JsonlConfig,
  mode~ : LockMode,
  action : async () -> R raise @eventing.EventStoreError,
) -> R raise @eventing.EventStoreError {
  let mut action_err : @eventing.EventStoreError? = None
  let mut result : R? = None
  fs.with_lock(
    lock_file_path(config.root_dir()),
    mode~,
    timeout=config.lock_timeout(),
    stale_ttl=config.stale_lock_ttl(),
    body=() => {
      try {
        result = Some(action())
      } catch {
        err => action_err = Some(err)
      }
    },
  ) catch {
    err =>
      match action_err {
        Some(store_err) => raise store_err
        None => raise fs_error_to_store_error(err)
      }
  }
  match (action_err, result) {
    (Some(err), _) => raise err
    (None, Some(val)) => val
    (None, None) =>
      raise @eventing.EventStoreError::StorageError(
        reason="locked operation produced no result",
      )
  }
}

///|
/// Outcome of synchronizing `LogIndex` against disk under a `Shared` or `Exclusive` lock.
priv enum SyncResult {
  Synced
  NeedsExclusiveRepair
}

///|
priv struct StagedFileUpdate {
  path : FsPath
  new_watermark : ByteOffset
  repair_to : ByteOffset?
  records : Array[IndexedRecord]
}

///|
/// Opened JSONL store coordinating `JsonlEventStore[FS]`, `JsonlCheckpointStore[FS]`, and
/// `JsonlSnapshotStore[FS]` over a `JsonlFileSystem`.
pub struct JsonlStore[FS] {
  priv fs : FS
  priv config : JsonlConfig
  priv index : LogIndex
  priv mut closed : Bool
}

///|
/// Open or bootstrap a JSONL store at `config.root_dir()` over `fs`.
///
/// Creates the root directory and writes `manifest.json` if absent; verifies `format_version` and
/// `layout` against any existing `manifest.json`; and performs initial log scan and torn-tail
/// recovery per `config.recovery_policy()`.
pub async fn[FS : JsonlFileSystem] JsonlStore::open(
  fs : FS,
  config : JsonlConfig,
) -> JsonlStore[FS] raise JsonlOpenError {
  let root = config.root_dir()
  fs.mkdir_all(FsPath::from_root_dir(root)) catch {
    err => raise fs_error_to_open_error(err)
  }
  let mut open_err : JsonlOpenError? = None
  let mut created : JsonlStore[FS]? = None
  fs.with_lock(
    lock_file_path(root),
    mode=LockMode::Exclusive,
    timeout=config.lock_timeout(),
    stale_ttl=config.stale_lock_ttl(),
    body=() => {
      try {
        let m_path = manifest_path(root)
        let m_size = fs.file_size(m_path) catch {
          err => raise fs_error_to_open_error(err)
        }
        match m_size {
          None => {
            let manifest = StoreManifest(
              layout=config.layout(),
              format_version=current_format_version,
            ) catch {
              err =>
                raise JsonlOpenError::CorruptManifest(
                  reason=@debug.to_string(err),
                )
            }
            let encoded = @utf8.encode(encode_manifest(manifest))
            fs.write_atomic(m_path, encoded, sync=config.sync_policy()) catch {
              err => raise fs_error_to_open_error(err)
            }
          }
          Some(_) => {
            let raw = fs.read_range(
              m_path,
              offset=ByteOffset::zero(),
              length=None,
            ) catch {
              err => raise fs_error_to_open_error(err)
            }
            let text = @utf8.decode(raw) catch {
              err =>
                raise JsonlOpenError::CorruptManifest(
                  reason="invalid UTF-8 in manifest.json: \{@debug.to_string(err)}",
                )
            }
            let existing = decode_manifest(text) catch {
              err =>
                raise JsonlOpenError::CorruptManifest(
                  reason=@debug.to_string(err),
                )
            }
            if existing.format_version() > current_format_version {
              raise JsonlOpenError::UnsupportedFormatVersion(
                found=existing.format_version(),
                max_supported=current_format_version,
              )
            }
            if existing.layout() != config.layout() {
              raise JsonlOpenError::LayoutMismatch(
                expected=config.layout(),
                found=existing.layout(),
              )
            }
          }
        }
        if config.layout() is JsonlLayout::PerStream {
          fs.mkdir_all(streams_dir_path(root)) catch {
            err => raise fs_error_to_open_error(err)
          }
        }
        let store = JsonlStore::{
          fs,
          config,
          index: LogIndex::empty(),
          closed: false,
        }
        let _ = store.sync_index_locked(allow_repair=true) catch {
          err => raise sync_error_to_open_error(err)
        }
        created = Some(store)
      } catch {
        err => open_err = Some(err)
      }
    },
  ) catch {
    err =>
      match open_err {
        Some(existing) => raise existing
        None => raise fs_error_to_open_error(err)
      }
  }
  match (open_err, created) {
    (Some(err), _) => raise err
    (None, Some(store)) => store
    (None, None) =>
      raise JsonlOpenError::IoError(reason="store initialization failed")
  }
}

///|
/// Return the immutable `JsonlConfig` used to open this store.
pub fn[FS] JsonlStore::config(self : JsonlStore[FS]) -> JsonlConfig {
  self.config
}

///|
/// Return whether this `JsonlStore` has been closed.
pub fn[FS] JsonlStore::is_closed(self : JsonlStore[FS]) -> Bool {
  self.closed
}

///|
/// Close this `JsonlStore` idempotently after waiting for any active in-process operation
/// holding the local store gate to complete.
///
/// Does not acquire cross-process locks or apply `LockTimeout`. Subsequent operations on
/// derived `EventStore`, `CheckpointStore`, or `SnapshotStore` handles raise
/// `EventStoreError::StorageError`.
pub async fn[FS : JsonlFileSystem] JsonlStore::close(
  self : JsonlStore[FS],
) -> Unit {
  if self.closed {
    return
  }
  self.fs.with_in_process_gate(body=() => self.closed = true) catch {
    _ => self.closed = true
  }
}

///|
/// Create a `JsonlEventStore[FS]` handle backed by this `JsonlStore[FS]`.
pub fn[FS] JsonlStore::event_store(
  self : JsonlStore[FS],
) -> JsonlEventStore[FS] {
  JsonlEventStore::{ store: self, }
}

///|
/// Create a `JsonlCheckpointStore[FS]` handle backed by this `JsonlStore[FS]`.
pub fn[FS] JsonlStore::checkpoint_store(
  self : JsonlStore[FS],
) -> JsonlCheckpointStore[FS] {
  JsonlCheckpointStore::{ store: self, }
}

///|
/// Create a `JsonlSnapshotStore[FS]` handle backed by this `JsonlStore[FS]`.
pub fn[FS] JsonlStore::snapshot_store(
  self : JsonlStore[FS],
) -> JsonlSnapshotStore[FS] {
  JsonlSnapshotStore::{ store: self, }
}

///|
fn[FS] JsonlStore::ensure_open(
  self : JsonlStore[FS],
) -> Unit raise @eventing.EventStoreError {
  if self.closed {
    raise @eventing.EventStoreError::StorageError(
      reason="JSONL store is closed",
    )
  }
}

///|
async fn[FS : JsonlFileSystem] JsonlStore::active_log_files(
  self : JsonlStore[FS],
) -> Array[FsPath] raise SyncError {
  let root = self.config.root_dir()
  match self.config.layout() {
    SingleLog => [single_log_path(root)]
    PerStream => {
      let dir = streams_dir_path(root)
      let names = self.fs.list_files(dir) catch {
        err => raise SyncError::Fs(err~)
      }
      let out : Array[FsPath] = []
      for name in names {
        if name.has_suffix(".jsonl") {
          let joined = dir.join(name) catch { err => raise SyncError::Fs(err~) }
          out.push(joined)
        }
      }
      out
    }
  }
}

///|
/// Synchronize `self.index` with all active log files on disk.
///
/// Must be called while holding either `Shared` (`allow_repair=false`) or `Exclusive`
/// (`allow_repair=true`) lock. Stages all scanned records across all files before mutating
/// `self.index`, ensuring `NeedsExclusiveRepair` and corruption errors never leave partial or
/// unsorted index state behind.
async fn[FS : JsonlFileSystem] JsonlStore::sync_index_locked(
  self : JsonlStore[FS],
  allow_repair~ : Bool,
) -> SyncResult raise SyncError {
  let files = self.active_log_files()

  // Check if any tracked file shrank or disappeared (external repair/replacement).
  let mut needs_full_rebuild = false
  let file_sizes : Array[(FsPath, ByteOffset)] = []
  for path in files {
    let size = (self.fs.file_size(path) catch {
      err => raise SyncError::Fs(err~)
    }).unwrap_or(ByteOffset::zero())
    file_sizes.push((path, size))
    match self.index.watermarks.get(path) {
      Some(prev) => if size < prev { needs_full_rebuild = true }
      None => ()
    }
  }
  if !needs_full_rebuild {
    for tracked_path, prev_size in self.index.watermarks {
      if prev_size > ByteOffset::zero() {
        let mut still_present = false
        for pair in file_sizes {
          if pair.0 == tracked_path {
            still_present = true
            break
          }
        }
        if !still_present {
          needs_full_rebuild = true
          break
        }
      }
    }
  }

  let staged : Array[StagedFileUpdate] = []
  for pair in file_sizes {
    let (path, size) = pair
    let prev_offset = if needs_full_rebuild {
      ByteOffset::zero()
    } else {
      self.index.watermarks.get(path).unwrap_or(ByteOffset::zero())
    }
    if size == prev_offset {
      continue
    }
    let tail_bytes = self.fs.read_range(path, offset=prev_offset, length=None) catch {
      err => raise SyncError::Fs(err~)
    }
    match scan_log_bytes(tail_bytes, base_offset=prev_offset) {
      LogScanOutcome::Complete(records~, next_offset~) => {
        let parsed : Array[IndexedRecord] = []
        for rec in records {
          let ev = rec.event()
          parsed.push(IndexedRecord::{
            global_position: ev.global_position(),
            stream_id: ev.stream_id(),
            stream_type: ev.stream_type(),
            stream_version: ev.stream_version(),
            event_id: ev.event_id(),
            file_path: path,
            byte_offset: rec.byte_offset(),
            byte_length: rec.byte_length(),
          })
        }
        staged.push(StagedFileUpdate::{
          path,
          new_watermark: next_offset,
          repair_to: None,
          records: parsed,
        })
      }
      LogScanOutcome::TornTail(records~, valid_prefix_bytes~, reason~) =>
        match self.config.recovery_policy() {
          RecoveryPolicy::Strict =>
            raise SyncError::CorruptLog(
              path~,
              reason="torn tail under Strict recovery policy: \{reason}",
            )
          RecoveryPolicy::RepairTornTail => {
            if !allow_repair {
              return SyncResult::NeedsExclusiveRepair
            }
            let parsed : Array[IndexedRecord] = []
            for rec in records {
              let ev = rec.event()
              parsed.push(IndexedRecord::{
                global_position: ev.global_position(),
                stream_id: ev.stream_id(),
                stream_type: ev.stream_type(),
                stream_version: ev.stream_version(),
                event_id: ev.event_id(),
                file_path: path,
                byte_offset: rec.byte_offset(),
                byte_length: rec.byte_length(),
              })
            }
            staged.push(StagedFileUpdate::{
              path,
              new_watermark: valid_prefix_bytes,
              repair_to: Some(valid_prefix_bytes),
              records: parsed,
            })
          }
        }
      LogScanOutcome::MidFileCorruption(line_number~, byte_offset~, reason~) =>
        raise SyncError::CorruptLog(
          path~,
          reason="mid-file corruption at line \{line_number} (byte \{byte_offset.as_int64()}): \{reason}",
        )
    }
  }

  // Apply disk repairs only after every file scanned cleanly without mid-file corruption.
  for update in staged {
    if update.repair_to is Some(valid_length) {
      self.fs.repair_prefix(
        update.path,
        valid_length~,
        sync=self.config.sync_policy(),
      ) catch {
        err => raise SyncError::Fs(err~)
      }
    }
  }

  // Commit staged updates atomically to self.index; clear on invariant violation so partial state
  // never persists.
  if needs_full_rebuild {
    self.index.clear()
  }
  let mut inserted_any = false
  for update in staged {
    for rec in update.records {
      self.index.insert_record(rec) catch {
        @eventing.EventStoreError::StorageError(reason~) => {
          self.index.clear()
          raise SyncError::CorruptLog(path=update.path, reason~)
        }
        other => {
          self.index.clear()
          raise SyncError::CorruptLog(
            path=update.path,
            reason=@debug.to_string(other),
          )
        }
      }
      inserted_any = true
    }
    self.index.watermarks[update.path] = update.new_watermark
  }
  if inserted_any && self.config.layout() is JsonlLayout::PerStream {
    self.index.sort_global_records()
  }
  SyncResult::Synced
}

///|
/// Execute a read-only operation under `Shared` lock; if `RepairTornTail` detects a torn tail
/// written by an aborted external process, transparently upgrades to `Exclusive` lock to repair
/// and retries the read cleanly.
async fn[FS : JsonlFileSystem, R] JsonlStore::with_synced_read(
  self : JsonlStore[FS],
  action : async () -> R raise @eventing.EventStoreError,
) -> R raise @eventing.EventStoreError {
  let attempt : R? = with_fs_lock(self.fs, self.config, mode=LockMode::Shared, () => {
    self.ensure_open()
    let sync_res = self.sync_index_locked(allow_repair=false) catch {
      err => raise sync_error_to_store_error(err)
    }
    match sync_res {
      SyncResult::Synced => Some(action())
      SyncResult::NeedsExclusiveRepair => None
    }
  })
  match attempt {
    Some(value) => value
    None =>
      with_fs_lock(self.fs, self.config, mode=LockMode::Exclusive, () => {
        self.ensure_open()
        let _ = self.sync_index_locked(allow_repair=true) catch {
          err => raise sync_error_to_store_error(err)
        }
        action()
      })
  }
}

///|
/// Lazily read and decode a single `IndexedRecord` from disk by its exact byte offset and length.
async fn[FS : JsonlFileSystem] JsonlStore::read_indexed_record(
  self : JsonlStore[FS],
  rec : IndexedRecord,
) -> @eventing.StoredEvent[@eventing.Payload] raise @eventing.EventStoreError {
  let raw = self.fs.read_range(
    rec.file_path,
    offset=rec.byte_offset,
    length=Some(rec.byte_length),
  ) catch {
    err => raise fs_error_to_store_error(err)
  }
  let text = @utf8.decode(raw) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt UTF-8 at \{rec.file_path}:\{rec.byte_offset.as_int64()}: \{@debug.to_string(err)}",
      )
  }
  let decoded = decode_event_line(text) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt JSONL record at \{rec.file_path}:\{rec.byte_offset.as_int64()}: \{@debug.to_string(err)}",
      )
  }
  decoded.event()
}

///|
fn check_batch_unique_event_ids(
  stream_id : @eventing.StreamId,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> Unit raise @eventing.EventStoreError {
  let seen : Map[@eventing.EventId, Unit] = Map([])
  for event in events {
    let id = event.event_id()
    if seen.contains(id) {
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=id)
    }
    seen[id] = ()
  }
}

///|
fn resolve_stream_type(
  stream_id : @eventing.StreamId,
  existing_version : @eventing.StreamVersion?,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
) -> @eventing.StreamType? raise @eventing.EventStoreError {
  match existing_version {
    None => supplied_type
    Some(_) =>
      match (existing_type, supplied_type) {
        (existing, None) => existing
        (Some(existing), Some(supplied)) =>
          if existing == supplied {
            Some(existing)
          } else {
            raise @eventing.EventStoreError::InvalidStream(
              stream_id~,
              reason="stream already exists with a different StreamType",
            )
          }
        (None, Some(_)) =>
          raise @eventing.EventStoreError::InvalidStream(
            stream_id~,
            reason="stream already exists without a StreamType",
          )
      }
  }
}

///|
/// Match an idempotent retry against indexed `EventId`s without loading payloads unless matched.
async fn[FS : JsonlFileSystem] JsonlStore::try_match_idempotent_retry(
  self : JsonlStore[FS],
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  actual_version : @eventing.StreamVersion?,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> @eventing.AppendResult? raise @eventing.EventStoreError {
  if events.is_empty() || actual_version is None {
    return None
  }
  guard self.index.streams.get(stream_id) is Some(stream_entry) else {
    return None
  }
  let start_idx_64 : Int64? = match expected_version {
    NoStream => Some(0L)
    Exact(v) => Some(v.to_int64())
    Any | StreamExists => None
  }
  guard start_idx_64 is Some(start_64) else { return None }
  let existing_len_64 = stream_entry.records.length().to_int64()
  let proposed_len_64 = events.length().to_int64()
  if start_64 < 0L ||
    start_64 > existing_len_64 ||
    proposed_len_64 > existing_len_64 - start_64 {
    return None
  }
  let start_idx = start_64.to_int()
  for i in 0..<events.length() {
    if stream_entry.records[start_idx + i].event_id != events[i].event_id() {
      return None
    }
  }
  ignore(
    resolve_stream_type(stream_id, actual_version, existing_type, supplied_type),
  )
  let stored : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  for i in 0..<events.length() {
    stored.push(self.read_indexed_record(stream_entry.records[start_idx + i]))
  }
  let last = stored[stored.length() - 1]
  Some(
    @eventing.AppendResult(
      stream_id~,
      next_expected_version=Some(last.stream_version()),
      last_global_position=Some(last.global_position()),
      recorded_events=ReadOnlyArray::from_array(stored),
    ),
  )
}

///|
/// Durable JSONL implementation of `@eventing.EventStore` backed by a `JsonlStore[FS]`.
pub struct JsonlEventStore[FS] {
  priv store : JsonlStore[FS]
}

///|
async fn[FS : JsonlFileSystem] JsonlEventStore::append_impl(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  let store = self.store
  store.ensure_open()
  check_batch_unique_event_ids(stream_id, events)
  with_fs_lock(store.fs, store.config, mode=LockMode::Exclusive, () => {
    store.ensure_open()
    let _ = store.sync_index_locked(allow_repair=true) catch {
      err => raise sync_error_to_store_error(err)
    }
    let (actual_version, last_stream_position, existing_type) = store.index.stream_head(
      stream_id,
    )
    if !expected_version.matches(actual_version) {
      if store.try_match_idempotent_retry(
          stream_id, expected_version, actual_version, existing_type, stream_type,
          events,
        )
        is Some(reconstructed) {
        return reconstructed
      }
      raise @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=expected_version,
        actual=actual_version,
      )
    }
    let effective_stream_type = resolve_stream_type(
      stream_id, actual_version, existing_type, stream_type,
    )
    if events.is_empty() {
      return @eventing.AppendResult(
        stream_id~,
        next_expected_version=actual_version,
        last_global_position=last_stream_position,
        recorded_events=[],
      )
    }
    for event in events {
      let id = event.event_id()
      if store.index.known_event_ids.contains(id) {
        raise @eventing.EventStoreError::DuplicateEventId(
          stream_id~,
          event_id=id,
        )
      }
    }
    let recorded_at = store.config.clock().now()
    let planned : Array[@eventing.StoredEvent[@eventing.Payload]] = []
    let mut next_ver = actual_version
    let mut next_pos = store.index.max_global_position
    for event in events {
      let ver = match next_ver {
        None => @eventing.StreamVersion::first()
        Some(v) =>
          v.next() catch {
            _ =>
              raise @eventing.EventStoreError::StorageError(
                reason="stream version overflow",
              )
          }
      }
      let pos = match next_pos {
        None => @eventing.GlobalPosition::first()
        Some(p) =>
          p.next() catch {
            _ =>
              raise @eventing.EventStoreError::StorageError(
                reason="global position overflow",
              )
          }
      }
      planned.push(
        @eventing.StoredEvent(
          event_id=event.event_id(),
          stream_id~,
          stream_type?=effective_stream_type,
          stream_version=ver,
          global_position=pos,
          event_type=event.event_type(),
          schema_version=event.schema_version(),
          recorded_at~,
          metadata=event.metadata(),
          data=event.payload(),
        ),
      )
      next_ver = Some(ver)
      next_pos = Some(pos)
    }

    let recorded_events = ReadOnlyArray::from_array(planned)
    let batch_bytes = encode_event_batch(recorded_events)
    let target_path = match store.config.layout() {
      SingleLog => single_log_path(store.config.root_dir())
      PerStream => {
        store.fs.mkdir_all(streams_dir_path(store.config.root_dir())) catch {
          err => raise fs_error_to_store_error(err)
        }
        stream_file_path(store.config.root_dir(), stream_id)
      }
    }
    let start_offset = store.index.watermarks
      .get(target_path)
      .unwrap_or(ByteOffset::zero())
    store.fs.append_bytes(
      target_path,
      batch_bytes,
      sync=store.config.sync_policy(),
    ) catch {
      err => raise fs_error_to_store_error(err)
    }

    // Index the newly committed lines with exact byte offsets.
    let mut offset_cursor = 0
    for ev in recorded_events {
      let line_start = offset_cursor
      let mut lf = -1
      for j in offset_cursor..<batch_bytes.length() {
        if batch_bytes[j] == b'\n' {
          lf = j
          break
        }
      }
      if lf < 0 {
        raise @eventing.EventStoreError::StorageError(
          reason="internal error: encoded batch line missing newline terminator",
        )
      }
      store.index.insert_record(IndexedRecord::{
        global_position: ev.global_position(),
        stream_id: ev.stream_id(),
        stream_type: ev.stream_type(),
        stream_version: ev.stream_version(),
        event_id: ev.event_id(),
        file_path: target_path,
        byte_offset: ByteOffset::{
          value: start_offset.as_int64() + line_start.to_int64(),
        },
        byte_length: ByteLength::{ value: lf - line_start, },
      })
      offset_cursor = lf + 1
    }
    store.index.watermarks[target_path] = ByteOffset::{
      value: start_offset.as_int64() + batch_bytes.length().to_int64(),
    }

    @eventing.AppendResult(
      stream_id~,
      next_expected_version=next_ver,
      last_global_position=next_pos,
      recorded_events~,
    )
  })
}

///|
async fn[FS : JsonlFileSystem] JsonlEventStore::read_stream_impl(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let store = self.store
  store.with_synced_read(() => {
    guard store.index.streams.get(stream_id) is Some(entry) else { return [] }
    let records = entry.records
    let len = records.length()
    if len == 0 {
      return []
    }
    let len_64 = len.to_int64()
    let limit = match options.batch_size() {
      Some(bs) => bs.to_int()
      None => len
    }
    let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
    match options.direction() {
      Forward => {
        let start_idx = match options.from_version() {
          None => 0
          Some(from_ver) => {
            let v_64 = from_ver.to_int64()
            if v_64 > len_64 {
              return []
            }
            (v_64 - 1L).to_int()
          }
        }
        let remaining = len - start_idx
        let count = if limit < remaining { limit } else { remaining }
        for i in 0..<count {
          out.push(store.read_indexed_record(records[start_idx + i]))
        }
      }
      Backward => {
        let start_idx = match options.from_version() {
          None => len - 1
          Some(from_ver) => {
            let v_64 = from_ver.to_int64()
            if v_64 >= len_64 {
              len - 1
            } else {
              (v_64 - 1L).to_int()
            }
          }
        }
        let available = start_idx + 1
        let count = if limit < available { limit } else { available }
        for i in 0..<count {
          out.push(store.read_indexed_record(records[start_idx - i]))
        }
      }
    }
    ReadOnlyArray::from_array(out)
  })
}

///|
async fn[FS : JsonlFileSystem] JsonlEventStore::read_all_impl(
  self : JsonlEventStore[FS],
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  let store = self.store
  store.with_synced_read(() => {
    let all = store.index.global_records
    let stream_type_filter = options.stream_type()
    let after_pos = options.after_position()
    let limit = options.batch_size().map(bs => bs.to_int())
    let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
    for rec in all {
      if limit is Some(max_count) && out.length() >= max_count {
        break
      }
      if after_pos is Some(cursor) && rec.global_position <= cursor {
        continue
      }
      if stream_type_filter is Some(expected_type) &&
        rec.stream_type != Some(expected_type) {
        continue
      }
      out.push(store.read_indexed_record(rec))
    }
    ReadOnlyArray::from_array(out)
  })
}

///|
async fn[FS : JsonlFileSystem] JsonlEventStore::stream_version_impl(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  let store = self.store
  store.with_synced_read(() => {
    let (version, _, _) = store.index.stream_head(stream_id)
    version
  })
}

///|
/// Atomically append a batch of proposed events to `stream_id` if `expected_version` matches.
pub async fn[FS : JsonlFileSystem] JsonlEventStore::append(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type~ : @eventing.StreamType? = None,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
/// Read recorded events in `stream_id` according to `options`.
pub async fn[FS : JsonlFileSystem] JsonlEventStore::read_stream(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
  options~ : @eventing.ReadStreamOptions = @eventing.ReadStreamOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.read_stream_impl(stream_id, options)
}

///|
/// Read recorded events from the global log in ascending `GlobalPosition` order.
pub async fn[FS : JsonlFileSystem] JsonlEventStore::read_all(
  self : JsonlEventStore[FS],
  options~ : @eventing.ReadAllOptions = @eventing.ReadAllOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.read_all_impl(options)
}

///|
/// Return the latest `StreamVersion` of `stream_id`, or `None` if absent.
pub async fn[FS : JsonlFileSystem] JsonlEventStore::stream_version(
  self : JsonlEventStore[FS],
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  self.stream_version_impl(stream_id)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.EventStore for JsonlEventStore[FS] with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_impl(stream_id, expected_version, events, stream_type)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.EventStore for JsonlEventStore[FS] with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_stream_impl(stream_id, options)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.EventStore for JsonlEventStore[FS] with fn read_all(
  self,
  options~,
) {
  self.read_all_impl(options)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.EventStore for JsonlEventStore[FS] with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_impl(stream_id)
}

///|
/// Durable JSONL implementation of `@eventing.CheckpointStore` storing per-projection atomic
/// JSON files under `<root>/checkpoints/<SafeFileStem>.json`.
pub struct JsonlCheckpointStore[FS] {
  priv store : JsonlStore[FS]
}

///|
/// Load the last committed `GlobalPosition` for `projection`, or `None` if absent.
pub async fn[FS : JsonlFileSystem] JsonlCheckpointStore::load(
  self : JsonlCheckpointStore[FS],
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  let store = self.store
  with_fs_lock(store.fs, store.config, mode=LockMode::Shared, () => {
    store.ensure_open()
    let path = checkpoint_file_path(store.config.root_dir(), projection)
    let size = store.fs.file_size(path) catch {
      err => raise fs_error_to_store_error(err)
    }
    guard size is Some(_) else { return None }
    let raw = store.fs.read_range(path, offset=ByteOffset::zero(), length=None) catch {
      err => raise fs_error_to_store_error(err)
    }
    let text = @utf8.decode(raw) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt UTF-8 in checkpoint '\{path}': \{@debug.to_string(err)}",
        )
    }
    let rec = decode_checkpoint(text) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt checkpoint '\{path}': \{@debug.to_string(err)}",
        )
    }
    if rec.projection_name() != projection {
      raise @eventing.EventStoreError::StorageError(
        reason="checkpoint projection_name mismatch in '\{path}'",
      )
    }
    Some(rec.global_position())
  })
}

///|
/// Persist or overwrite the committed `GlobalPosition` for `projection`.
pub async fn[FS : JsonlFileSystem] JsonlCheckpointStore::save(
  self : JsonlCheckpointStore[FS],
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  let store = self.store
  with_fs_lock(store.fs, store.config, mode=LockMode::Exclusive, () => {
    store.ensure_open()
    let dir = checkpoints_dir_path(store.config.root_dir())
    store.fs.mkdir_all(dir) catch {
      err => raise fs_error_to_store_error(err)
    }
    let path = checkpoint_file_path(store.config.root_dir(), projection)
    let record = CheckpointRecord(
      projection_name=projection,
      global_position=position,
      updated_at=store.config.clock().now(),
    )
    let bytes = @utf8.encode(encode_checkpoint(record))
    store.fs.write_atomic(path, bytes, sync=store.config.sync_policy()) catch {
      err => raise fs_error_to_store_error(err)
    }
  })
}

///|
pub impl[FS : JsonlFileSystem] @eventing.CheckpointStore for JsonlCheckpointStore[
  FS,
] with fn load(self, projection) {
  JsonlCheckpointStore::load(self, projection)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.CheckpointStore for JsonlCheckpointStore[
  FS,
] with fn save(self, projection, position) {
  JsonlCheckpointStore::save(self, projection, position)
}

///|
/// Durable JSONL implementation of `@eventing.SnapshotStore` storing per-stream atomic JSON
/// files under `<root>/snapshots/<SafeFileStem>.json`.
pub struct JsonlSnapshotStore[FS] {
  priv store : JsonlStore[FS]
}

///|
/// Load the latest `Snapshot` for `stream_id`, or `None` if absent.
pub async fn[FS : JsonlFileSystem] JsonlSnapshotStore::load(
  self : JsonlSnapshotStore[FS],
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  let store = self.store
  with_fs_lock(store.fs, store.config, mode=LockMode::Shared, () => {
    store.ensure_open()
    let path = snapshot_file_path(store.config.root_dir(), stream_id)
    let size = store.fs.file_size(path) catch {
      err => raise fs_error_to_store_error(err)
    }
    guard size is Some(_) else { return None }
    let raw = store.fs.read_range(path, offset=ByteOffset::zero(), length=None) catch {
      err => raise fs_error_to_store_error(err)
    }
    let text = @utf8.decode(raw) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt UTF-8 in snapshot '\{path}': \{@debug.to_string(err)}",
        )
    }
    let snap = decode_snapshot(text) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt snapshot '\{path}': \{@debug.to_string(err)}",
        )
    }
    if snap.stream_id() != stream_id {
      raise @eventing.EventStoreError::StorageError(
        reason="snapshot stream_id mismatch in '\{path}'",
      )
    }
    Some(snap)
  })
}

///|
/// Persist or overwrite the latest `Snapshot` for `snapshot.stream_id()`.
pub async fn[FS : JsonlFileSystem] JsonlSnapshotStore::save(
  self : JsonlSnapshotStore[FS],
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  let store = self.store
  with_fs_lock(store.fs, store.config, mode=LockMode::Exclusive, () => {
    store.ensure_open()
    let dir = snapshots_dir_path(store.config.root_dir())
    store.fs.mkdir_all(dir) catch {
      err => raise fs_error_to_store_error(err)
    }
    let path = snapshot_file_path(store.config.root_dir(), snapshot.stream_id())
    let bytes = @utf8.encode(encode_snapshot(snapshot))
    store.fs.write_atomic(path, bytes, sync=store.config.sync_policy()) catch {
      err => raise fs_error_to_store_error(err)
    }
  })
}

///|
pub impl[FS : JsonlFileSystem] @eventing.SnapshotStore for JsonlSnapshotStore[
  FS,
] with fn load(self, stream_id) {
  JsonlSnapshotStore::load(self, stream_id)
}

///|
pub impl[FS : JsonlFileSystem] @eventing.SnapshotStore for JsonlSnapshotStore[
  FS,
] with fn save(self, snapshot) {
  JsonlSnapshotStore::save(self, snapshot)
}
