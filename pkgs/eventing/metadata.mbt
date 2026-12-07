///|
/// Immutable tracing and custom attribute metadata attached to an event.
///
/// Stores optional validated `CorrelationId` and `CausationId` identifiers together with an
/// immutable map of arbitrary user-defined `String` key-value attributes (free-form text with no
/// structural syntax restrictions). All constructors and accessors isolate caller-owned `Map`
/// values so external mutation cannot alter an existing `EventMetadata`.
#derive(Eq, Debug)
pub struct EventMetadata {
  priv correlation_id : CorrelationId?
  priv causation_id : CausationId?
  priv custom : @sorted_map.SortedMap[String, String]
}

///|
/// Construct an immutable `EventMetadata` from optional tracing identifiers and custom attributes.
///
/// Copies all entries from `custom` on entry so mutating the caller's `Map` afterward cannot alter
/// the returned `EventMetadata`.
pub fn EventMetadata::EventMetadata(
  correlation_id? : CorrelationId,
  causation_id? : CausationId,
  custom? : Map[String, String],
) -> EventMetadata {
  let mut entries = @sorted_map.SortedMap::empty()
  if custom is Some(map) {
    for key, value in map {
      entries = entries.insert(key, value)
    }
  }
  EventMetadata::{ correlation_id, causation_id, custom: entries, }
}

///|
/// Return an empty `EventMetadata` with no tracing identifiers and no custom attributes.
pub fn EventMetadata::empty() -> EventMetadata {
  EventMetadata::{
    correlation_id: None,
    causation_id: None,
    custom: @sorted_map.SortedMap::empty(),
  }
}

///|
/// Return the optional `CorrelationId` stored in this metadata.
pub fn EventMetadata::correlation_id(self : EventMetadata) -> CorrelationId? {
  self.correlation_id
}

///|
/// Return the optional `CausationId` stored in this metadata.
pub fn EventMetadata::causation_id(self : EventMetadata) -> CausationId? {
  self.causation_id
}

///|
/// Return the custom attribute value associated with `key`, or `None` if absent.
pub fn EventMetadata::get(self : EventMetadata, key : String) -> String? {
  self.custom.get(key)
}

///|
/// Report whether this metadata contains a custom attribute for `key`.
pub fn EventMetadata::contains(self : EventMetadata, key : String) -> Bool {
  self.custom.contains(key)
}

///|
/// Return an immutable sequence of custom `(key, value)` pairs in deterministic ascending key order.
pub fn EventMetadata::entries(
  self : EventMetadata,
) -> ReadOnlyArray[(String, String)] {
  ReadOnlyArray::from_array(self.custom.to_array())
}

///|
/// Return a freshly allocated `Map` containing all custom attributes.
///
/// Mutating the returned `Map` does not affect this `EventMetadata`.
pub fn EventMetadata::to_map(self : EventMetadata) -> Map[String, String] {
  let copy : Map[String, String] = Map([])
  for entry in self.custom {
    let (key, value) = entry
    copy[key] = value
  }
  copy
}

///|
/// Return a new `EventMetadata` with `correlation_id` replaced while leaving `self` unchanged.
pub fn EventMetadata::with_correlation_id(
  self : EventMetadata,
  correlation_id : CorrelationId?,
) -> EventMetadata {
  EventMetadata::{
    correlation_id,
    causation_id: self.causation_id,
    custom: self.custom,
  }
}

///|
/// Return a new `EventMetadata` with `causation_id` replaced while leaving `self` unchanged.
pub fn EventMetadata::with_causation_id(
  self : EventMetadata,
  causation_id : CausationId?,
) -> EventMetadata {
  EventMetadata::{
    correlation_id: self.correlation_id,
    causation_id,
    custom: self.custom,
  }
}

///|
/// Return a new `EventMetadata` with custom attribute `key` set to `value`, leaving `self` unchanged.
pub fn EventMetadata::with_custom(
  self : EventMetadata,
  key : String,
  value : String,
) -> EventMetadata {
  EventMetadata::{
    correlation_id: self.correlation_id,
    causation_id: self.causation_id,
    custom: self.custom.insert(key, value),
  }
}

///|
/// Return a new `EventMetadata` with custom attribute `key` removed, leaving `self` unchanged.
pub fn EventMetadata::without_custom(
  self : EventMetadata,
  key : String,
) -> EventMetadata {
  EventMetadata::{
    correlation_id: self.correlation_id,
    causation_id: self.causation_id,
    custom: self.custom.remove(key),
  }
}
