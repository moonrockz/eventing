///|
/// Identifies the wire format family of a `Payload` without carrying its contents.
#derive(Eq, Debug)
pub(all) enum PayloadKind {
  /// A structured JSON payload (`Payload::Json`).
  Json
  /// A typed binary payload (`Payload::Binary`).
  Binary
}

///|
/// Return the `PayloadKind` identifying whether this `Payload` is JSON or binary.
pub fn Payload::kind(self : Payload) -> PayloadKind {
  match self {
    Json(_) => PayloadKind::Json
    Binary(_, ..) => PayloadKind::Binary
  }
}

///|
/// Typed failure raised during `EventCodec` encoding, decoding, or `Upcaster` schema evolution.
#derive(Eq, Debug)
pub(all) suberror CodecError {
  /// Decoding encountered an `EventType` that the codec does not recognize.
  UnknownEventType(event_type~ : EventType)
  /// Decoding or upcasting received a `Payload` variant that does not match the expected format.
  PayloadMismatch(
    event_type~ : EventType,
    expected~ : PayloadKind,
    actual~ : PayloadKind,
  )
  /// Decoding received a `Payload` with missing fields, an unexpected `ContentType`, or invalid
  /// domain data.
  MalformedPayload(event_type~ : EventType, reason~ : String)
  /// Encoding a domain event into wire form failed.
  EncodeFailed(reason~ : String)
  /// An `Upcaster` step failed while transforming an event.
  UpcastFailed(event_type~ : EventType, reason~ : String)
}

///|
/// Serialized wire representation of a domain event produced by `EventCodec::encode`.
///
/// Carries the explicit `EventType`, `SchemaVersion`, and `Payload` without event identity,
/// metadata, or store-assigned coordinates.
#derive(Eq, Debug)
pub struct EncodedEvent {
  priv event_type : EventType
  priv schema_version : SchemaVersion
  priv payload : Payload
}

///|
/// Construct an immutable `EncodedEvent` from validated wire values.
///
/// `schema_version` defaults to `SchemaVersion::first()`. Deep-copies JSON payloads so later
/// mutation of caller-owned collections cannot alter the encoded event.
pub fn EncodedEvent::EncodedEvent(
  event_type~ : EventType,
  schema_version~ : SchemaVersion = SchemaVersion::first(),
  payload~ : Payload,
) -> EncodedEvent {
  EncodedEvent::{ event_type, schema_version, payload: payload.clone(), }
}

///|
/// Return the explicit wire `EventType` of this encoded event.
pub fn EncodedEvent::event_type(self : EncodedEvent) -> EventType {
  self.event_type
}

///|
/// Return the `SchemaVersion` of this encoded event.
pub fn EncodedEvent::schema_version(self : EncodedEvent) -> SchemaVersion {
  self.schema_version
}

///|
/// Return an isolated copy of the serialized `Payload` of this encoded event.
pub fn EncodedEvent::payload(self : EncodedEvent) -> Payload {
  self.payload.clone()
}

///|
/// Convert this `EncodedEvent` into a `ProposedEvent` by attaching an `EventId` and optional
/// `EventMetadata`.
///
/// `metadata` defaults to `EventMetadata::empty()`.
pub fn EncodedEvent::to_proposed_event(
  self : EncodedEvent,
  event_id~ : EventId,
  metadata~ : EventMetadata = EventMetadata::empty(),
) -> ProposedEvent {
  ProposedEvent(
    event_id~,
    event_type=self.event_type,
    schema_version=self.schema_version,
    payload=self.payload,
    metadata~,
  )
}

///|
/// Pure read-time event transformation upgrading historical `(EventType, Payload)` values to newer
/// schemas without mutating persisted event streams.
pub struct Upcaster {
  priv transform : (EventType, Payload) -> (EventType, Payload) raise CodecError
}

///|
/// Construct an `Upcaster` from a pure transformation function.
pub fn Upcaster::Upcaster(
  transform : (EventType, Payload) -> (EventType, Payload) raise CodecError,
) -> Upcaster {
  Upcaster::{ transform, }
}

///|
/// Return an `Upcaster` that passes every `(EventType, Payload)` through unchanged.
pub fn Upcaster::identity() -> Upcaster {
  Upcaster((event_type, payload) => (event_type, payload))
}

///|
/// Return an `Upcaster` that transforms events matching `target` and passes all other `EventType`
/// values through unchanged.
pub fn Upcaster::for_event_type(
  target : EventType,
  transform : (Payload) -> (EventType, Payload) raise CodecError,
) -> Upcaster {
  Upcaster((event_type, payload) => {
    if event_type == target {
      transform(payload)
    } else {
      (event_type, payload)
    }
  })
}

///|
/// Compose two `Upcaster` values so `self` runs first and `next` receives its output.
pub fn Upcaster::and_then(self : Upcaster, next : Upcaster) -> Upcaster {
  Upcaster((event_type, payload) => {
    let (mid_type, mid_payload) = self.apply(event_type, payload)
    next.apply(mid_type, mid_payload)
  })
}

///|
/// Compose an ordered sequence of `Upcaster` steps left-to-right into a single `Upcaster`.
///
/// An empty sequence acts as `Upcaster::identity()`. If any step raises `CodecError`, execution
/// stops immediately and propagates that error.
pub fn Upcaster::pipeline(steps : ReadOnlyArray[Upcaster]) -> Upcaster {
  Upcaster((event_type, payload) => {
    let mut current_type = event_type
    let mut current_payload = payload
    for step in steps {
      let (next_type, next_payload) = step.apply(current_type, current_payload)
      current_type = next_type
      current_payload = next_payload
    }
    (current_type, current_payload)
  })
}

///|
/// Apply this `Upcaster` to an `(EventType, Payload)` pair.
///
/// Deep-copies JSON payloads on input and output so transformations cannot mutate caller-owned
/// collections or leak shared mutable references.
pub fn Upcaster::apply(
  self : Upcaster,
  event_type : EventType,
  payload : Payload,
) -> (EventType, Payload) raise CodecError {
  let (next_type, next_payload) = (self.transform)(event_type, payload.clone())
  (next_type, next_payload.clone())
}

///|
/// Pure bidirectional codec mapping domain events `E` to and from explicit wire `EventType` and
/// `Payload` values without relying on internal MoonBit type names.
pub struct EventCodec[E] {
  priv encode : (E) -> EncodedEvent raise CodecError
  priv decode : (EventType, Payload) -> E raise CodecError
}

///|
/// Construct an immutable `EventCodec[E]` from pure `encode` and `decode` functions.
pub fn[E] EventCodec::EventCodec(
  encode~ : (E) -> EncodedEvent raise CodecError,
  decode~ : (EventType, Payload) -> E raise CodecError,
) -> EventCodec[E] {
  EventCodec::{ encode, decode, }
}

///|
/// Encode a domain event `E` into an immutable `EncodedEvent` carrying explicit wire metadata.
pub fn[E] EventCodec::encode(
  self : EventCodec[E],
  event : E,
) -> EncodedEvent raise CodecError {
  (self.encode)(event)
}

///|
/// Decode an explicit `(EventType, Payload)` pair into a domain event `E`.
///
/// Deep-copies JSON payloads before invoking the codec so decoding cannot mutate caller-owned
/// collections.
pub fn[E] EventCodec::decode(
  self : EventCodec[E],
  event_type : EventType,
  payload : Payload,
) -> E raise CodecError {
  (self.decode)(event_type, payload.clone())
}

///|
/// Decode an `EncodedEvent` into a domain event `E`.
pub fn[E] EventCodec::decode_encoded(
  self : EventCodec[E],
  encoded : EncodedEvent,
) -> E raise CodecError {
  self.decode(encoded.event_type(), encoded.payload())
}

///|
/// Decode a `StoredEvent[Payload]` into a `StoredEvent[E]` while preserving all persistence
/// coordinates and metadata without mutating the input event.
pub fn[E] EventCodec::decode_stored(
  self : EventCodec[E],
  stored : StoredEvent[Payload],
) -> StoredEvent[E] raise CodecError {
  let decoded = self.decode(stored.event_type(), stored.data())
  stored.map_data(_ => decoded)
}

///|
/// Return a new `EventCodec[E]` that runs `upcaster` before decoding while leaving `encode`
/// unchanged.
pub fn[E] EventCodec::with_upcaster(
  self : EventCodec[E],
  upcaster : Upcaster,
) -> EventCodec[E] {
  let encode_fn = self.encode
  let decode_fn = self.decode
  EventCodec::{
    encode: encode_fn,
    decode: (event_type, payload) => {
      let (upgraded_type, upgraded_payload) = upcaster.apply(
        event_type, payload,
      )
      decode_fn(upgraded_type, upgraded_payload)
    },
  }
}
