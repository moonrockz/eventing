///|
pub fn encode_expected_version(expected : @eventing.ExpectedVersion) -> Json {
  match expected {
    Any => tag_unit("any")
    NoStream => tag_unit("noStream")
    StreamExists => tag_unit("streamExists")
    Exact(v) => tag_value("exact", encode_int64(v.to_int64()))
  }
}

///|
pub fn decode_expected_version(
  value : Json,
) -> @eventing.ExpectedVersion raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="ExpectedVersion")
  match tag {
    "any" => {
      expect_unit_payload(payload, context="ExpectedVersion.any")
      @eventing.ExpectedVersion::Any
    }
    "noStream" => {
      expect_unit_payload(payload, context="ExpectedVersion.noStream")
      @eventing.ExpectedVersion::NoStream
    }
    "streamExists" => {
      expect_unit_payload(payload, context="ExpectedVersion.streamExists")
      @eventing.ExpectedVersion::StreamExists
    }
    "exact" => @eventing.ExpectedVersion::Exact(decode_stream_version(payload))
    _ => raise WireDecodeError::InvalidVariant(context="ExpectedVersion", tag~)
  }
}

///|
pub fn encode_read_direction(dir : @eventing.ReadDirection) -> Json {
  match dir {
    Forward => tag_unit("forward")
    Backward => tag_unit("backward")
  }
}

///|
pub fn decode_read_direction(
  value : Json,
) -> @eventing.ReadDirection raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="ReadDirection")
  expect_unit_payload(payload, context="ReadDirection.\{tag}")
  match tag {
    "forward" => @eventing.ReadDirection::Forward
    "backward" => @eventing.ReadDirection::Backward
    _ => raise WireDecodeError::InvalidVariant(context="ReadDirection", tag~)
  }
}

///|
pub fn encode_payload(payload : @eventing.Payload, blobs : BlobTable) -> Json {
  match payload {
    Json(j) => tag_value("json", clone_json(j))
    Binary(bytes, content_type~) => {
      let blob_index = blobs.push(bytes)
      tag_value(
        "binary",
        obj([
          ("blobIndex", encode_int32(blob_index)),
          ("contentType", Json::string(content_type.as_string())),
        ]),
      )
    }
  }
}

///|
pub fn decode_payload(
  value : Json,
  blobs : BlobTable,
) -> @eventing.Payload raise WireDecodeError {
  let (tag, inner) = expect_tagged(value, context="Payload")
  match tag {
    "json" => @eventing.Payload::Json(clone_json(inner))
    "binary" => {
      let map = expect_object(inner, context="Payload.binary")
      let blob_index = expect_int32(
        require_field(map, "blobIndex"),
        field="blobIndex",
      )
      let content_type = decode_content_type(require_field(map, "contentType"))
      let bytes = blobs.get(blob_index)
      @eventing.Payload::Binary(bytes, content_type~)
    }
    _ => raise WireDecodeError::InvalidVariant(context="Payload", tag~)
  }
}

///|
/// Encode `EventMetadata` using an array of `[key, value]` entries for custom metadata so
/// keys like `"__proto__"` round-trip safely through JS `JSON.parse`.
pub fn encode_metadata(meta : @eventing.EventMetadata) -> Json {
  let fields : Array[(String, Json)] = []
  if meta.correlation_id() is Some(cid) {
    fields.push(("correlationId", Json::string(cid.as_string())))
  }
  if meta.causation_id() is Some(cid) {
    fields.push(("causationId", Json::string(cid.as_string())))
  }
  let raw_pairs : Array[(String, String)] = []
  for pair in meta.entries() {
    raw_pairs.push(pair)
  }
  raw_pairs.sort_by(fn(a, b) { a.0.lexical_compare(b.0) })
  let custom_pairs : Array[Json] = []
  for pair in raw_pairs {
    custom_pairs.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  fields.push(("custom", Json::array(custom_pairs)))
  obj(fields)
}

///|
pub fn decode_metadata(
  value : Json,
) -> @eventing.EventMetadata raise WireDecodeError {
  let map = expect_object(value, context="EventMetadata")
  let correlation_id : @eventing.CorrelationId? = match
    map.get("correlationId") {
    Some(v) => Some(decode_correlation_id(v))
    None => None
  }
  let causation_id : @eventing.CausationId? = match map.get("causationId") {
    Some(v) => Some(decode_causation_id(v))
    None => None
  }
  let custom : Map[String, String] = Map([])
  if map.get("custom") is Some(raw_custom) {
    let items = expect_array(raw_custom, field="custom")
    for item in items {
      let pair = expect_array(item, field="custom[]")
      if pair.length() != 2 {
        raise WireDecodeError::InvalidDomainValue(
          field="custom[]",
          reason="expected [key, value] pair",
        )
      }
      let k = expect_string(pair[0], field="custom[][0]")
      let v = expect_string(pair[1], field="custom[][1]")
      custom[k] = v
    }
  }
  @eventing.EventMetadata(correlation_id?, causation_id?, custom~)
}

///|
pub fn encode_proposed_event(
  event : @eventing.ProposedEvent,
  blobs : BlobTable,
) -> Json {
  obj([
    ("eventId", Json::string(event.event_id().as_string())),
    ("eventType", Json::string(event.event_type().as_string())),
    ("schemaVersion", encode_int32(event.schema_version().to_int())),
    ("payload", encode_payload(event.payload(), blobs)),
    ("metadata", encode_metadata(event.metadata())),
  ])
}

///|
pub fn decode_proposed_event(
  value : Json,
  blobs : BlobTable,
) -> @eventing.ProposedEvent raise WireDecodeError {
  let map = expect_object(value, context="ProposedEvent")
  let event_id = decode_event_id(require_field(map, "eventId"))
  let event_type = decode_event_type(require_field(map, "eventType"))
  let schema_version : @eventing.SchemaVersion? = match
    map.get("schemaVersion") {
    Some(v) => Some(decode_schema_version(v))
    None => None
  }
  let payload = decode_payload(require_field(map, "payload"), blobs)
  let metadata : @eventing.EventMetadata? = match map.get("metadata") {
    Some(v) => Some(decode_metadata(v))
    None => None
  }
  @eventing.ProposedEvent(
    event_id~,
    event_type~,
    schema_version?,
    payload~,
    metadata?,
  )
}

///|
pub fn encode_stored_event(
  event : @eventing.StoredEvent[@eventing.Payload],
  blobs : BlobTable,
) -> Json {
  let fields : Array[(String, Json)] = [
    ("eventId", Json::string(event.event_id().as_string())),
    ("streamId", Json::string(event.stream_id().as_string())),
  ]
  if event.stream_type() is Some(st) {
    fields.push(("streamType", Json::string(st.as_string())))
  }
  fields.push(
    ("streamVersion", encode_int64(event.stream_version().to_int64())),
  )
  fields.push(
    ("globalPosition", encode_int64(event.global_position().to_int64())),
  )
  fields.push(("eventType", Json::string(event.event_type().as_string())))
  fields.push(("schemaVersion", encode_int32(event.schema_version().to_int())))
  fields.push(("recordedAt", encode_int64(event.recorded_at().epoch_millis())))
  fields.push(("metadata", encode_metadata(event.metadata())))
  fields.push(("data", encode_payload(event.data(), blobs)))
  obj(fields)
}

///|
pub fn decode_stored_event(
  value : Json,
  blobs : BlobTable,
) -> @eventing.StoredEvent[@eventing.Payload] raise WireDecodeError {
  let map = expect_object(value, context="StoredEvent")
  let event_id = decode_event_id(require_field(map, "eventId"))
  let stream_id = decode_stream_id(require_field(map, "streamId"))
  let stream_type : @eventing.StreamType? = match map.get("streamType") {
    Some(v) => Some(decode_stream_type(v))
    None => None
  }
  let stream_version = decode_stream_version(
    require_field(map, "streamVersion"),
  )
  let global_position = decode_global_position(
    require_field(map, "globalPosition"),
  )
  let event_type = decode_event_type(require_field(map, "eventType"))
  let schema_version : @eventing.SchemaVersion? = match
    map.get("schemaVersion") {
    Some(v) => Some(decode_schema_version(v))
    None => None
  }
  let recorded_at = decode_timestamp(require_field(map, "recordedAt"))
  let metadata : @eventing.EventMetadata? = match map.get("metadata") {
    Some(v) => Some(decode_metadata(v))
    None => None
  }
  let data = decode_payload(require_field(map, "data"), blobs)
  @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_type?,
    stream_version~,
    global_position~,
    event_type~,
    schema_version?,
    recorded_at~,
    metadata?,
    data~,
  )
}

///|
pub fn encode_append_result(
  result : @eventing.AppendResult,
  blobs : BlobTable,
) -> Json {
  let fields : Array[(String, Json)] = [
    ("streamId", Json::string(result.stream_id().as_string())),
  ]
  if result.next_expected_version() is Some(v) {
    fields.push(("nextExpectedVersion", encode_int64(v.to_int64())))
  }
  if result.last_global_position() is Some(pos) {
    fields.push(("lastGlobalPosition", encode_int64(pos.to_int64())))
  }
  let events : Array[Json] = []
  for ev in result.recorded_events() {
    events.push(encode_stored_event(ev, blobs))
  }
  fields.push(("recordedEvents", Json::array(events)))
  obj(fields)
}

///|
pub fn decode_append_result(
  value : Json,
  blobs : BlobTable,
) -> @eventing.AppendResult raise WireDecodeError {
  let map = expect_object(value, context="AppendResult")
  let stream_id = decode_stream_id(require_field(map, "streamId"))
  let next_expected_version : @eventing.StreamVersion? = match
    map.get("nextExpectedVersion") {
    Some(v) => Some(decode_stream_version(v))
    None => None
  }
  let last_global_position : @eventing.GlobalPosition? = match
    map.get("lastGlobalPosition") {
    Some(v) => Some(decode_global_position(v))
    None => None
  }
  let raw_events = expect_array(
    require_field(map, "recordedEvents"),
    field="recordedEvents",
  )
  let decoded : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  for item in raw_events {
    decoded.push(decode_stored_event(item, blobs))
  }
  @eventing.AppendResult(
    stream_id~,
    next_expected_version~,
    last_global_position~,
    recorded_events=ReadOnlyArray::from_array(decoded),
  )
}

///|
pub fn encode_read_stream_options(
  options : @eventing.ReadStreamOptions,
) -> Json {
  let fields : Array[(String, Json)] = [
    ("direction", encode_read_direction(options.direction())),
  ]
  if options.from_version() is Some(v) {
    fields.push(("fromVersion", encode_int64(v.to_int64())))
  }
  if options.batch_size() is Some(bs) {
    fields.push(("batchSize", encode_int32(bs.to_int())))
  }
  obj(fields)
}

///|
pub fn decode_read_stream_options(
  value : Json,
) -> @eventing.ReadStreamOptions raise WireDecodeError {
  let map = expect_object(value, context="ReadStreamOptions")
  let from_version : @eventing.StreamVersion? = match map.get("fromVersion") {
    Some(v) => Some(decode_stream_version(v))
    None => None
  }
  let direction : @eventing.ReadDirection? = match map.get("direction") {
    Some(v) => Some(decode_read_direction(v))
    None => None
  }
  let batch_size : @eventing.BatchSize? = match map.get("batchSize") {
    Some(v) => Some(decode_batch_size(v))
    None => None
  }
  @eventing.ReadStreamOptions(from_version?, direction?, batch_size?)
}

///|
pub fn encode_read_all_options(options : @eventing.ReadAllOptions) -> Json {
  let fields : Array[(String, Json)] = []
  if options.after_position() is Some(pos) {
    fields.push(("afterPosition", encode_int64(pos.to_int64())))
  }
  if options.stream_type() is Some(st) {
    fields.push(("streamType", Json::string(st.as_string())))
  }
  if options.batch_size() is Some(bs) {
    fields.push(("batchSize", encode_int32(bs.to_int())))
  }
  obj(fields)
}

///|
pub fn decode_read_all_options(
  value : Json,
) -> @eventing.ReadAllOptions raise WireDecodeError {
  let map = expect_object(value, context="ReadAllOptions")
  let after_position : @eventing.GlobalPosition? = match
    map.get("afterPosition") {
    Some(v) => Some(decode_global_position(v))
    None => None
  }
  let stream_type : @eventing.StreamType? = match map.get("streamType") {
    Some(v) => Some(decode_stream_type(v))
    None => None
  }
  let batch_size : @eventing.BatchSize? = match map.get("batchSize") {
    Some(v) => Some(decode_batch_size(v))
    None => None
  }
  @eventing.ReadAllOptions(after_position?, stream_type?, batch_size?)
}

///|
pub fn encode_snapshot(
  snapshot : @eventing.Snapshot,
  blobs : BlobTable,
) -> Json {
  obj([
    ("streamId", Json::string(snapshot.stream_id().as_string())),
    ("streamVersion", encode_int64(snapshot.stream_version().to_int64())),
    ("schemaVersion", encode_int32(snapshot.schema_version().to_int())),
    ("payload", encode_payload(snapshot.payload(), blobs)),
    ("recordedAt", encode_int64(snapshot.recorded_at().epoch_millis())),
  ])
}

///|
pub fn decode_snapshot(
  value : Json,
  blobs : BlobTable,
) -> @eventing.Snapshot raise WireDecodeError {
  let map = expect_object(value, context="Snapshot")
  let stream_id = decode_stream_id(require_field(map, "streamId"))
  let stream_version = decode_stream_version(
    require_field(map, "streamVersion"),
  )
  let schema_version : @eventing.SchemaVersion? = match
    map.get("schemaVersion") {
    Some(v) => Some(decode_schema_version(v))
    None => None
  }
  let payload = decode_payload(require_field(map, "payload"), blobs)
  let recorded_at = decode_timestamp(require_field(map, "recordedAt"))
  @eventing.Snapshot(
    stream_id~,
    stream_version~,
    schema_version?,
    payload~,
    recorded_at~,
  )
}

///|
pub fn encode_event_store_error(err : @eventing.EventStoreError) -> Json {
  match err {
    ConcurrencyConflict(stream_id~, expected~, actual~) => {
      let fields : Array[(String, Json)] = [
        ("streamId", Json::string(stream_id.as_string())),
        ("expected", encode_expected_version(expected)),
      ]
      if actual is Some(v) {
        fields.push(("actual", encode_int64(v.to_int64())))
      }
      tag_value("concurrencyConflict", obj(fields))
    }
    DuplicateEventId(stream_id~, event_id~) =>
      tag_value(
        "duplicateEventId",
        obj([
          ("streamId", Json::string(stream_id.as_string())),
          ("eventId", Json::string(event_id.as_string())),
        ]),
      )
    CodecError(codec_err) =>
      tag_value("codecError", encode_codec_error(codec_err))
    InvalidStream(stream_id~, reason~) =>
      tag_value(
        "invalidStream",
        obj([
          ("streamId", Json::string(stream_id.as_string())),
          ("reason", Json::string(reason)),
        ]),
      )
    StorageError(reason~) =>
      tag_value("storageError", obj([("reason", Json::string(reason))]))
  }
}

///|
pub fn decode_event_store_error(
  value : Json,
) -> @eventing.EventStoreError raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="EventStoreError")
  match tag {
    "concurrencyConflict" => {
      let map = expect_object(
        payload,
        context="EventStoreError.concurrencyConflict",
      )
      let stream_id = decode_stream_id(require_field(map, "streamId"))
      let expected = decode_expected_version(require_field(map, "expected"))
      let actual : @eventing.StreamVersion? = match map.get("actual") {
        Some(v) => Some(decode_stream_version(v))
        None => None
      }
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected~,
        actual~,
      )
    }
    "duplicateEventId" => {
      let map = expect_object(
        payload,
        context="EventStoreError.duplicateEventId",
      )
      let stream_id = decode_stream_id(require_field(map, "streamId"))
      let event_id = decode_event_id(require_field(map, "eventId"))
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~)
    }
    "codecError" =>
      @eventing.EventStoreError::CodecError(decode_codec_error(payload))
    "invalidStream" => {
      let map = expect_object(payload, context="EventStoreError.invalidStream")
      let stream_id = decode_stream_id(require_field(map, "streamId"))
      let reason = expect_string(require_field(map, "reason"), field="reason")
      @eventing.EventStoreError::InvalidStream(stream_id~, reason~)
    }
    "storageError" => {
      let map = expect_object(payload, context="EventStoreError.storageError")
      let reason = expect_string(require_field(map, "reason"), field="reason")
      @eventing.EventStoreError::StorageError(reason~)
    }
    _ => raise WireDecodeError::InvalidVariant(context="EventStoreError", tag~)
  }
}

///|
pub fn encode_snapshot_policy(policy : @eventing.SnapshotPolicy) -> Json {
  match policy.interval() {
    None => tag_unit("never")
    Some(1) => tag_unit("always")
    Some(n) => tag_value("every", obj([("interval", encode_int32(n))]))
  }
}

///|
pub fn decode_snapshot_policy(
  value : Json,
) -> @eventing.SnapshotPolicy raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="SnapshotPolicy")
  match tag {
    "never" => {
      expect_unit_payload(payload, context="SnapshotPolicy.never")
      @eventing.SnapshotPolicy::never()
    }
    "always" => {
      expect_unit_payload(payload, context="SnapshotPolicy.always")
      @eventing.SnapshotPolicy::always()
    }
    "every" => {
      let map = expect_object(payload, context="SnapshotPolicy.every")
      let interval = expect_int32(
        require_field(map, "interval"),
        field="interval",
      )
      @eventing.SnapshotPolicy::every(interval) catch {
        err =>
          raise WireDecodeError::InvalidDomainValue(
            field="interval",
            reason=Debug::to_repr(err).to_string(),
          )
      }
    }
    _ => raise WireDecodeError::InvalidVariant(context="SnapshotPolicy", tag~)
  }
}
