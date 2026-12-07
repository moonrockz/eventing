///|
/// Typed storage failure raised by `EventStore` implementations.
#derive(Eq, Debug)
pub(all) suberror EventStoreError {
  /// The stream version did not match the caller's `ExpectedVersion` precondition.
  ConcurrencyConflict(
    stream_id~ : StreamId,
    expected~ : ExpectedVersion,
    actual~ : StreamVersion?,
  )
  /// An `EventId` was duplicated within a batch or reused inconsistently on the stream.
  DuplicateEventId(stream_id~ : StreamId, event_id~ : EventId)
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
/// Return the highest `GlobalPosition` recorded by this append, or `None` if no events were recorded.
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
/// Backend-agnostic async event store contract using MoonBit core only.
pub(open) trait EventStore {
  /// Atomically append a batch of proposed events to `stream_id` if `expected_version` matches.
  async fn append(Self, StreamId, ExpectedVersion, ReadOnlyArray[ProposedEvent]) -> AppendResult raise EventStoreError
  /// Read all recorded events in `stream_id` in ascending `StreamVersion` order.
  async fn read_stream(Self, StreamId) -> ReadOnlyArray[StoredEvent[Payload]] raise EventStoreError
  /// Return the latest `StreamVersion` of `stream_id`, or `None` if the stream does not exist.
  async fn stream_version(Self, StreamId) -> StreamVersion? raise EventStoreError
}
