///|
/// Externally tagged payload DTO persisted in IndexedDB event and snapshot records.
/// JSON payloads are serialized as strings to preserve exact JSON numbers beyond `2^53 - 1`,
/// while binary payloads carry native `Bytes` (`Uint8Array` in IndexedDB structured clone).
#derive(Eq, Debug)
pub(all) enum IdbPayloadDto {
  Json(String)
  Binary(content_type~ : String, bytes~ : Bytes)
}

///|
/// Converts a domain `Payload` into an `IdbPayloadDto`.
pub fn IdbPayloadDto::from_payload(
  payload : @eventing.Payload,
) -> IdbPayloadDto {
  match payload {
    @eventing.Payload::Json(value) => Json(value.stringify())
    @eventing.Payload::Binary(bytes, content_type~) =>
      Binary(content_type=content_type.as_string(), bytes=clone_bytes(bytes))
  }
}

///|
/// Converts an `IdbPayloadDto` back into a validated domain `Payload`.
pub fn IdbPayloadDto::to_payload(
  self : IdbPayloadDto,
) -> @eventing.Payload raise IndexedDbCodecError {
  match self {
    Json(raw) => {
      let parsed = @json.parse(raw) catch {
        err => raise InvalidRecord(reason="invalid JSON payload: \{err}")
      }
      @eventing.Payload::Json(parsed)
    }
    Binary(content_type~, bytes~) => {
      let ct = @eventing.ContentType(content_type) catch {
        err =>
          raise InvalidRecord(
            reason="invalid content_type: \{@debug.to_string(err)}",
          )
      }
      @eventing.Payload::Binary(clone_bytes(bytes), content_type=ct)
    }
  }
}

///|
/// Returns an isolated defensive copy of `bytes`.
pub fn clone_bytes(bytes : Bytes) -> Bytes {
  let out = FixedArray::make(bytes.length(), b'\x00')
  for i in 0..<bytes.length() {
    out[i] = bytes[i]
  }
  Bytes::from_array(out)
}

///|
/// Serializable metadata DTO persisted inside an IndexedDB event record.
#derive(Eq, Debug)
pub(all) struct IdbMetadataDto {
  correlation_id : String?
  causation_id : String?
  custom : ReadOnlyArray[(String, String)]
}

///|
/// Converts domain `EventMetadata` into an `IdbMetadataDto`.
pub fn IdbMetadataDto::from_metadata(
  meta : @eventing.EventMetadata,
) -> IdbMetadataDto {
  {
    correlation_id: meta.correlation_id().map(c => c.as_string()),
    causation_id: meta.causation_id().map(c => c.as_string()),
    custom: meta.entries(),
  }
}

///|
/// Converts an `IdbMetadataDto` back into validated domain `EventMetadata`.
pub fn IdbMetadataDto::to_metadata(
  self : IdbMetadataDto,
) -> @eventing.EventMetadata raise IndexedDbCodecError {
  let corr : @eventing.CorrelationId? = match self.correlation_id {
    Some(s) =>
      Some(
        @eventing.CorrelationId(s) catch {
          err =>
            raise InvalidRecord(
              reason="invalid correlation_id: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let caus : @eventing.CausationId? = match self.causation_id {
    Some(s) =>
      Some(
        @eventing.CausationId(s) catch {
          err =>
            raise InvalidRecord(
              reason="invalid causation_id: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let custom : Map[String, String] = Map([])
  for entry in self.custom {
    custom[entry.0] = entry.1
  }
  match (corr, caus) {
    (Some(correlation_id), Some(causation_id)) =>
      @eventing.EventMetadata(correlation_id~, causation_id~, custom~)
    (Some(correlation_id), None) =>
      @eventing.EventMetadata(correlation_id~, custom~)
    (None, Some(causation_id)) =>
      @eventing.EventMetadata(causation_id~, custom~)
    (None, None) => @eventing.EventMetadata(custom~)
  }
}

///|
/// Persisted IndexedDB event record DTO stored in `eventing_events`.
/// All 64-bit integer coordinates are carried as decimal strings alongside their 8-byte binary keys.
#derive(Eq, Debug)
pub(all) struct IdbEventRecord {
  global_pos_key : Bytes
  global_position : String
  stream_id : String
  stream_type : String?
  stream_version_key : Bytes
  stream_version : String
  event_id : String
  event_type : String
  schema_version : Int32
  recorded_at : String
  metadata : IdbMetadataDto
  payload : IdbPayloadDto
}

///|
/// Constructs an `IdbEventRecord` from a committed `StoredEvent[Payload]`.
pub fn IdbEventRecord::from_stored_event(
  event : @eventing.StoredEvent[@eventing.Payload],
) -> IdbEventRecord {
  {
    global_pos_key: global_position_key(event.global_position()),
    global_position: event.global_position().to_int64().to_string(),
    stream_id: event.stream_id().as_string(),
    stream_type: event.stream_type().map(st => st.as_string()),
    stream_version_key: stream_version_key(event.stream_version()),
    stream_version: event.stream_version().to_int64().to_string(),
    event_id: event.event_id().as_string(),
    event_type: event.event_type().as_string(),
    schema_version: event.schema_version().to_int(),
    recorded_at: event.recorded_at().epoch_millis().to_string(),
    metadata: IdbMetadataDto::from_metadata(event.metadata()),
    payload: IdbPayloadDto::from_payload(event.data()),
  }
}

///|
fn parse_int64_field(
  field : String,
  text : String,
) -> Int64 raise IndexedDbCodecError {
  @string.parse_int64(text) catch {
    err => raise InvalidRecord(reason="invalid \{field} `\{text}`: \{err}")
  }
}

///|
/// Converts an `IdbEventRecord` back into a validated `StoredEvent[Payload]`.
pub fn IdbEventRecord::to_stored_event(
  self : IdbEventRecord,
) -> @eventing.StoredEvent[@eventing.Payload] raise IndexedDbCodecError {
  let gp_raw = parse_int64_field("global_position", self.global_position)
  let global_position = @eventing.GlobalPosition(gp_raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid global_position: \{@debug.to_string(err)}",
      )
  }
  let sv_raw = parse_int64_field("stream_version", self.stream_version)
  let stream_version = @eventing.StreamVersion(sv_raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid stream_version: \{@debug.to_string(err)}",
      )
  }
  let stream_id = @eventing.StreamId(self.stream_id) catch {
    err =>
      raise InvalidRecord(reason="invalid stream_id: \{@debug.to_string(err)}")
  }
  let stream_type : @eventing.StreamType? = match self.stream_type {
    Some(st) =>
      Some(
        @eventing.StreamType(st) catch {
          err =>
            raise InvalidRecord(
              reason="invalid stream_type: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let event_id = @eventing.EventId(self.event_id) catch {
    err =>
      raise InvalidRecord(reason="invalid event_id: \{@debug.to_string(err)}")
  }
  let event_type = @eventing.EventType(self.event_type) catch {
    err =>
      raise InvalidRecord(reason="invalid event_type: \{@debug.to_string(err)}")
  }
  let schema_version = @eventing.SchemaVersion(self.schema_version) catch {
    err =>
      raise InvalidRecord(
        reason="invalid schema_version: \{@debug.to_string(err)}",
      )
  }
  let ts_raw = parse_int64_field("recorded_at", self.recorded_at)
  let recorded_at = @eventing.Timestamp(ts_raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid recorded_at: \{@debug.to_string(err)}",
      )
  }
  let metadata = self.metadata.to_metadata()
  let data = self.payload.to_payload()
  match stream_type {
    Some(st) =>
      @eventing.StoredEvent(
        event_id~,
        stream_id~,
        stream_type=st,
        stream_version~,
        global_position~,
        event_type~,
        schema_version~,
        recorded_at~,
        metadata~,
        data~,
      )
    None =>
      @eventing.StoredEvent(
        event_id~,
        stream_id~,
        stream_version~,
        global_position~,
        event_type~,
        schema_version~,
        recorded_at~,
        metadata~,
        data~,
      )
  }
}

///|
/// Persisted IndexedDB checkpoint record DTO stored in `eventing_checkpoints`.
#derive(Eq, Debug)
pub(all) struct IdbCheckpointRecord {
  position : String
}

///|
/// Encodes a `GlobalPosition` into an `IdbCheckpointRecord`.
pub fn IdbCheckpointRecord::from_global_position(
  position : @eventing.GlobalPosition,
) -> IdbCheckpointRecord {
  { position: position.to_int64().to_string(), }
}

///|
/// Decodes an `IdbCheckpointRecord` back into a `GlobalPosition`.
pub fn IdbCheckpointRecord::to_global_position(
  self : IdbCheckpointRecord,
) -> @eventing.GlobalPosition raise IndexedDbCodecError {
  let raw = parse_int64_field("checkpoint.position", self.position)
  @eventing.GlobalPosition(raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid checkpoint position: \{@debug.to_string(err)}",
      )
  }
}

///|
/// Persisted IndexedDB snapshot record DTO stored in `eventing_snapshots`.
#derive(Eq, Debug)
pub(all) struct IdbSnapshotRecord {
  stream_version : String
  schema_version : Int32
  recorded_at : String
  payload : IdbPayloadDto
}

///|
/// Encodes a domain `Snapshot` into an `IdbSnapshotRecord`.
pub fn IdbSnapshotRecord::from_snapshot(
  snapshot : @eventing.Snapshot,
) -> IdbSnapshotRecord {
  {
    stream_version: snapshot.stream_version().to_int64().to_string(),
    schema_version: snapshot.schema_version().to_int(),
    recorded_at: snapshot.recorded_at().epoch_millis().to_string(),
    payload: IdbPayloadDto::from_payload(snapshot.payload()),
  }
}

///|
/// Decodes an `IdbSnapshotRecord` for `stream_id` back into a domain `Snapshot`.
pub fn IdbSnapshotRecord::to_snapshot(
  self : IdbSnapshotRecord,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot raise IndexedDbCodecError {
  let sv_raw = parse_int64_field("snapshot.stream_version", self.stream_version)
  let stream_version = @eventing.StreamVersion(sv_raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid snapshot version: \{@debug.to_string(err)}",
      )
  }
  let schema_version = @eventing.SchemaVersion(self.schema_version) catch {
    err =>
      raise InvalidRecord(
        reason="invalid snapshot schema_version: \{@debug.to_string(err)}",
      )
  }
  let ts_raw = parse_int64_field("snapshot.recorded_at", self.recorded_at)
  let recorded_at = @eventing.Timestamp(ts_raw) catch {
    err =>
      raise InvalidRecord(
        reason="invalid snapshot recorded_at: \{@debug.to_string(err)}",
      )
  }
  let payload = self.payload.to_payload()
  @eventing.Snapshot(
    stream_id~,
    stream_version~,
    schema_version~,
    payload~,
    recorded_at~,
  )
}

///|
/// Value stored in a custom user projection object store (externally tagged on disk).
#derive(Eq, Debug)
pub(all) enum IdbProjectionValue {
  Json(Json)
  Binary(Bytes)
}

///|
fn clone_json(value : Json) -> Json {
  match value {
    Array(items) => {
      let copied : Array[Json] = []
      for item in items {
        copied.push(clone_json(item))
      }
      Json::array(copied)
    }
    Object(entries) => {
      let copied : Map[String, Json] = Map([])
      for k, v in entries {
        copied[k] = clone_json(v)
      }
      Json::object(copied)
    }
    _ => value
  }
}

///|
/// Clones an `IdbProjectionValue` defensively (deep-copying JSON arrays/objects and bytes)
/// so callers cannot alias internal state or leak mutations across rollback boundaries.
pub fn IdbProjectionValue::clone(
  self : IdbProjectionValue,
) -> IdbProjectionValue {
  match self {
    Json(v) => Json(clone_json(v))
    Binary(b) => Binary(clone_bytes(b))
  }
}

///|
/// Identifies a single record in a declared custom projection object store.
/// `key` is free-text ordered by UTF-16 code units in IndexedDB.
#derive(Compare, Eq, Hash, Debug)
pub struct IdbProjectionKey {
  priv store : ObjectStoreName
  priv key : String
}

///|
/// Constructs an `IdbProjectionKey` targeting `store` and `key`.
pub fn IdbProjectionKey::IdbProjectionKey(
  store~ : ObjectStoreName,
  key~ : String,
) -> IdbProjectionKey {
  { store, key, }
}

///|
/// Returns the target projection object store name.
pub fn IdbProjectionKey::store(self : IdbProjectionKey) -> ObjectStoreName {
  self.store
}

///|
/// Returns the free-text record key.
pub fn IdbProjectionKey::key(self : IdbProjectionKey) -> String {
  self.key
}

///|
/// Immutable snapshot of pre-fetched projection records passed to `IndexedDbInlineProjection::project`.
pub struct IdbProjectionSnapshot {
  priv entries : Map[IdbProjectionKey, IdbProjectionValue]
}

///|
/// Builds an immutable `IdbProjectionSnapshot` from key-value pairs.
pub fn IdbProjectionSnapshot::from_entries(
  items : ReadOnlyArray[(IdbProjectionKey, IdbProjectionValue?)],
) -> IdbProjectionSnapshot {
  let entries : Map[IdbProjectionKey, IdbProjectionValue] = Map([])
  for item in items {
    match item.1 {
      Some(value) => entries[item.0] = value.clone()
      None => ()
    }
  }
  { entries, }
}

///|
/// Returns a defensive copy of the pre-fetched value for `key`, or `None` if absent.
pub fn IdbProjectionSnapshot::get(
  self : IdbProjectionSnapshot,
  key : IdbProjectionKey,
) -> IdbProjectionValue? {
  self.entries.get(key).map(v => v.clone())
}

///|
/// Returns the number of present entries in this snapshot.
pub fn IdbProjectionSnapshot::length(self : IdbProjectionSnapshot) -> Int32 {
  self.entries.length()
}

///|
/// Declarative write operation emitted by an `IndexedDbInlineProjection` inside an append transaction.
#derive(Eq, Debug)
pub(all) enum IdbProjectionOp {
  Put(store~ : ObjectStoreName, key~ : String, value~ : IdbProjectionValue)
  Delete(store~ : ObjectStoreName, key~ : String)
}

///|
/// Open trait for pure declarative transactional inline projections executed sequentially
/// inside the same `readwrite` `IDBTransaction` as `EventStore::append`.
pub(open) trait IndexedDbInlineProjection {
  /// Keys to read from declared projection stores before `project` executes.
  fn keys_to_read(Self, ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> ReadOnlyArray[
    IdbProjectionKey,
  ] = _

  /// Computes declarative `Put`/`Delete` operations from the committed batch and pre-fetched records.
  fn project(
    Self,
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
    IdbProjectionSnapshot,
  ) -> ReadOnlyArray[IdbProjectionOp] raise @eventing.EventStoreError
}

///|
impl IndexedDbInlineProjection with fn keys_to_read(_self, _events) {
  []
}

///|
/// Closure-based adapter implementing `IndexedDbInlineProjection`.
pub struct IndexedDbInlineProjectionFn {
  priv keys_fn : (ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> ReadOnlyArray[
    IdbProjectionKey,
  ]
  priv project_fn : (
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
    IdbProjectionSnapshot,
  ) -> ReadOnlyArray[IdbProjectionOp] raise @eventing.EventStoreError
}

///|
/// Wraps pure `keys_to_read` (optional) and `project` functions as an `IndexedDbInlineProjection`.
pub fn IndexedDbInlineProjectionFn::IndexedDbInlineProjectionFn(
  keys_to_read~ : (ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> ReadOnlyArray[
    IdbProjectionKey,
  ] = _ => [],
  project~ : (
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
    IdbProjectionSnapshot,
  ) -> ReadOnlyArray[IdbProjectionOp] raise @eventing.EventStoreError,
) -> IndexedDbInlineProjectionFn {
  { keys_fn: keys_to_read, project_fn: project, }
}

///|
/// Implements `IndexedDbInlineProjection::keys_to_read` for `IndexedDbInlineProjectionFn`.
pub impl IndexedDbInlineProjection for IndexedDbInlineProjectionFn with fn keys_to_read(
  self,
  events,
) {
  (self.keys_fn)(events)
}

///|
/// Implements `IndexedDbInlineProjection::project` for `IndexedDbInlineProjectionFn`.
pub impl IndexedDbInlineProjection for IndexedDbInlineProjectionFn with fn project(
  self,
  events,
  snapshot,
) {
  (self.project_fn)(events, snapshot)
}

///|
/// Notification emitted after a non-empty newly committed batch completes `tx.oncomplete`.
#derive(Eq, Debug)
pub struct CommitNotification {
  priv database : IndexedDbName
  priv stream_id : @eventing.StreamId
  priv stream_type : @eventing.StreamType?
  priv first_position : @eventing.GlobalPosition
  priv last_position : @eventing.GlobalPosition
  priv stream_version : @eventing.StreamVersion
}

///|
/// Constructs a validated `CommitNotification`, rejecting `first_position > last_position`.
pub fn CommitNotification::CommitNotification(
  database~ : IndexedDbName,
  stream_id~ : @eventing.StreamId,
  stream_type~ : @eventing.StreamType? = None,
  first_position~ : @eventing.GlobalPosition,
  last_position~ : @eventing.GlobalPosition,
  stream_version~ : @eventing.StreamVersion,
) -> CommitNotification raise IndexedDbCodecError {
  guard first_position <= last_position else {
    raise InvalidCommitRange(first=first_position, last=last_position)
  }
  {
    database,
    stream_id,
    stream_type,
    first_position,
    last_position,
    stream_version,
  }
}

///|
/// Returns the database name that emitted this notification.
pub fn CommitNotification::database(self : CommitNotification) -> IndexedDbName {
  self.database
}

///|
/// Returns the committed stream identifier.
pub fn CommitNotification::stream_id(
  self : CommitNotification,
) -> @eventing.StreamId {
  self.stream_id
}

///|
/// Returns the optional stream type.
pub fn CommitNotification::stream_type(
  self : CommitNotification,
) -> @eventing.StreamType? {
  self.stream_type
}

///|
/// Returns the first `GlobalPosition` committed in this batch.
pub fn CommitNotification::first_position(
  self : CommitNotification,
) -> @eventing.GlobalPosition {
  self.first_position
}

///|
/// Returns the last `GlobalPosition` committed in this batch.
pub fn CommitNotification::last_position(
  self : CommitNotification,
) -> @eventing.GlobalPosition {
  self.last_position
}

///|
/// Returns the stream's new latest `StreamVersion`.
pub fn CommitNotification::stream_version(
  self : CommitNotification,
) -> @eventing.StreamVersion {
  self.stream_version
}

///|
/// Serializes a `CommitNotification` to a wire JSON string for `BroadcastChannel`.
pub fn CommitNotification::to_json_string(self : CommitNotification) -> String {
  let obj : Map[String, Json] = {
    "database": Json::string(self.database.as_string()),
    "stream_id": Json::string(self.stream_id.as_string()),
    "first_position": Json::string(self.first_position.to_int64().to_string()),
    "last_position": Json::string(self.last_position.to_int64().to_string()),
    "stream_version": Json::string(self.stream_version.to_int64().to_string()),
  }
  match self.stream_type {
    Some(st) => obj["stream_type"] = Json::string(st.as_string())
    None => ()
  }
  Json::object(obj).stringify()
}

///|
/// Parses an untrusted wire JSON string from `BroadcastChannel` into a validated `CommitNotification`.
/// Returns `None` on malformed JSON, missing fields, or invalid domain coordinates.
pub fn CommitNotification::parse_untrusted(
  text : String,
) -> CommitNotification? {
  let json = @json.parse(text) catch { _ => return None }
  guard json is Object(fields) else { return None }
  guard fields.get("database") is Some(String(db_str)) else { return None }
  guard fields.get("stream_id") is Some(String(sid_str)) else { return None }
  guard fields.get("first_position") is Some(String(fp_str)) else {
    return None
  }
  guard fields.get("last_position") is Some(String(lp_str)) else { return None }
  guard fields.get("stream_version") is Some(String(sv_str)) else {
    return None
  }
  let database = IndexedDbName(db_str) catch { _ => return None }
  let stream_id = @eventing.StreamId(sid_str) catch { _ => return None }
  let stream_type : @eventing.StreamType? = match fields.get("stream_type") {
    None | Some(Null) => None
    Some(String(st_str)) =>
      Some(@eventing.StreamType(st_str) catch { _ => return None })
    _ => return None
  }
  let fp_raw = @string.parse_int64(fp_str) catch { _ => return None }
  let lp_raw = @string.parse_int64(lp_str) catch { _ => return None }
  let sv_raw = @string.parse_int64(sv_str) catch { _ => return None }
  let first_position = @eventing.GlobalPosition(fp_raw) catch {
    _ => return None
  }
  let last_position = @eventing.GlobalPosition(lp_raw) catch {
    _ => return None
  }
  let stream_version = @eventing.StreamVersion(sv_raw) catch {
    _ => return None
  }
  let notif = CommitNotification(
    database~,
    stream_id~,
    stream_type~,
    first_position~,
    last_position~,
    stream_version~,
  ) catch {
    _ => return None
  }
  Some(notif)
}
