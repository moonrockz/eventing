///|
/// Return whether `text` contains the ASCII NUL code point (`U+0000`).
pub fn string_contains_nul(text : String) -> Bool {
  for i in 0..<text.length() {
    if text[i].to_int() == 0 {
      return true
    }
  }
  false
}

///|
/// Return whether a `@json.Json` value contains any string or object key with `U+0000`.
///
/// PostgreSQL `JSONB` rejects `\u0000` inside JSON text; callers use this predicate to route
/// NUL-bearing `Payload::Json` values to the lossless `'json_raw'` `BYTEA` storage path.
pub fn json_contains_nul(value : @json.Json) -> Bool {
  match value {
    Null | True | False | Number(_) => false
    String(text) => string_contains_nul(text)
    Array(items) => {
      for item in items {
        if json_contains_nul(item) {
          return true
        }
      }
      false
    }
    Object(entries) => {
      for key, entry in entries {
        if string_contains_nul(key) || json_contains_nul(entry) {
          return true
        }
      }
      false
    }
  }
}

///|
/// Three-way PostgreSQL storage discriminator mirroring the `payload_kind` CHECK constraint on
/// `events` and `snapshots`.
#derive(Eq, Debug)
pub(all) enum PgPayloadKind {
  /// Standard `Payload::Json` without `U+0000`, persisted natively in `data JSONB`.
  Jsonb
  /// Valid RFC 8259 `Payload::Json` containing `U+0000`, persisted losslessly in `data_binary BYTEA`.
  JsonRaw
  /// `Payload::Binary` with a `ContentType`, persisted in `data_binary BYTEA` + `content_type TEXT`.
  Binary
}

///|
/// Return the canonical SQL discriminator text (`'jsonb'`, `'json_raw'`, or `'binary'`).
pub fn PgPayloadKind::as_string(self : PgPayloadKind) -> String {
  match self {
    Jsonb => "jsonb"
    JsonRaw => "json_raw"
    Binary => "binary"
  }
}

///|
/// Parse a SQL `payload_kind` discriminator string into `PgPayloadKind`, or `None` when unknown.
pub fn PgPayloadKind::parse(raw : String) -> PgPayloadKind? {
  match raw {
    "jsonb" => Some(Jsonb)
    "json_raw" => Some(JsonRaw)
    "binary" => Some(Binary)
    _ => None
  }
}

///|
/// Immutable PostgreSQL boundary DTO for an encoded `@eventing.Payload` satisfying the 3-way
/// mutually exclusive `payload_kind` CHECK constraint.
#derive(Eq, Debug)
pub struct PgEncodedPayload {
  priv kind : PgPayloadKind
  priv data_json : String?
  priv data_binary : Bytes?
  priv content_type : String?
}

///|
/// Encode a domain `@eventing.Payload` into a `PgEncodedPayload` DTO.
///
/// Routes `Payload::Json` without `U+0000` to `'jsonb'` (`data JSONB`), `Payload::Json` containing
/// `U+0000` to `'json_raw'` (`data_binary BYTEA`), and `Payload::Binary` to `'binary'`.
pub fn PgEncodedPayload::from_payload(
  payload : @eventing.Payload,
) -> PgEncodedPayload {
  match payload {
    @eventing.Payload::Json(value) => {
      let json_text = value.stringify()
      if json_contains_nul(value) {
        PgEncodedPayload::{
          kind: JsonRaw,
          data_json: None,
          data_binary: Some(@utf8.encode(json_text)),
          content_type: None,
        }
      } else {
        PgEncodedPayload::{
          kind: Jsonb,
          data_json: Some(json_text),
          data_binary: None,
          content_type: None,
        }
      }
    }
    @eventing.Payload::Binary(bytes, content_type~) =>
      PgEncodedPayload::{
        kind: Binary,
        data_json: None,
        data_binary: Some(bytes),
        content_type: Some(content_type.as_string()),
      }
  }
}

///|
/// Return the `PgPayloadKind` discriminator of this encoded payload.
pub fn PgEncodedPayload::kind(self : PgEncodedPayload) -> PgPayloadKind {
  self.kind
}

///|
/// Return the JSON text bound to the `data JSONB` column (`Some` only for `Jsonb`).
pub fn PgEncodedPayload::data_json(self : PgEncodedPayload) -> String? {
  self.data_json
}

///|
/// Return the binary bytes bound to `data_binary BYTEA` (`Some` for `JsonRaw` and `Binary`).
pub fn PgEncodedPayload::data_binary(self : PgEncodedPayload) -> Bytes? {
  self.data_binary
}

///|
/// Return the content type string bound to `content_type TEXT` (`Some` only for `Binary`).
pub fn PgEncodedPayload::content_type(self : PgEncodedPayload) -> String? {
  self.content_type
}

///|
/// Decode persisted PostgreSQL payload columns back into a validated `@eventing.Payload`.
pub fn decode_pg_payload(
  payload_kind~ : String,
  data_json~ : String?,
  data_binary~ : Bytes?,
  content_type~ : String?,
) -> @eventing.Payload raise @eventing.EventStoreError {
  match PgPayloadKind::parse(payload_kind) {
    Some(Jsonb) =>
      match (data_json, data_binary, content_type) {
        (Some(text), None, None) => {
          let parsed = @json.parse(text) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt JSONB payload in PostgreSQL row: \{err}",
              )
          }
          @eventing.Payload::Json(parsed)
        }
        _ =>
          raise @eventing.EventStoreError::StorageError(
            reason="inconsistent payload columns for jsonb row",
          )
      }
    Some(JsonRaw) =>
      match (data_json, data_binary, content_type) {
        (None, Some(bytes), None) => {
          let text = @utf8.decode(bytes) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt UTF-8 in json_raw payload bytes: \{@debug.to_string(err)}",
              )
          }
          let parsed = @json.parse(text) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt json_raw payload in PostgreSQL row: \{err}",
              )
          }
          @eventing.Payload::Json(parsed)
        }
        _ =>
          raise @eventing.EventStoreError::StorageError(
            reason="inconsistent payload columns for json_raw row",
          )
      }
    Some(Binary) =>
      match (data_json, data_binary, content_type) {
        (None, Some(bytes), Some(ct_text)) => {
          let ct = @eventing.ContentType(ct_text) catch {
            err =>
              raise @eventing.EventStoreError::StorageError(
                reason="corrupt content_type in PostgreSQL row: \{@debug.to_string(err)}",
              )
          }
          @eventing.Payload::Binary(bytes, content_type=ct)
        }
        _ =>
          raise @eventing.EventStoreError::StorageError(
            reason="inconsistent payload columns for binary row",
          )
      }
    None =>
      raise @eventing.EventStoreError::StorageError(
        reason="unknown payload_kind in PostgreSQL row: \{payload_kind}",
      )
  }
}

///|
/// Immutable PostgreSQL boundary DTO for an encoded `@eventing.EventMetadata`.
///
/// Stores custom metadata entries natively in `metadata JSONB` unless any key or value contains
/// `U+0000`, in which case `metadata` is `"{}"` and the lossless UTF-8 JSON bytes are stored in
/// `metadata_raw BYTEA`.
#derive(Eq, Debug)
pub struct PgEncodedMetadata {
  priv correlation_id : String?
  priv causation_id : String?
  priv metadata_json : String
  priv metadata_raw : Bytes?
}

///|
/// Encode a domain `@eventing.EventMetadata` into a `PgEncodedMetadata` DTO.
pub fn PgEncodedMetadata::from_metadata(
  metadata : @eventing.EventMetadata,
) -> PgEncodedMetadata {
  let obj : Map[String, @json.Json] = Map([])
  let mut has_nul = false
  for entry in metadata.entries() {
    let (key, value) = entry
    if string_contains_nul(key) || string_contains_nul(value) {
      has_nul = true
    }
    obj[key] = @json.Json::string(value)
  }
  let encoded = @json.Json::object(obj).stringify()
  let (metadata_json, metadata_raw) = if has_nul {
    ("{}", Some(@utf8.encode(encoded)))
  } else {
    (encoded, None)
  }
  PgEncodedMetadata::{
    correlation_id: metadata.correlation_id().map(id => id.as_string()),
    causation_id: metadata.causation_id().map(id => id.as_string()),
    metadata_json,
    metadata_raw,
  }
}

///|
/// Return the optional correlation ID string.
pub fn PgEncodedMetadata::correlation_id(self : PgEncodedMetadata) -> String? {
  self.correlation_id
}

///|
/// Return the optional causation ID string.
pub fn PgEncodedMetadata::causation_id(self : PgEncodedMetadata) -> String? {
  self.causation_id
}

///|
/// Return the JSON text bound to the `metadata JSONB` column.
pub fn PgEncodedMetadata::metadata_json(self : PgEncodedMetadata) -> String {
  self.metadata_json
}

///|
/// Return the optional raw UTF-8 JSON bytes bound to `metadata_raw BYTEA` when custom entries
/// contain `U+0000`.
pub fn PgEncodedMetadata::metadata_raw(self : PgEncodedMetadata) -> Bytes? {
  self.metadata_raw
}

///|
/// Decode persisted PostgreSQL metadata columns back into a validated `@eventing.EventMetadata`.
pub fn decode_pg_metadata(
  correlation_id~ : String?,
  causation_id~ : String?,
  metadata_json~ : String,
  metadata_raw~ : Bytes?,
) -> @eventing.EventMetadata raise @eventing.EventStoreError {
  let parsed_corr : @eventing.CorrelationId? = match correlation_id {
    Some(text) =>
      Some(
        @eventing.CorrelationId(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt correlation_id in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let parsed_caus : @eventing.CausationId? = match causation_id {
    Some(text) =>
      Some(
        @eventing.CausationId(text) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason="corrupt causation_id in PostgreSQL row: \{@debug.to_string(err)}",
            )
        },
      )
    None => None
  }
  let source_json = match metadata_raw {
    Some(bytes) =>
      @utf8.decode(bytes) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(
            reason="corrupt UTF-8 in metadata_raw bytes: \{@debug.to_string(err)}",
          )
      }
    None => metadata_json
  }
  let parsed = @json.parse(source_json) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt metadata JSON in PostgreSQL row: \{err}",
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
              reason="corrupt metadata entry in PostgreSQL row: expected string value",
            )
        }
      }
    _ =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt metadata in PostgreSQL row: expected JSON object",
      )
  }
  @eventing.EventMetadata(
    correlation_id?=parsed_corr,
    causation_id?=parsed_caus,
    custom~,
  )
}

///|
/// Encode a domain `@eventing.ExpectedVersion` into the `(expected_kind, expected_version)` pair
/// accepted by the `append_events` PL/pgSQL routine.
pub fn encode_expected_version(
  expected : @eventing.ExpectedVersion,
) -> (String, Int64?) {
  match expected {
    Any => ("any", None)
    NoStream => ("no_stream", None)
    StreamExists => ("stream_exists", None)
    Exact(ver) => ("exact", Some(ver.to_int64()))
  }
}

///|
/// Typed status discriminator returned by the `append_events` PL/pgSQL routine.
#derive(Eq, Debug)
pub(all) enum PgAppendStatus {
  /// Batch committed (or empty batch matched `ExpectedVersion`).
  Ok
  /// Retried batch matched the exact committed `EventId` slice at the pre-append position.
  Idempotent
  /// `ExpectedVersion` did not match the current committed stream version.
  Conflict
  /// Target stream is archived and rejects appends.
  Archived
  /// Supplied `StreamType` contradicts the existing stream's `StreamType`.
  InvalidStreamType
  /// An incoming `EventId` already exists in the event log.
  DuplicateEventId
}

///|
/// Parse the status text column returned by `append_events` into a typed `PgAppendStatus`.
pub fn PgAppendStatus::parse(raw : String) -> PgAppendStatus? {
  match raw {
    "ok" => Some(Ok)
    "idempotent" => Some(Idempotent)
    "conflict" => Some(Conflict)
    "archived" => Some(Archived)
    "invalid_stream_type" => Some(InvalidStreamType)
    "duplicate_event_id" => Some(DuplicateEventId)
    _ => None
  }
}
