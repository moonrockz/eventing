///|
pub using @core {
  type BatchPosition,
  type ByteLength,
  type ByteOffset,
  type CheckpointRecord,
  type DecodedEventLine,
  type FsPath,
  type InMemoryFileSystem,
  type JsonlConfig,
  type JsonlConfigError,
  type JsonlFormatError,
  type JsonlFsError,
  type JsonlLayout,
  type JsonlOpenError,
  type JsonlRootDir,
  type LockMode,
  type LockTimeout,
  type LogScanOutcome,
  type RecoveryPolicy,
  type SafeFileStem,
  type ScannedEventRecord,
  type StaleLockTtl,
  type StoreManifest,
  type SyncPolicy,
  trait JsonlFileSystem,
}

///|
/// OS-backed `JsonlFileSystem` implementation combining an in-process `@async.Mutex` gate
/// with cross-process locking and atomic file primitives.
pub struct OsFileSystem {
  priv gate : @async.Mutex
  priv mut tmp_seq : Int64
}

///|
/// Construct a new `OsFileSystem` instance with its own in-process FIFO gate.
pub fn OsFileSystem::OsFileSystem() -> OsFileSystem {
  OsFileSystem::{ gate: @async.Mutex(), tmp_seq: 0L, }
}

///|
fn OsFileSystem::next_tmp_suffix(self : OsFileSystem) -> Int64 {
  self.tmp_seq += 1L
  self.tmp_seq
}

///|
/// Opened OS-backed JSONL store coordinating `JsonlEventStore`, `JsonlCheckpointStore`,
/// and `JsonlSnapshotStore`.
pub struct JsonlStore {
  priv inner : @core.JsonlStore[OsFileSystem]
}

///|
/// Open or bootstrap an OS-backed JSONL store at `config.root_dir()`.
///
/// Creates the directory and `manifest.json` if absent, verifies `format_version` and `layout`,
/// and repairs or rejects torn tails according to `config.recovery_policy()`.
pub async fn JsonlStore::open(
  config : @core.JsonlConfig,
) -> JsonlStore raise @core.JsonlOpenError {
  let fs = OsFileSystem()
  let inner = @core.JsonlStore::open(fs, config)
  JsonlStore::{ inner, }
}

///|
/// Return the immutable `JsonlConfig` used to open this store.
pub fn JsonlStore::config(self : JsonlStore) -> @core.JsonlConfig {
  self.inner.config()
}

///|
/// Return whether this `JsonlStore` has been closed.
pub fn JsonlStore::is_closed(self : JsonlStore) -> Bool {
  self.inner.is_closed()
}

///|
/// Close this `JsonlStore` idempotently after draining any active locked operation.
///
/// Protected against task cancellation so `defer store.close()` always marks the store closed.
pub async fn JsonlStore::close(self : JsonlStore) -> Unit noraise + nocancel {
  @async.protect_from_cancel(() => self.inner.close()) catch {
    _ => ()
  }
}

///|
/// Create a `JsonlEventStore` handle backed by this `JsonlStore`.
pub fn JsonlStore::event_store(self : JsonlStore) -> JsonlEventStore {
  JsonlEventStore::{ inner: self.inner.event_store(), }
}

///|
/// Create a `JsonlCheckpointStore` handle backed by this `JsonlStore`.
pub fn JsonlStore::checkpoint_store(self : JsonlStore) -> JsonlCheckpointStore {
  JsonlCheckpointStore::{ inner: self.inner.checkpoint_store(), }
}

///|
/// Create a `JsonlSnapshotStore` handle backed by this `JsonlStore`.
pub fn JsonlStore::snapshot_store(self : JsonlStore) -> JsonlSnapshotStore {
  JsonlSnapshotStore::{ inner: self.inner.snapshot_store(), }
}

///|
/// Durable OS-backed JSONL implementation of `@eventing.EventStore`.
pub struct JsonlEventStore {
  priv inner : @core.JsonlEventStore[OsFileSystem]
}

///|
/// Atomically append a batch of proposed events to `stream_id` if `expected_version` matches.
pub async fn JsonlEventStore::append(
  self : JsonlEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type~ : @eventing.StreamType? = None,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.inner.append(stream_id, expected_version, events, stream_type~)
}

///|
/// Read recorded events in `stream_id` according to `options`.
pub async fn JsonlEventStore::read_stream(
  self : JsonlEventStore,
  stream_id : @eventing.StreamId,
  options~ : @eventing.ReadStreamOptions = @eventing.ReadStreamOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.inner.read_stream(stream_id, options~)
}

///|
/// Read recorded events from the global log in ascending `GlobalPosition` order.
pub async fn JsonlEventStore::read_all(
  self : JsonlEventStore,
  options~ : @eventing.ReadAllOptions = @eventing.ReadAllOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.inner.read_all(options~)
}

///|
/// Return the latest `StreamVersion` of `stream_id`, or `None` if absent.
pub async fn JsonlEventStore::stream_version(
  self : JsonlEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  self.inner.stream_version(stream_id)
}

///|
pub impl @eventing.EventStore for JsonlEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.inner.append(stream_id, expected_version, events, stream_type~)
}

///|
pub impl @eventing.EventStore for JsonlEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.inner.read_stream(stream_id, options~)
}

///|
pub impl @eventing.EventStore for JsonlEventStore with fn read_all(
  self,
  options~,
) {
  self.inner.read_all(options~)
}

///|
pub impl @eventing.EventStore for JsonlEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.inner.stream_version(stream_id)
}

///|
/// Durable OS-backed JSONL implementation of `@eventing.CheckpointStore`.
pub struct JsonlCheckpointStore {
  priv inner : @core.JsonlCheckpointStore[OsFileSystem]
}

///|
/// Load the last committed `GlobalPosition` for `projection`, or `None` if absent.
pub async fn JsonlCheckpointStore::load(
  self : JsonlCheckpointStore,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  self.inner.load(projection)
}

///|
/// Persist or overwrite the committed `GlobalPosition` for `projection`.
pub async fn JsonlCheckpointStore::save(
  self : JsonlCheckpointStore,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  self.inner.save(projection, position)
}

///|
pub impl @eventing.CheckpointStore for JsonlCheckpointStore with fn load(
  self,
  projection,
) {
  self.inner.load(projection)
}

///|
pub impl @eventing.CheckpointStore for JsonlCheckpointStore with fn save(
  self,
  projection,
  position,
) {
  self.inner.save(projection, position)
}

///|
/// Durable OS-backed JSONL implementation of `@eventing.SnapshotStore`.
pub struct JsonlSnapshotStore {
  priv inner : @core.JsonlSnapshotStore[OsFileSystem]
}

///|
/// Load the latest `Snapshot` for `stream_id`, or `None` if absent.
pub async fn JsonlSnapshotStore::load(
  self : JsonlSnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  self.inner.load(stream_id)
}

///|
/// Persist or overwrite the latest `Snapshot` for `snapshot.stream_id()`.
pub async fn JsonlSnapshotStore::save(
  self : JsonlSnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  self.inner.save(snapshot)
}

///|
pub impl @eventing.SnapshotStore for JsonlSnapshotStore with fn load(
  self,
  stream_id,
) {
  self.inner.load(stream_id)
}

///|
pub impl @eventing.SnapshotStore for JsonlSnapshotStore with fn save(
  self,
  snapshot,
) {
  self.inner.save(snapshot)
}
