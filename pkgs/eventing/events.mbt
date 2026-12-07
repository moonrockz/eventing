///|
fn clone_json(value : Json) -> Json {
  match value {
    Null | True | False | Number(_) | String(_) => value
    Array(items) => Json::array(items.map(clone_json))
    Object(entries) => {
      let copy : Map[String, Json] = Map([])
      for key, entry in entries {
        copy[key] = clone_json(entry)
      }
      Json::object(copy)
    }
  }
}

///|
/// Serialized event payload carrying either structured JSON or typed binary bytes.
#derive(Eq, Debug)
pub(all) enum Payload {
  /// A structured JSON payload.
  Json(Json)
  /// An immutable binary payload paired with its validated `ContentType`.
  Binary(Bytes, content_type~ : ContentType)
}

///|
/// Return a deep copy of this `Payload` with all nested JSON arrays and objects isolated from
/// external mutation.
pub fn Payload::clone(self : Payload) -> Payload {
  match self {
    Json(value) => Json(clone_json(value))
    Binary(bytes, content_type~) => Binary(bytes, content_type~)
  }
}

///|
/// An unrecorded event proposed for append to an `EventStore`.
///
/// Carries only caller-authored fields (`EventId`, `EventType`, `SchemaVersion`, `Payload`, and
/// `EventMetadata`) and omits store-assigned coordinates such as `StreamId`, `StreamType`,
/// `StreamVersion`, `GlobalPosition`, and recorded `Timestamp`.
#derive(Eq, Debug)
pub struct ProposedEvent {
  priv event_id : EventId
  priv event_type : EventType
  priv schema_version : SchemaVersion
  priv payload : Payload
  priv metadata : EventMetadata
}

///|
/// Construct an immutable `ProposedEvent` from validated domain inputs.
///
/// `schema_version` defaults to `SchemaVersion::first()` and `metadata` defaults to
/// `EventMetadata::empty()`. Defensively deep-copies JSON payloads so later mutation of
/// caller-owned collections cannot alter the event.
pub fn ProposedEvent::ProposedEvent(
  event_id~ : EventId,
  event_type~ : EventType,
  schema_version~ : SchemaVersion = SchemaVersion::first(),
  payload~ : Payload,
  metadata~ : EventMetadata = EventMetadata::empty(),
) -> ProposedEvent {
  ProposedEvent::{
    event_id,
    event_type,
    schema_version,
    payload: payload.clone(),
    metadata,
  }
}

///|
/// Return the unique `EventId` of this proposed event.
pub fn ProposedEvent::event_id(self : ProposedEvent) -> EventId {
  self.event_id
}

///|
/// Return the wire `EventType` of this proposed event.
pub fn ProposedEvent::event_type(self : ProposedEvent) -> EventType {
  self.event_type
}

///|
/// Return the `SchemaVersion` of this proposed event.
pub fn ProposedEvent::schema_version(self : ProposedEvent) -> SchemaVersion {
  self.schema_version
}

///|
/// Return an isolated copy of the serialized `Payload` of this proposed event.
pub fn ProposedEvent::payload(self : ProposedEvent) -> Payload {
  self.payload.clone()
}

///|
/// Return the immutable `EventMetadata` of this proposed event.
pub fn ProposedEvent::metadata(self : ProposedEvent) -> EventMetadata {
  self.metadata
}

///|
/// A persisted event envelope carrying store-assigned coordinates and event data `E`.
#derive(Eq, Debug)
pub struct StoredEvent[E] {
  priv event_id : EventId
  priv stream_id : StreamId
  priv stream_type : StreamType?
  priv stream_version : StreamVersion
  priv global_position : GlobalPosition
  priv event_type : EventType
  priv schema_version : SchemaVersion
  priv recorded_at : Timestamp
  priv metadata : EventMetadata
  priv data : E
}

///|
/// Construct a `StoredEvent[E]` from validated persistence coordinates and event data.
///
/// Intended for `EventStore` implementations and storage adapters materializing persisted records.
/// `stream_type` defaults to `None`, `schema_version` defaults to `SchemaVersion::first()`, and
/// `metadata` defaults to `EventMetadata::empty()`.
pub fn[E] StoredEvent::StoredEvent(
  event_id~ : EventId,
  stream_id~ : StreamId,
  stream_type? : StreamType,
  stream_version~ : StreamVersion,
  global_position~ : GlobalPosition,
  event_type~ : EventType,
  schema_version~ : SchemaVersion = SchemaVersion::first(),
  recorded_at~ : Timestamp,
  metadata~ : EventMetadata = EventMetadata::empty(),
  data~ : E,
) -> StoredEvent[E] {
  StoredEvent::{
    event_id,
    stream_id,
    stream_type,
    stream_version,
    global_position,
    event_type,
    schema_version,
    recorded_at,
    metadata,
    data,
  }
}

///|
/// Return the unique `EventId` of this stored event.
pub fn[E] StoredEvent::event_id(self : StoredEvent[E]) -> EventId {
  self.event_id
}

///|
/// Return the `StreamId` to which this event belongs.
pub fn[E] StoredEvent::stream_id(self : StoredEvent[E]) -> StreamId {
  self.stream_id
}

///|
/// Return the optional `StreamType` category associated with this event's stream.
pub fn[E] StoredEvent::stream_type(self : StoredEvent[E]) -> StreamType? {
  self.stream_type
}

///|
/// Return the per-stream `StreamVersion` assigned when this event was recorded.
pub fn[E] StoredEvent::stream_version(self : StoredEvent[E]) -> StreamVersion {
  self.stream_version
}

///|
/// Return the monotonic `GlobalPosition` assigned when this event was recorded.
pub fn[E] StoredEvent::global_position(self : StoredEvent[E]) -> GlobalPosition {
  self.global_position
}

///|
/// Return the wire `EventType` of this stored event.
pub fn[E] StoredEvent::event_type(self : StoredEvent[E]) -> EventType {
  self.event_type
}

///|
/// Return the `SchemaVersion` recorded for this stored event.
pub fn[E] StoredEvent::schema_version(self : StoredEvent[E]) -> SchemaVersion {
  self.schema_version
}

///|
/// Return the `Timestamp` recorded by the event store's `Clock`.
pub fn[E] StoredEvent::recorded_at(self : StoredEvent[E]) -> Timestamp {
  self.recorded_at
}

///|
/// Return the immutable `EventMetadata` recorded with this stored event.
pub fn[E] StoredEvent::metadata(self : StoredEvent[E]) -> EventMetadata {
  self.metadata
}

///|
/// Return the event payload or decoded domain event `E`.
pub fn[E] StoredEvent::data(self : StoredEvent[E]) -> E {
  self.data
}

///|
/// Return a new `StoredEvent[U]` with the same persistence coordinates and transformed data.
pub fn[E, U] StoredEvent::map_data(
  self : StoredEvent[E],
  f : (E) -> U,
) -> StoredEvent[U] {
  StoredEvent::{
    event_id: self.event_id,
    stream_id: self.stream_id,
    stream_type: self.stream_type,
    stream_version: self.stream_version,
    global_position: self.global_position,
    event_type: self.event_type,
    schema_version: self.schema_version,
    recorded_at: self.recorded_at,
    metadata: self.metadata,
    data: f(self.data),
  }
}
