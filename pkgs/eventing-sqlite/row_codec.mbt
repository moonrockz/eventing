///|
/// Internal boundary row DTO representing one persisted `eventing_events` record.
priv struct EventRow {
  global_position : Int64
  event_id : String
  stream_id : String
  stream_type : String?
  stream_version : Int64
  event_type : String
  schema_version : Int32
  recorded_at : Int64
  correlation_id : String?
  causation_id : String?
  metadata_json : String
  payload_kind : String
  content_type : String?
  payload_json : String?
  payload_blob : Bytes?
}

///|
/// Serialize custom metadata entries as a JSON object string.
fn encode_metadata_json(metadata : @eventing.EventMetadata) -> String {
  let obj : Map[String, @json.Json] = Map([])
  for entry in metadata.entries() {
    let (key, value) = entry
    obj[key] = @json.Json::string(value)
  }
  @json.Json::object(obj).stringify()
}

///|
/// Parse persisted metadata columns back into an immutable `@eventing.EventMetadata`.
fn decode_metadata(
  correlation_raw : String?,
  causation_raw : String?,
  metadata_json : String,
) -> @eventing.EventMetadata raise @eventing.EventStoreError {
  let correlation_id : @eventing.CorrelationId? = match correlation_raw {
    Some(text) =>
      Some(
        @eventing.CorrelationId(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt correlation_id in SQLite row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let causation_id : @eventing.CausationId? = match causation_raw {
    Some(text) =>
      Some(
        @eventing.CausationId(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt causation_id in SQLite row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let parsed = @json.parse(metadata_json) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt metadata_json in SQLite row: \{err}",
      )
  }
  let custom : Map[String, String] = Map([])
  match parsed {
    Object(fields) =>
      for entry in fields {
        let (key, value) = entry
        match value {
          String(text) => custom[key] = text
          _ =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt metadata_json entry: expected string value",
            )
        }
      }
    _ =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt metadata_json: expected JSON object",
      )
  }
  @eventing.EventMetadata(correlation_id?, causation_id?, custom~)
}

///|
/// Encode a domain `@eventing.Payload` into `(payload_kind, content_type, payload_json, payload_blob)`.
fn encode_payload_columns(
  payload : @eventing.Payload,
) -> (String, @moondb.Value, @moondb.Value, @moondb.Value) {
  match payload {
    @eventing.Payload::Json(value) =>
      (
        "json",
        @moondb.Value::Null,
        @moondb.Value::Text(value.stringify()),
        @moondb.Value::Null,
      )
    @eventing.Payload::Binary(bytes, content_type~) =>
      (
        "binary",
        @moondb.Value::Text(content_type.as_string()),
        @moondb.Value::Null,
        @moondb.Value::Blob(bytes),
      )
  }
}

///|
/// Decode boundary DTO payload columns back into `@eventing.Payload`.
fn decode_payload(
  payload_kind : String,
  content_type_raw : String?,
  payload_json_raw : String?,
  payload_blob_raw : Bytes?,
) -> @eventing.Payload raise @eventing.EventStoreError {
  match payload_kind {
    "json" =>
      match payload_json_raw {
        Some(text) => {
          let parsed = @json.parse(text) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt payload_json in SQLite row: \{err}",
              )
          }
          @eventing.Payload::Json(parsed)
        }
        None =>
          raise @eventing.EventStoreError::StorageError(
            reason="missing payload_json for json event row",
          )
      }
    "binary" =>
      match (content_type_raw, payload_blob_raw) {
        (Some(ct_text), Some(bytes)) => {
          let content_type = @eventing.ContentType(ct_text) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt content_type in SQLite row: \{@debug.to_string(err)}",
              )
          }
          @eventing.Payload::Binary(bytes, content_type~)
        }
        _ =>
          raise @eventing.EventStoreError::StorageError(
            reason="missing content_type or payload_blob for binary event row",
          )
      }
    _ =>
      raise @eventing.EventStoreError::StorageError(
        reason="unknown payload_kind in SQLite row: \{payload_kind}",
      )
  }
}

///|
fn read_optional_text(
  row : @moondb.Row,
  index : Int32,
) -> String? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.text(index))
  }
}

///|
fn read_optional_blob(
  row : @moondb.Row,
  index : Int32,
) -> Bytes? raise @moondb.DbError {
  if row.is_null(index) {
    None
  } else {
    Some(row.blob(index))
  }
}

///|
/// Read a raw `@moondb.Row` matching the canonical 15-column `eventing_events` projection into `EventRow`.
fn extract_event_row(
  row : @moondb.Row,
) -> EventRow raise @eventing.EventStoreError {
  EventRow::{
    global_position: row.int64(0),
    event_id: row.text(1),
    stream_id: row.text(2),
    stream_type: read_optional_text(row, 3),
    stream_version: row.int64(4),
    event_type: row.text(5),
    schema_version: row.int(6),
    recorded_at: row.int64(7),
    correlation_id: read_optional_text(row, 8),
    causation_id: read_optional_text(row, 9),
    metadata_json: row.text(10),
    payload_kind: row.text(11),
    content_type: read_optional_text(row, 12),
    payload_json: read_optional_text(row, 13),
    payload_blob: read_optional_blob(row, 14),
  } catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="failed to read SQLite event row: \{err}",
      )
  }
}

///|
/// Convert a boundary `EventRow` DTO into a validated domain `@eventing.StoredEvent[@eventing.Payload]`.
fn decode_event_row(
  row : EventRow,
) -> @eventing.StoredEvent[@eventing.Payload] raise @eventing.EventStoreError {
  let global_position = @eventing.GlobalPosition(row.global_position) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt global_position in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let event_id = @eventing.EventId(row.event_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt event_id in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let stream_id = @eventing.StreamId(row.stream_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_id in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let stream_type : @eventing.StreamType? = match row.stream_type {
    Some(text) =>
      Some(
        @eventing.StreamType(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt stream_type in SQLite row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let stream_version = @eventing.StreamVersion(row.stream_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_version in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let event_type = @eventing.EventType(row.event_type) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt event_type in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let schema_version = @eventing.SchemaVersion(row.schema_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt schema_version in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let recorded_at = @eventing.Timestamp(row.recorded_at) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt recorded_at in SQLite row: \{@debug.to_string(err)}",
      )
  }
  let metadata = decode_metadata(
    row.correlation_id,
    row.causation_id,
    row.metadata_json,
  )
  let data = decode_payload(
    row.payload_kind,
    row.content_type,
    row.payload_json,
    row.payload_blob,
  )
  @eventing.StoredEvent(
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
}
