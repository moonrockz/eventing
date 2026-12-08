///|
/// Highest JSONL record envelope schema version supported by this codec.
pub let current_record_version : Int32 = 1

///|
/// Typed format failure raised while encoding or decoding JSONL records, manifests, checkpoints,
/// or snapshots.
#derive(Eq, Debug)
pub(all) suberror JsonlFormatError {
  /// Raw bytes could not be decoded as valid UTF-8 text.
  InvalidUtf8(reason~ : String)
  /// Line or document text is not valid RFC 8259 JSON.
  InvalidJson(reason~ : String)
  /// A JSON value was expected to be a JSON object.
  ExpectedObject(context~ : String)
  /// A required JSON object field is missing.
  MissingField(field~ : String)
  /// A JSON field failed type or domain-constructor parsing.
  InvalidField(field~ : String, reason~ : String)
  /// A record carries an unsupported envelope version `v`.
  UnsupportedRecordVersion(found~ : Int32, max_supported~ : Int32)
  /// An externally tagged `payload` union object was empty, ambiguous, or malformed.
  InvalidPayloadUnion(reason~ : String)
  /// A multi-event `batch` framing object violated `0 <= index < size` with `size >= 2`.
  InvalidBatchFraming(reason~ : String)
}

///|
/// Validated position of an event within a multi-event atomic batch (`size >= 2`, `0 <= index < size`).
#derive(Eq, Compare, Hash, Debug)
pub struct BatchPosition {
  priv index : Int32
  priv size : Int32
}

///|
/// Construct a validated `BatchPosition`, requiring `size >= 2` and `0 <= index < size`.
pub fn BatchPosition::BatchPosition(
  index~ : Int32,
  size~ : Int32,
) -> BatchPosition raise JsonlFormatError {
  if size < 2 {
    raise JsonlFormatError::InvalidBatchFraming(
      reason="batch size must be >= 2 (got \{size})",
    )
  }
  if index < 0 || index >= size {
    raise JsonlFormatError::InvalidBatchFraming(
      reason="batch index \{index} out of range 0..<\{size}",
    )
  }
  BatchPosition::{ index, size, }
}

///|
/// Return the zero-based index of this event within its atomic batch.
pub fn BatchPosition::index(self : BatchPosition) -> Int32 {
  self.index
}

///|
/// Return the total number of events in this atomic batch (`>= 2`).
pub fn BatchPosition::size(self : BatchPosition) -> Int32 {
  self.size
}

///|
/// A decoded JSONL event line pairing the validated domain `StoredEvent[Payload]` with its
/// optional multi-event `BatchPosition`.
#derive(Eq, Debug)
pub struct DecodedEventLine {
  priv event : @eventing.StoredEvent[@eventing.Payload]
  priv batch : BatchPosition?
}

///|
/// Return the decoded `StoredEvent[Payload]`.
pub fn DecodedEventLine::event(
  self : DecodedEventLine,
) -> @eventing.StoredEvent[@eventing.Payload] {
  self.event.map_data(p => p.clone())
}

///|
/// Return the optional multi-event `BatchPosition` (`None` for single-event batches).
pub fn DecodedEventLine::batch(self : DecodedEventLine) -> BatchPosition? {
  self.batch
}

///|
/// Persisted store manifest (`manifest.json`) guarding format version and directory layout.
#derive(Eq, Debug)
pub struct StoreManifest {
  priv format_version : Int32
  priv layout : JsonlLayout
}

///|
/// Construct a `StoreManifest` with a validated positive `format_version` and `layout`.
pub fn StoreManifest::StoreManifest(
  layout~ : JsonlLayout,
  format_version~ : Int32 = current_format_version,
) -> StoreManifest raise JsonlFormatError {
  if format_version <= 0 {
    raise JsonlFormatError::InvalidField(
      field="format_version",
      reason="must be >= 1 (got \{format_version})",
    )
  }
  StoreManifest::{ format_version, layout, }
}

///|
/// Return the manifest format version.
pub fn StoreManifest::format_version(self : StoreManifest) -> Int32 {
  self.format_version
}

///|
/// Return the manifest storage layout.
pub fn StoreManifest::layout(self : StoreManifest) -> JsonlLayout {
  self.layout
}

///|
/// Persisted checkpoint document stored under `checkpoints/<SafeFileStem>.json`.
#derive(Eq, Debug)
pub struct CheckpointRecord {
  priv projection_name : @eventing.ProjectionName
  priv global_position : @eventing.GlobalPosition
  priv updated_at : @eventing.Timestamp
}

///|
/// Construct an immutable `CheckpointRecord`.
pub fn CheckpointRecord::CheckpointRecord(
  projection_name~ : @eventing.ProjectionName,
  global_position~ : @eventing.GlobalPosition,
  updated_at~ : @eventing.Timestamp,
) -> CheckpointRecord {
  CheckpointRecord::{ projection_name, global_position, updated_at, }
}

///|
/// Return the `ProjectionName` of this checkpoint record.
pub fn CheckpointRecord::projection_name(
  self : CheckpointRecord,
) -> @eventing.ProjectionName {
  self.projection_name
}

///|
/// Return the committed `GlobalPosition` of this checkpoint record.
pub fn CheckpointRecord::global_position(
  self : CheckpointRecord,
) -> @eventing.GlobalPosition {
  self.global_position
}

///|
/// Return the recorded update `Timestamp` of this checkpoint record.
pub fn CheckpointRecord::updated_at(
  self : CheckpointRecord,
) -> @eventing.Timestamp {
  self.updated_at
}

///|
/// Encode a signed 64-bit integer as an exact JSON integer token preserving full 64-bit precision.
fn json_int64(value : Int64) -> @json.Json {
  @json.Json::number(value.to_double(), repr=value.to_string())
}

///|
/// Encode a signed 32-bit integer as an exact JSON integer token.
fn json_int32(value : Int32) -> @json.Json {
  @json.Json::number(value.to_double(), repr=value.to_string())
}

///|
/// Encode an `@eventing.Payload` as an externally tagged JSON union:
/// - `Payload::Json(v)` -> `{"json": v}`
/// - `Payload::Binary(bytes, content_type~)` -> `{"binary": {"content_type": ..., "data_base64": ...}}`
fn encode_payload_json(payload : @eventing.Payload) -> @json.Json {
  match payload {
    @eventing.Payload::Json(value) => {
      let outer : Map[String, @json.Json] = Map([])
      outer["json"] = value
      @json.Json::object(outer)
    }
    @eventing.Payload::Binary(bytes, content_type~) => {
      let inner : Map[String, @json.Json] = Map([])
      inner["content_type"] = @json.Json::string(content_type.as_string())
      inner["data_base64"] = @json.Json::string(@base64.encode(bytes))
      let outer : Map[String, @json.Json] = Map([])
      outer["binary"] = @json.Json::object(inner)
      @json.Json::object(outer)
    }
  }
}

///|
/// Decode an externally tagged `payload` JSON union back into `@eventing.Payload`.
///
/// Rejects empty objects, unknown variant keys, and objects containing more than one key.
fn decode_payload_json(
  value : @json.Json,
) -> @eventing.Payload raise JsonlFormatError {
  let obj = match value {
    Object(map) => map
    _ =>
      raise JsonlFormatError::InvalidPayloadUnion(reason="expected JSON object")
  }
  if obj.length() != 1 {
    raise JsonlFormatError::InvalidPayloadUnion(
      reason="externally tagged payload must have exactly 1 variant key (got \{obj.length()})",
    )
  }
  if obj.get("json") is Some(inner) {
    return @eventing.Payload::Json(inner)
  }
  if obj.get("binary") is Some(bin_val) {
    let bin_obj = match bin_val {
      Object(map) => map
      _ =>
        raise JsonlFormatError::InvalidPayloadUnion(
          reason="binary payload variant must be a JSON object",
        )
    }
    let ct_raw = require_string_field(bin_obj, "content_type")
    let b64_raw = require_string_field(bin_obj, "data_base64")
    if bin_obj.length() != 2 {
      raise JsonlFormatError::InvalidPayloadUnion(
        reason="binary payload object contains unexpected extra fields",
      )
    }
    let content_type = @eventing.ContentType(ct_raw) catch {
      err =>
        raise JsonlFormatError::InvalidField(
          field="payload.binary.content_type",
          reason=@debug.to_string(err),
        )
    }
    let bytes = @base64.decode(b64_raw) catch {
      err =>
        raise JsonlFormatError::InvalidField(
          field="payload.binary.data_base64",
          reason=@debug.to_string(err),
        )
    }
    return @eventing.Payload::Binary(bytes, content_type~)
  }
  raise JsonlFormatError::InvalidPayloadUnion(
    reason="unknown payload variant key; expected \"json\" or \"binary\"",
  )
}

///|
fn is_exact_integer_repr(repr : String) -> Bool {
  if repr.is_empty() {
    return false
  }
  for i in 0..<repr.length() {
    let ch = repr[i].to_int()
    if i == 0 && ch == '-'.to_int() {
      if repr.length() == 1 {
        return false
      }
      continue
    }
    if ch < '0'.to_int() || ch > '9'.to_int() {
      return false
    }
  }
  true
}

///|
fn parse_json_int64(
  value : @json.Json,
  field : String,
) -> Int64 raise JsonlFormatError {
  match value {
    Number(_, repr=Some(raw)) => {
      if !is_exact_integer_repr(raw) {
        raise JsonlFormatError::InvalidField(
          field~,
          reason="expected exact integer token (got '\{raw}')",
        )
      }
      @string.parse_int64(raw) catch {
        err =>
          raise JsonlFormatError::InvalidField(
            field~,
            reason="invalid 64-bit integer '\{raw}': \{err}",
          )
      }
    }
    Number(d, repr=None) => {
      if d.is_nan() || d.is_inf() || d.trunc() != d {
        raise JsonlFormatError::InvalidField(
          field~,
          reason="expected integer number",
        )
      }
      d.to_int64()
    }
    _ =>
      raise JsonlFormatError::InvalidField(
        field~,
        reason="expected JSON integer",
      )
  }
}

///|
fn parse_json_int32(
  value : @json.Json,
  field : String,
) -> Int32 raise JsonlFormatError {
  match value {
    Number(_, repr=Some(raw)) => {
      if !is_exact_integer_repr(raw) {
        raise JsonlFormatError::InvalidField(
          field~,
          reason="expected exact integer token (got '\{raw}')",
        )
      }
      @string.parse_int(raw) catch {
        err =>
          raise JsonlFormatError::InvalidField(
            field~,
            reason="invalid 32-bit integer '\{raw}': \{err}",
          )
      }
    }
    Number(d, repr=None) => {
      if d.is_nan() || d.is_inf() || d.trunc() != d {
        raise JsonlFormatError::InvalidField(
          field~,
          reason="expected integer number",
        )
      }
      d.to_int()
    }
    _ =>
      raise JsonlFormatError::InvalidField(
        field~,
        reason="expected JSON integer",
      )
  }
}

///|
fn require_field(
  obj : Map[String, @json.Json],
  field : String,
) -> @json.Json raise JsonlFormatError {
  match obj.get(field) {
    Some(v) => v
    None => raise JsonlFormatError::MissingField(field~)
  }
}

///|
fn require_string_field(
  obj : Map[String, @json.Json],
  field : String,
) -> String raise JsonlFormatError {
  match require_field(obj, field) {
    String(text) => text
    _ =>
      raise JsonlFormatError::InvalidField(
        field~,
        reason="expected JSON string",
      )
  }
}

///|
fn optional_string_field(
  obj : Map[String, @json.Json],
  field : String,
) -> String? raise JsonlFormatError {
  match obj.get(field) {
    None | Some(Null) => None
    Some(String(text)) => Some(text)
    Some(_) =>
      raise JsonlFormatError::InvalidField(
        field~,
        reason="expected JSON string or null",
      )
  }
}

///|
fn parse_json_object(
  text : StringView,
  context : String,
) -> Map[String, @json.Json] raise JsonlFormatError {
  let parsed = @json.parse(text, preserve_number_repr=true) catch {
    err => raise JsonlFormatError::InvalidJson(reason=err.to_string())
  }
  match parsed {
    Object(map) => map
    _ => raise JsonlFormatError::ExpectedObject(context~)
  }
}

///|
fn encode_metadata_opt(metadata : @eventing.EventMetadata) -> @json.Json? {
  let obj : Map[String, @json.Json] = Map([])
  if metadata.correlation_id() is Some(cid) {
    obj["correlation_id"] = @json.Json::string(cid.as_string())
  }
  if metadata.causation_id() is Some(cid) {
    obj["causation_id"] = @json.Json::string(cid.as_string())
  }
  let entries = metadata.entries()
  if !entries.is_empty() {
    let custom_obj : Map[String, @json.Json] = Map([])
    for entry in entries {
      let (k, v) = entry
      custom_obj[k] = @json.Json::string(v)
    }
    obj["custom"] = @json.Json::object(custom_obj)
  }
  if obj.is_empty() {
    None
  } else {
    Some(@json.Json::object(obj))
  }
}

///|
fn decode_metadata_opt(
  obj : Map[String, @json.Json],
) -> @eventing.EventMetadata raise JsonlFormatError {
  match obj.get("metadata") {
    None | Some(Null) => @eventing.EventMetadata::empty()
    Some(Object(meta_obj)) => {
      let correlation_id : @eventing.CorrelationId? = match
        optional_string_field(meta_obj, "correlation_id") {
        Some(text) =>
          Some(
            @eventing.CorrelationId(text) catch {
              err =>
                raise JsonlFormatError::InvalidField(
                  field="metadata.correlation_id",
                  reason=@debug.to_string(err),
                )
            },
          )
        None => None
      }
      let causation_id : @eventing.CausationId? = match
        optional_string_field(meta_obj, "causation_id") {
        Some(text) =>
          Some(
            @eventing.CausationId(text) catch {
              err =>
                raise JsonlFormatError::InvalidField(
                  field="metadata.causation_id",
                  reason=@debug.to_string(err),
                )
            },
          )
        None => None
      }
      let custom : Map[String, String] = Map([])
      match meta_obj.get("custom") {
        None | Some(Null) => ()
        Some(Object(custom_obj)) =>
          for k, v in custom_obj {
            match v {
              String(text) => custom[k] = text
              _ =>
                raise JsonlFormatError::InvalidField(
                  field="metadata.custom",
                  reason="expected string value for key '\{k}'",
                )
            }
          }
        Some(_) =>
          raise JsonlFormatError::InvalidField(
            field="metadata.custom",
            reason="expected JSON object",
          )
      }
      @eventing.EventMetadata(correlation_id?, causation_id?, custom~)
    }
    Some(_) =>
      raise JsonlFormatError::InvalidField(
        field="metadata",
        reason="expected JSON object",
      )
  }
}

///|
fn check_record_version(
  obj : Map[String, @json.Json],
) -> Unit raise JsonlFormatError {
  let v = parse_json_int32(require_field(obj, "v"), "v")
  if v <= 0 || v > current_record_version {
    raise JsonlFormatError::UnsupportedRecordVersion(
      found=v,
      max_supported=current_record_version,
    )
  }
}

///|
/// Encode a persisted `StoredEvent[Payload]` as a single-line JSON string (without trailing `\n`).
///
/// Omits empty optional fields (`stream_type`, `metadata`, `batch`). Uses externally tagged
/// `payload` unions and exact 64-bit integer tokens.
pub fn encode_event_line(
  event : @eventing.StoredEvent[@eventing.Payload],
  batch? : BatchPosition,
) -> String {
  let obj : Map[String, @json.Json] = Map([])
  obj["v"] = json_int32(current_record_version)
  obj["global_position"] = json_int64(event.global_position().to_int64())
  obj["stream_id"] = @json.Json::string(event.stream_id().as_string())
  if event.stream_type() is Some(st) {
    obj["stream_type"] = @json.Json::string(st.as_string())
  }
  obj["stream_version"] = json_int64(event.stream_version().to_int64())
  obj["event_id"] = @json.Json::string(event.event_id().as_string())
  obj["event_type"] = @json.Json::string(event.event_type().as_string())
  obj["schema_version"] = json_int32(event.schema_version().to_int())
  obj["recorded_at"] = json_int64(event.recorded_at().epoch_millis())
  if encode_metadata_opt(event.metadata()) is Some(meta_json) {
    obj["metadata"] = meta_json
  }
  if batch is Some(bp) {
    let b_obj : Map[String, @json.Json] = Map([])
    b_obj["index"] = json_int32(bp.index())
    b_obj["size"] = json_int32(bp.size())
    obj["batch"] = @json.Json::object(b_obj)
  }
  obj["payload"] = encode_payload_json(event.data())
  @json.Json::object(obj).stringify()
}

///|
/// Encode a non-empty batch of committed `StoredEvent[Payload]` records into a single contiguous
/// UTF-8 byte buffer with `\n`-terminated lines and grouped `"batch"` framing when `events.length() > 1`.
pub fn encode_event_batch(
  events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
) -> Bytes {
  let len = events.length()
  if len == 0 {
    return b""
  }
  let buf = Buffer()
  for i in 0..<len {
    let batch : BatchPosition? = if len > 1 {
      Some(BatchPosition::{ index: i, size: len, })
    } else {
      None
    }
    let line = encode_event_line(events[i], batch?)
    buf.write_bytesview(@utf8.encode(line))
    buf.write_byte(b'\n')
  }
  buf.to_bytes()
}

///|
/// Decode a single JSONL event line (without trailing `\n`) into a validated `DecodedEventLine`.
pub fn decode_event_line(
  line : StringView,
) -> DecodedEventLine raise JsonlFormatError {
  let obj = parse_json_object(line, "event line")
  check_record_version(obj)
  let raw_gp = parse_json_int64(
    require_field(obj, "global_position"),
    "global_position",
  )
  let global_position = @eventing.GlobalPosition(raw_gp) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="global_position",
        reason=@debug.to_string(err),
      )
  }
  let stream_id = @eventing.StreamId(require_string_field(obj, "stream_id")) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="stream_id",
        reason=@debug.to_string(err),
      )
  }
  let stream_type : @eventing.StreamType? = match
    optional_string_field(obj, "stream_type") {
    Some(text) =>
      Some(
        @eventing.StreamType(text) catch {
          err =>
            raise JsonlFormatError::InvalidField(
              field="stream_type",
              reason=@debug.to_string(err),
            )
        },
      )
    None => None
  }
  let raw_sv = parse_json_int64(
    require_field(obj, "stream_version"),
    "stream_version",
  )
  let stream_version = @eventing.StreamVersion(raw_sv) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="stream_version",
        reason=@debug.to_string(err),
      )
  }
  let event_id = @eventing.EventId(require_string_field(obj, "event_id")) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="event_id",
        reason=@debug.to_string(err),
      )
  }
  let event_type = @eventing.EventType(require_string_field(obj, "event_type")) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="event_type",
        reason=@debug.to_string(err),
      )
  }
  let raw_schema = parse_json_int32(
    require_field(obj, "schema_version"),
    "schema_version",
  )
  let schema_version = @eventing.SchemaVersion(raw_schema) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="schema_version",
        reason=@debug.to_string(err),
      )
  }
  let raw_ts = parse_json_int64(
    require_field(obj, "recorded_at"),
    "recorded_at",
  )
  let recorded_at = @eventing.Timestamp(raw_ts) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="recorded_at",
        reason=@debug.to_string(err),
      )
  }
  let metadata = decode_metadata_opt(obj)
  let batch : BatchPosition? = match obj.get("batch") {
    None | Some(Null) => None
    Some(Object(b_obj)) => {
      let idx = parse_json_int32(require_field(b_obj, "index"), "batch.index")
      let sz = parse_json_int32(require_field(b_obj, "size"), "batch.size")
      Some(BatchPosition(index=idx, size=sz))
    }
    Some(_) =>
      raise JsonlFormatError::InvalidBatchFraming(
        reason="batch field must be a JSON object",
      )
  }
  let data = decode_payload_json(require_field(obj, "payload"))
  let event = @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_type?,
    stream_version~,
    global_position~,
    event_type~,
    schema_version~,
    recorded_at~,
    metadata~,
    data~,
  )
  DecodedEventLine::{ event, batch, }
}

///|
/// Encode a `StoreManifest` as JSON text for `manifest.json`.
pub fn encode_manifest(manifest : StoreManifest) -> String {
  let obj : Map[String, @json.Json] = Map([])
  obj["format_version"] = json_int32(manifest.format_version())
  obj["layout"] = @json.Json::string(manifest.layout().as_string())
  @json.Json::object(obj).stringify()
}

///|
/// Decode `manifest.json` text into a `StoreManifest`.
pub fn decode_manifest(
  text : StringView,
) -> StoreManifest raise JsonlFormatError {
  let obj = parse_json_object(text, "manifest")
  let format_version = parse_json_int32(
    require_field(obj, "format_version"),
    "format_version",
  )
  let layout_raw = require_string_field(obj, "layout")
  let layout = match JsonlLayout::parse(layout_raw) {
    Some(parsed) => parsed
    None =>
      raise JsonlFormatError::InvalidField(
        field="layout",
        reason="unknown layout '\{layout_raw}'",
      )
  }
  StoreManifest(layout~, format_version~)
}

///|
/// Encode a `CheckpointRecord` as JSON text for `checkpoints/<SafeFileStem>.json`.
pub fn encode_checkpoint(record : CheckpointRecord) -> String {
  let obj : Map[String, @json.Json] = Map([])
  obj["v"] = json_int32(current_record_version)
  obj["projection_name"] = @json.Json::string(
    record.projection_name().as_string(),
  )
  obj["global_position"] = json_int64(record.global_position().to_int64())
  obj["updated_at"] = json_int64(record.updated_at().epoch_millis())
  @json.Json::object(obj).stringify()
}

///|
/// Decode checkpoint JSON text into a validated `CheckpointRecord`.
pub fn decode_checkpoint(
  text : StringView,
) -> CheckpointRecord raise JsonlFormatError {
  let obj = parse_json_object(text, "checkpoint")
  check_record_version(obj)
  let projection_name = @eventing.ProjectionName(
    require_string_field(obj, "projection_name"),
  ) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="projection_name",
        reason=@debug.to_string(err),
      )
  }
  let raw_gp = parse_json_int64(
    require_field(obj, "global_position"),
    "global_position",
  )
  let global_position = @eventing.GlobalPosition(raw_gp) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="global_position",
        reason=@debug.to_string(err),
      )
  }
  let raw_ts = parse_json_int64(require_field(obj, "updated_at"), "updated_at")
  let updated_at = @eventing.Timestamp(raw_ts) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="updated_at",
        reason=@debug.to_string(err),
      )
  }
  CheckpointRecord(projection_name~, global_position~, updated_at~)
}

///|
/// Encode a validated `@eventing.Snapshot` as JSON text using an externally tagged `payload` union.
pub fn encode_snapshot(snapshot : @eventing.Snapshot) -> String {
  let obj : Map[String, @json.Json] = Map([])
  obj["v"] = json_int32(current_record_version)
  obj["stream_id"] = @json.Json::string(snapshot.stream_id().as_string())
  obj["stream_version"] = json_int64(snapshot.stream_version().to_int64())
  obj["schema_version"] = json_int32(snapshot.schema_version().to_int())
  obj["recorded_at"] = json_int64(snapshot.recorded_at().epoch_millis())
  obj["payload"] = encode_payload_json(snapshot.payload())
  @json.Json::object(obj).stringify()
}

///|
/// Decode snapshot JSON text into a validated `@eventing.Snapshot`.
pub fn decode_snapshot(
  text : StringView,
) -> @eventing.Snapshot raise JsonlFormatError {
  let obj = parse_json_object(text, "snapshot")
  check_record_version(obj)
  let stream_id = @eventing.StreamId(require_string_field(obj, "stream_id")) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="stream_id",
        reason=@debug.to_string(err),
      )
  }
  let raw_sv = parse_json_int64(
    require_field(obj, "stream_version"),
    "stream_version",
  )
  let stream_version = @eventing.StreamVersion(raw_sv) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="stream_version",
        reason=@debug.to_string(err),
      )
  }
  let raw_schema = parse_json_int32(
    require_field(obj, "schema_version"),
    "schema_version",
  )
  let schema_version = @eventing.SchemaVersion(raw_schema) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="schema_version",
        reason=@debug.to_string(err),
      )
  }
  let raw_ts = parse_json_int64(
    require_field(obj, "recorded_at"),
    "recorded_at",
  )
  let recorded_at = @eventing.Timestamp(raw_ts) catch {
    err =>
      raise JsonlFormatError::InvalidField(
        field="recorded_at",
        reason=@debug.to_string(err),
      )
  }
  let payload = decode_payload_json(require_field(obj, "payload"))
  @eventing.Snapshot(
    stream_id~,
    stream_version~,
    schema_version~,
    payload~,
    recorded_at~,
  )
}
