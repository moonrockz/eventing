///|
pub using @core {
  type BroadcastChannelName,
  type CommitNotification,
  trait IdbBackend,
  type IdbCheckpointRecord,
  type IdbCursorDirection,
  type IdbDurability,
  type IdbEventRecord,
  type IdbKeyRange,
  type IdbMetadataDto,
  type IdbPayloadDto,
  type IdbProjectionKey,
  type IdbProjectionOp,
  type IdbProjectionSnapshot,
  type IdbProjectionValue,
  type IdbRecord,
  type IdbSnapshotRecord,
  type IdbTxKey,
  type IdbTxMode,
  type IdbTxRequest,
  type IdbTxResponse,
  type IdbTxStep,
  type InMemoryIdbBackend,
  type IndexedDbCloseReason,
  type IndexedDbCodecError,
  type IndexedDbConfig,
  type IndexedDbConfigError,
  type IndexedDbEngine,
  trait IndexedDbInlineProjection,
  type IndexedDbInlineProjectionFn,
  type IndexedDbName,
  type IndexedDbOpenError,
  type IndexedDbSchemaVersion,
  type ObjectStoreName,
  type ProjectionStoreSpec,
}

///|
/// Durable browser / Web Platform IndexedDB store coordinating `IndexedDbEventStore`,
/// `IndexedDbCheckpointStore`, `IndexedDbSnapshotStore`, sequential declarative inline
/// projections, and optional `BroadcastChannel` commit notifications.
pub struct IndexedDbStore {
  priv engine : @core.IndexedDbEngine[BrowserIdbBackend]
  priv notifier : BroadcastNotifier
}

///|
/// Opens or upgrades an IndexedDB database using `config` against `env`
/// (defaulting to `IdbEnvironment::global()`).
pub async fn IndexedDbStore::open(
  config : @core.IndexedDbConfig,
  env~ : IdbEnvironment = IdbEnvironment::global(),
) -> IndexedDbStore raise @core.IndexedDbOpenError {
  let notifier_ref : Ref[BroadcastNotifier?] = Ref(None)
  let backend = BrowserIdbBackend::open(config, env~, on_external_close=() => {
    if notifier_ref.val is Some(n) {
      n.close()
    }
  })
  let notifier = BroadcastNotifier::new(
    config.database(),
    config.broadcast_channel(),
  )
  notifier_ref.val = Some(notifier)
  if @core.IdbBackend::is_closed(backend) {
    notifier.close()
  }
  let engine = @core.IndexedDbEngine(backend~, config~)
  ignore(engine.on_commit(notif => notifier.publish(notif)))
  { engine, notifier, }
}

///|
/// Returns whether cross-tab `BroadcastChannel` transport is active on this store.
pub fn IndexedDbStore::is_broadcast_available(self : IndexedDbStore) -> Bool {
  self.notifier.is_available()
}

///|
/// Registers a synchronous commit notification listener receiving both same-tab commits on
/// this store and filtered cross-tab `BroadcastChannel` notifications for the same database.
pub fn IndexedDbStore::subscribe(
  self : IndexedDbStore,
  listener : (@core.CommitNotification) -> Unit,
) -> IdbSubscription {
  self.notifier.subscribe(listener)
}

///|
/// Closes this store and any open `BroadcastChannel` idempotently with
/// `IndexedDbCloseReason::Explicit`.
pub fn IndexedDbStore::close(self : IndexedDbStore) -> Unit {
  self.notifier.close()
  self.engine.close()
}

///|
/// Returns the immutable `IndexedDbConfig` used to open this store.
pub fn IndexedDbStore::config(self : IndexedDbStore) -> @core.IndexedDbConfig {
  self.engine.config()
}

///|
/// Returns whether this store connection has been closed.
pub fn IndexedDbStore::is_closed(self : IndexedDbStore) -> Bool {
  self.engine.is_closed()
}

///|
/// Returns the reason this store transitioned to closed, or `None` while open.
pub fn IndexedDbStore::close_reason(
  self : IndexedDbStore,
) -> @core.IndexedDbCloseReason? {
  self.engine.close_reason()
}

///|
/// Returns a new `IndexedDbStore` with `projection` appended to its immutable inline
/// projection pipeline. Existing store handles and derived `IndexedDbEventStore` handles
/// remain unchanged.
pub fn[P : @core.IndexedDbInlineProjection] IndexedDbStore::with_inline_projection(
  self : IndexedDbStore,
  projection : P,
) -> IndexedDbStore {
  {
    engine: self.engine.with_inline_projection(projection),
    notifier: self.notifier,
  }
}

///|
/// Reads a single record from a declared custom projection object store.
pub async fn IndexedDbStore::read_projection(
  self : IndexedDbStore,
  store : @core.ObjectStoreName,
  key : String,
) -> @core.IdbProjectionValue? raise @eventing.EventStoreError {
  self.engine.read_projection(store, key)
}

///|
/// Returns an `IndexedDbEventStore` handle backed by this `IndexedDbStore`.
pub fn IndexedDbStore::event_store(
  self : IndexedDbStore,
) -> IndexedDbEventStore {
  { inner: self.engine.event_store(), }
}

///|
/// Returns an `IndexedDbCheckpointStore` handle backed by this `IndexedDbStore`.
pub fn IndexedDbStore::checkpoint_store(
  self : IndexedDbStore,
) -> IndexedDbCheckpointStore {
  { inner: self.engine.checkpoint_store(), }
}

///|
/// Returns an `IndexedDbSnapshotStore` handle backed by this `IndexedDbStore`.
pub fn IndexedDbStore::snapshot_store(
  self : IndexedDbStore,
) -> IndexedDbSnapshotStore {
  { inner: self.engine.snapshot_store(), }
}

///|
/// Durable IndexedDB implementation of `@eventing.EventStore`.
pub struct IndexedDbEventStore {
  priv inner : @core.IndexedDbEventStore[BrowserIdbBackend]
}

///|
/// Atomically appends a batch of proposed events to `stream_id` if `expected_version` matches.
pub async fn IndexedDbEventStore::append(
  self : IndexedDbEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type~ : @eventing.StreamType? = None,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.inner.append(stream_id, expected_version, events, stream_type~)
}

///|
/// Reads recorded events in `stream_id` according to `options`.
pub async fn IndexedDbEventStore::read_stream(
  self : IndexedDbEventStore,
  stream_id : @eventing.StreamId,
  options~ : @eventing.ReadStreamOptions = @eventing.ReadStreamOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.inner.read_stream(stream_id, options~)
}

///|
/// Reads recorded events from the global log in ascending `GlobalPosition` order.
pub async fn IndexedDbEventStore::read_all(
  self : IndexedDbEventStore,
  options~ : @eventing.ReadAllOptions = @eventing.ReadAllOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  self.inner.read_all(options~)
}

///|
/// Returns the latest `StreamVersion` of `stream_id`, or `None` if absent.
pub async fn IndexedDbEventStore::stream_version(
  self : IndexedDbEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  self.inner.stream_version(stream_id)
}

///|
pub impl @eventing.EventStore for IndexedDbEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.inner.append(stream_id, expected_version, events, stream_type~)
}

///|
pub impl @eventing.EventStore for IndexedDbEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.inner.read_stream(stream_id, options~)
}

///|
pub impl @eventing.EventStore for IndexedDbEventStore with fn read_all(
  self,
  options~,
) {
  self.inner.read_all(options~)
}

///|
pub impl @eventing.EventStore for IndexedDbEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.inner.stream_version(stream_id)
}

///|
/// Durable IndexedDB implementation of `@eventing.CheckpointStore`.
pub struct IndexedDbCheckpointStore {
  priv inner : @core.IndexedDbCheckpointStore[BrowserIdbBackend]
}

///|
/// Loads the last committed `GlobalPosition` for `projection`, or `None` if absent.
pub async fn IndexedDbCheckpointStore::load(
  self : IndexedDbCheckpointStore,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  self.inner.load(projection)
}

///|
/// Persists or overwrites the committed `GlobalPosition` for `projection`.
pub async fn IndexedDbCheckpointStore::save(
  self : IndexedDbCheckpointStore,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  self.inner.save(projection, position)
}

///|
pub impl @eventing.CheckpointStore for IndexedDbCheckpointStore with fn load(
  self,
  projection,
) {
  self.inner.load(projection)
}

///|
pub impl @eventing.CheckpointStore for IndexedDbCheckpointStore with fn save(
  self,
  projection,
  position,
) {
  self.inner.save(projection, position)
}

///|
/// Durable IndexedDB implementation of `@eventing.SnapshotStore`.
pub struct IndexedDbSnapshotStore {
  priv inner : @core.IndexedDbSnapshotStore[BrowserIdbBackend]
}

///|
/// Loads the latest `Snapshot` for `stream_id`, or `None` if absent.
pub async fn IndexedDbSnapshotStore::load(
  self : IndexedDbSnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  self.inner.load(stream_id)
}

///|
/// Persists or overwrites the latest `Snapshot` for `snapshot.stream_id()`.
pub async fn IndexedDbSnapshotStore::save(
  self : IndexedDbSnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  self.inner.save(snapshot)
}

///|
pub impl @eventing.SnapshotStore for IndexedDbSnapshotStore with fn load(
  self,
  stream_id,
) {
  self.inner.load(stream_id)
}

///|
pub impl @eventing.SnapshotStore for IndexedDbSnapshotStore with fn save(
  self,
  snapshot,
) {
  self.inner.save(snapshot)
}
