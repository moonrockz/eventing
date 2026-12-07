///|
/// Typed storage failure raised by `EventStore`, `CheckpointStore`, and `SnapshotStore`
/// implementations.
#derive(Eq, Debug)
pub(all) suberror EventStoreError {
  /// The stream version did not match the caller's `ExpectedVersion` precondition.
  ConcurrencyConflict(
    stream_id~ : StreamId,
    expected~ : ExpectedVersion,
    actual~ : StreamVersion?,
  )
  /// An `EventId` was duplicated within a batch or reused inconsistently across events.
  DuplicateEventId(stream_id~ : StreamId, event_id~ : EventId)
  /// An event or snapshot codec or upcaster failed while encoding, decoding, or upcasting.
  CodecError(CodecError)
  /// A stream identifier or stream operation violated store invariants.
  InvalidStream(stream_id~ : StreamId, reason~ : String)
  /// An underlying storage failure occurred.
  StorageError(reason~ : String)
}

///|
/// Result returned when an `EventStore::append` call succeeds.
#derive(Eq, Debug)
pub struct AppendResult {
  priv stream_id : StreamId
  priv next_expected_version : StreamVersion?
  priv last_global_position : GlobalPosition?
  priv recorded_events : ReadOnlyArray[StoredEvent[Payload]]
}

///|
fn clone_stored_payload_events(
  events : ReadOnlyArray[StoredEvent[Payload]],
) -> ReadOnlyArray[StoredEvent[Payload]] {
  events.map(event => event.map_data(payload => payload.clone()))
}

///|
/// Construct an immutable `AppendResult`.
///
/// Intended for `EventStore` implementations reporting committed stream coordinates.
/// Defensively deep-copies JSON payloads in `recorded_events`.
pub fn AppendResult::AppendResult(
  stream_id~ : StreamId,
  next_expected_version~ : StreamVersion?,
  last_global_position~ : GlobalPosition?,
  recorded_events~ : ReadOnlyArray[StoredEvent[Payload]],
) -> AppendResult {
  AppendResult::{
    stream_id,
    next_expected_version,
    last_global_position,
    recorded_events: clone_stored_payload_events(recorded_events),
  }
}

///|
/// Return the `StreamId` targeted by the append.
pub fn AppendResult::stream_id(self : AppendResult) -> StreamId {
  self.stream_id
}

///|
/// Return the stream version after the append, or `None` if the stream remains absent.
pub fn AppendResult::next_expected_version(
  self : AppendResult,
) -> StreamVersion? {
  self.next_expected_version
}

///|
/// Return the highest `GlobalPosition` recorded by this append (or the stream's latest
/// `GlobalPosition` for a no-op empty append), or `None` if the stream has no events.
pub fn AppendResult::last_global_position(
  self : AppendResult,
) -> GlobalPosition? {
  self.last_global_position
}

///|
/// Return an isolated immutable sequence of `StoredEvent[Payload]` records committed by this append.
pub fn AppendResult::recorded_events(
  self : AppendResult,
) -> ReadOnlyArray[StoredEvent[Payload]] {
  clone_stored_payload_events(self.recorded_events)
}

///|
/// Immutable options controlling single-stream reads via `EventStore::read_stream`.
///
/// Defaults to `Forward` direction with no starting version bound and no `BatchSize` limit.
/// For `Forward` reads, `from_version` is an inclusive lower bound (`stream_version >= from_version`).
/// For `Backward` reads, `from_version` is an inclusive upper bound (`stream_version <= from_version`).
#derive(Eq, Debug)
pub struct ReadStreamOptions {
  priv from_version : StreamVersion?
  priv direction : ReadDirection
  priv batch_size : BatchSize?
}

///|
/// Construct immutable `ReadStreamOptions`.
///
/// `from_version` defaults to `None`, `direction` defaults to `ReadDirection::Forward`, and
/// `batch_size` defaults to `None`.
pub fn ReadStreamOptions::ReadStreamOptions(
  from_version? : StreamVersion,
  direction~ : ReadDirection = Forward,
  batch_size? : BatchSize,
) -> ReadStreamOptions {
  ReadStreamOptions::{ from_version, direction, batch_size, }
}

///|
/// Return the default `ReadStreamOptions` (`Forward`, unbounded start, unbounded batch size).
pub fn ReadStreamOptions::default() -> ReadStreamOptions {
  ReadStreamOptions::{
    from_version: None,
    direction: Forward,
    batch_size: None,
  }
}

///|
pub impl Default for ReadStreamOptions with fn default() {
  ReadStreamOptions::default()
}

///|
/// Return the optional inclusive starting `StreamVersion` bound.
pub fn ReadStreamOptions::from_version(
  self : ReadStreamOptions,
) -> StreamVersion? {
  self.from_version
}

///|
/// Return the `ReadDirection` (`Forward` or `Backward`).
pub fn ReadStreamOptions::direction(self : ReadStreamOptions) -> ReadDirection {
  self.direction
}

///|
/// Return the optional maximum `BatchSize` to read.
pub fn ReadStreamOptions::batch_size(self : ReadStreamOptions) -> BatchSize? {
  self.batch_size
}

///|
/// Return new `ReadStreamOptions` with `from_version` replaced, leaving `self` unchanged.
pub fn ReadStreamOptions::with_from_version(
  self : ReadStreamOptions,
  from_version : StreamVersion?,
) -> ReadStreamOptions {
  ReadStreamOptions::{
    from_version,
    direction: self.direction,
    batch_size: self.batch_size,
  }
}

///|
/// Return new `ReadStreamOptions` with `direction` replaced, leaving `self` unchanged.
pub fn ReadStreamOptions::with_direction(
  self : ReadStreamOptions,
  direction : ReadDirection,
) -> ReadStreamOptions {
  ReadStreamOptions::{
    from_version: self.from_version,
    direction,
    batch_size: self.batch_size,
  }
}

///|
/// Return new `ReadStreamOptions` with `batch_size` replaced, leaving `self` unchanged.
pub fn ReadStreamOptions::with_batch_size(
  self : ReadStreamOptions,
  batch_size : BatchSize?,
) -> ReadStreamOptions {
  ReadStreamOptions::{
    from_version: self.from_version,
    direction: self.direction,
    batch_size,
  }
}

///|
/// Immutable options controlling global log reads via `EventStore::read_all`.
///
/// `after_position` is an exclusive lower bound (`global_position > after_position`).
/// When `stream_type` is `Some(st)`, only events belonging to streams of that `StreamType` are returned.
#derive(Eq, Debug)
pub struct ReadAllOptions {
  priv after_position : GlobalPosition?
  priv stream_type : StreamType?
  priv batch_size : BatchSize?
}

///|
/// Construct immutable `ReadAllOptions`.
///
/// `after_position`, `stream_type`, and `batch_size` all default to `None`.
pub fn ReadAllOptions::ReadAllOptions(
  after_position? : GlobalPosition,
  stream_type? : StreamType,
  batch_size? : BatchSize,
) -> ReadAllOptions {
  ReadAllOptions::{ after_position, stream_type, batch_size, }
}

///|
/// Return the default `ReadAllOptions` (from the start of the global log, unfiltered, unbounded).
pub fn ReadAllOptions::default() -> ReadAllOptions {
  ReadAllOptions::{ after_position: None, stream_type: None, batch_size: None, }
}

///|
pub impl Default for ReadAllOptions with fn default() {
  ReadAllOptions::default()
}

///|
/// Return the optional exclusive `GlobalPosition` cursor after which to read.
pub fn ReadAllOptions::after_position(self : ReadAllOptions) -> GlobalPosition? {
  self.after_position
}

///|
/// Return the optional `StreamType` category filter.
pub fn ReadAllOptions::stream_type(self : ReadAllOptions) -> StreamType? {
  self.stream_type
}

///|
/// Return the optional maximum `BatchSize` to read.
pub fn ReadAllOptions::batch_size(self : ReadAllOptions) -> BatchSize? {
  self.batch_size
}

///|
/// Return new `ReadAllOptions` with `after_position` replaced, leaving `self` unchanged.
pub fn ReadAllOptions::with_after_position(
  self : ReadAllOptions,
  after_position : GlobalPosition?,
) -> ReadAllOptions {
  ReadAllOptions::{
    after_position,
    stream_type: self.stream_type,
    batch_size: self.batch_size,
  }
}

///|
/// Return new `ReadAllOptions` with `stream_type` replaced, leaving `self` unchanged.
pub fn ReadAllOptions::with_stream_type(
  self : ReadAllOptions,
  stream_type : StreamType?,
) -> ReadAllOptions {
  ReadAllOptions::{
    after_position: self.after_position,
    stream_type,
    batch_size: self.batch_size,
  }
}

///|
/// Return new `ReadAllOptions` with `batch_size` replaced, leaving `self` unchanged.
pub fn ReadAllOptions::with_batch_size(
  self : ReadAllOptions,
  batch_size : BatchSize?,
) -> ReadAllOptions {
  ReadAllOptions::{
    after_position: self.after_position,
    stream_type: self.stream_type,
    batch_size,
  }
}

///|
/// An immutable persisted state snapshot for a stream at an exact `StreamVersion`.
///
/// Defensively deep-copies JSON payloads on construction and read so caller-owned collections
/// cannot mutate a stored `Snapshot`.
#derive(Eq, Debug)
pub struct Snapshot {
  priv stream_id : StreamId
  priv stream_version : StreamVersion
  priv schema_version : SchemaVersion
  priv payload : Payload
  priv recorded_at : Timestamp
}

///|
/// Construct an immutable `Snapshot` from validated domain coordinates and serialized state payload.
///
/// `schema_version` defaults to `SchemaVersion::first()`. Defensively deep-copies JSON payloads.
pub fn Snapshot::Snapshot(
  stream_id~ : StreamId,
  stream_version~ : StreamVersion,
  schema_version~ : SchemaVersion = SchemaVersion::first(),
  payload~ : Payload,
  recorded_at~ : Timestamp,
) -> Snapshot {
  Snapshot::{
    stream_id,
    stream_version,
    schema_version,
    payload: payload.clone(),
    recorded_at,
  }
}

///|
/// Return the `StreamId` this snapshot belongs to.
pub fn Snapshot::stream_id(self : Snapshot) -> StreamId {
  self.stream_id
}

///|
/// Return the exact `StreamVersion` folded into this snapshot.
pub fn Snapshot::stream_version(self : Snapshot) -> StreamVersion {
  self.stream_version
}

///|
/// Return the `SchemaVersion` of the serialized snapshot payload.
pub fn Snapshot::schema_version(self : Snapshot) -> SchemaVersion {
  self.schema_version
}

///|
/// Return an isolated copy of the serialized snapshot `Payload`.
pub fn Snapshot::payload(self : Snapshot) -> Payload {
  self.payload.clone()
}

///|
/// Return the `Timestamp` recorded when this snapshot was created.
pub fn Snapshot::recorded_at(self : Snapshot) -> Timestamp {
  self.recorded_at
}

///|
/// Backend-agnostic async event store contract using MoonBit core only.
pub(open) trait EventStore {
  /// Atomically append a batch of proposed events to `stream_id` if `expected_version` matches.
  async fn append(
    Self,
    StreamId,
    ExpectedVersion,
    ReadOnlyArray[ProposedEvent],
    stream_type~ : StreamType?,
  ) -> AppendResult raise EventStoreError
  /// Read recorded events in `stream_id` according to `options` (`Forward`/`Backward`, `from_version`, `batch_size`).
  async fn read_stream(Self, StreamId, options~ : ReadStreamOptions) -> ReadOnlyArray[
    StoredEvent[Payload],
  ] raise EventStoreError
  /// Read recorded events from the global log in ascending `GlobalPosition` order according to `options`.
  async fn read_all(Self, options~ : ReadAllOptions) -> ReadOnlyArray[
    StoredEvent[Payload],
  ] raise EventStoreError
  /// Return the latest `StreamVersion` of `stream_id`, or `None` if the stream does not exist.
  async fn stream_version(Self, StreamId) -> StreamVersion? raise EventStoreError
}

///|
/// Backend-agnostic async checkpoint persistence contract keyed by `ProjectionName`.
pub(open) trait CheckpointStore {
  /// Load the last committed `GlobalPosition` for `projection`, or `None` if never saved.
  async fn load(Self, ProjectionName) -> GlobalPosition? raise EventStoreError
  /// Persist or overwrite the committed `GlobalPosition` for `projection`.
  async fn save(Self, ProjectionName, GlobalPosition) -> Unit raise EventStoreError
}

///|
/// Backend-agnostic async snapshot persistence contract keyed by `StreamId`.
pub(open) trait SnapshotStore {
  /// Load the latest `Snapshot` for `stream_id`, or `None` if no snapshot is stored.
  async fn load(Self, StreamId) -> Snapshot? raise EventStoreError
  /// Persist or overwrite the latest `Snapshot` for `snapshot.stream_id()`.
  async fn save(Self, Snapshot) -> Unit raise EventStoreError
}
