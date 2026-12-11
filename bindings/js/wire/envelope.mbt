///|
/// Shared wire protocol version across all JS/TypeScript bridges and contracts.
pub let wire_version : Int32 = 1

///|
/// Errors raised while decoding untrusted wire JSON or binary sidecar frames.
#derive(Eq, Debug)
pub(all) suberror WireDecodeError {
  InvalidJson(reason~ : String)
  ExpectedObject(context~ : String)
  ExpectedString(field~ : String)
  ExpectedInt32(field~ : String, reason~ : String)
  ExpectedInt64(field~ : String, reason~ : String)
  ExpectedDouble(field~ : String, reason~ : String)
  ExpectedBool(field~ : String)
  ExpectedArray(field~ : String)
  MissingField(field~ : String)
  InvalidVariant(context~ : String, tag~ : String)
  InvalidBlobIndex(index~ : Int32, length~ : Int32)
  InvalidDomainValue(field~ : String, reason~ : String)
}

///|
/// Format a `WireDecodeError` as a human-readable diagnostic string.
pub fn WireDecodeError::message(self : WireDecodeError) -> String {
  match self {
    InvalidJson(reason~) => "invalid JSON: \{reason}"
    ExpectedObject(context~) => "expected JSON object for \{context}"
    ExpectedString(field~) => "expected string for field '\{field}'"
    ExpectedInt32(field~, reason~) =>
      "expected 32-bit integer for field '\{field}': \{reason}"
    ExpectedInt64(field~, reason~) =>
      "expected 64-bit integer string for field '\{field}': \{reason}"
    ExpectedDouble(field~, reason~) =>
      "expected floating-point value for field '\{field}': \{reason}"
    ExpectedBool(field~) => "expected boolean for field '\{field}'"
    ExpectedArray(field~) => "expected array for field '\{field}'"
    MissingField(field~) => "missing required field '\{field}'"
    InvalidVariant(context~, tag~) => "unknown variant '\{tag}' for \{context}"
    InvalidBlobIndex(index~, length~) =>
      "blob index \{index} out of range (length \{length})"
    InvalidDomainValue(field~, reason~) =>
      "invalid value for field '\{field}': \{reason}"
  }
}

///|
/// Encode a `WireDecodeError` as an externally tagged camelCase storage error payload.
pub fn encode_wire_decode_error(err : WireDecodeError) -> Json {
  tag_value("storageError", obj([("reason", Json::string(err.message()))]))
}

///|
/// Defensively copy `Bytes` so caller-owned buffers or slices cannot alias internal state.
pub fn clone_bytes(bytes : Bytes) -> Bytes {
  let len = bytes.length()
  Bytes::makei(len, fn(i) { bytes[i] })
}

///|
/// Immutable sidecar table of defensively copied binary buffers referenced by `blobIndex`.
pub struct BlobTable {
  blobs : Array[Bytes]
}

///|
/// Create an empty `BlobTable`.
pub fn BlobTable::new() -> BlobTable {
  { blobs: [], }
}

///|
/// Create a `BlobTable` by defensively copying every incoming buffer.
pub fn BlobTable::from_blobs(incoming : ReadOnlyArray[Bytes]) -> BlobTable {
  let blobs : Array[Bytes] = []
  for b in incoming {
    blobs.push(clone_bytes(b))
  }
  { blobs, }
}

///|
/// Append a defensively copied buffer and return its zero-based index.
pub fn BlobTable::push(self : BlobTable, bytes : Bytes) -> Int32 {
  let idx = self.blobs.length()
  self.blobs.push(clone_bytes(bytes))
  idx
}

///|
/// Read a defensive copy of the buffer at `index`.
pub fn BlobTable::get(
  self : BlobTable,
  index : Int32,
) -> Bytes raise WireDecodeError {
  if index < 0 || index >= self.blobs.length() {
    raise WireDecodeError::InvalidBlobIndex(index~, length=self.blobs.length())
  }
  clone_bytes(self.blobs[index])
}

///|
/// Export all stored buffers as an immutable `ReadOnlyArray[Bytes]` of defensive copies.
pub fn BlobTable::to_readonly_array(self : BlobTable) -> ReadOnlyArray[Bytes] {
  ReadOnlyArray::from_iter(self.blobs.iter().map(clone_bytes))
}

///|
/// Serialized wire envelope paired with its binary sidecar array.
#derive(Eq, Debug)
pub struct WireReply {
  json : String
  blobs : ReadOnlyArray[Bytes]
}

///|
/// Build a successful `WireReply` encoding `{"ok": value}`.
pub fn WireReply::ok(
  value : Json,
  blobs~ : ReadOnlyArray[Bytes] = [],
) -> WireReply {
  { json: tag_value("ok", value).stringify(), blobs, }
}

///|
/// Build a unit success `WireReply` encoding `{"ok": null}`.
pub fn WireReply::ok_unit() -> WireReply {
  { json: tag_value("ok", Json::null()).stringify(), blobs: [], }
}

///|
/// Build a failed `WireReply` encoding `{"err": error}`.
pub fn WireReply::err(error : Json) -> WireReply {
  { json: tag_value("err", error).stringify(), blobs: [], }
}

///|
/// Build a JSON object from `(key, value)` pairs.
pub fn obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map[entry.0] = entry.1
  }
  Json::object(map)
}

///|
/// Encode a unit variant as `{"<tag>": {}}`.
pub fn tag_unit(tag : String) -> Json {
  obj([(tag, obj([]))])
}

///|
/// Encode a data-carrying externally tagged variant as `{"<tag>": <value>}`.
pub fn tag_value(tag : String, value : Json) -> Json {
  obj([(tag, value)])
}

///|
/// Parse a JSON string into `Json`.
pub fn parse_json(text : String) -> Json raise WireDecodeError {
  @json.parse(text) catch {
    err => raise WireDecodeError::InvalidJson(reason=err.to_string())
  }
}

///|
/// Require `value` to be a JSON object and return its field map.
pub fn expect_object(
  value : Json,
  context~ : String,
) -> Map[String, Json] raise WireDecodeError {
  match value {
    Object(map) => map
    _ => raise WireDecodeError::ExpectedObject(context~)
  }
}

///|
/// Require `value` to be an externally tagged single-key JSON object and return `(tag, payload)`.
pub fn expect_tagged(
  value : Json,
  context~ : String,
) -> (String, Json) raise WireDecodeError {
  let map = expect_object(value, context~)
  let mut found : (String, Json)? = None
  let mut count = 0
  for k, v in map {
    count += 1
    found = Some((k, v))
  }
  if count != 1 {
    raise WireDecodeError::ExpectedObject(
      context="externally tagged \{context} (expected 1 key, got \{count})",
    )
  }
  match found {
    Some(pair) => pair
    None => raise WireDecodeError::ExpectedObject(context~)
  }
}

///|
/// Require a unit payload `{}` inside an externally tagged variant.
pub fn expect_unit_payload(
  value : Json,
  context~ : String,
) -> Unit raise WireDecodeError {
  let map = expect_object(value, context~)
  if !map.is_empty() {
    raise WireDecodeError::ExpectedObject(
      context="empty unit object for \{context}",
    )
  }
}

///|
/// Fetch a required field from a JSON object map.
pub fn require_field(
  map : Map[String, Json],
  field : String,
) -> Json raise WireDecodeError {
  match map.get(field) {
    Some(v) => v
    None => raise WireDecodeError::MissingField(field~)
  }
}

///|
/// Require a JSON string.
pub fn expect_string(
  value : Json,
  field~ : String,
) -> String raise WireDecodeError {
  match value {
    String(s) => s
    _ => raise WireDecodeError::ExpectedString(field~)
  }
}

///|
/// Require a JSON boolean.
pub fn expect_bool(value : Json, field~ : String) -> Bool raise WireDecodeError {
  match value {
    True => true
    False => false
    _ => raise WireDecodeError::ExpectedBool(field~)
  }
}

///|
/// Require a JSON array.
pub fn expect_array(
  value : Json,
  field~ : String,
) -> Array[Json] raise WireDecodeError {
  match value {
    Array(items) => items
    _ => raise WireDecodeError::ExpectedArray(field~)
  }
}

///|
/// Parse an exact 32-bit signed integer from a JSON number, rejecting floats, `NaN`, `Infinity`, and overflow.
pub fn expect_int32(
  value : Json,
  field~ : String,
) -> Int32 raise WireDecodeError {
  match value {
    Number(n, repr~) => {
      if n != n || n < -2147483648.0 || n > 2147483647.0 || n != n.trunc() {
        raise WireDecodeError::ExpectedInt32(
          field~,
          reason="number is not an exact 32-bit signed integer",
        )
      }
      if repr is Some(raw) &&
        (raw.contains(".") || raw.contains("e") || raw.contains("E")) {
        // Verify exact integer even if represented in scientific notation, or reject fractional digits.
        let as_int = n.to_int()
        if as_int.to_double() != n {
          raise WireDecodeError::ExpectedInt32(
            field~,
            reason="number cannot be represented exactly as Int32",
          )
        }
        return as_int
      }
      n.to_int()
    }
    _ =>
      raise WireDecodeError::ExpectedInt32(
        field~,
        reason="expected JSON number",
      )
  }
}

///|
/// Parse a strict signed 64-bit decimal string (`-9223372036854775808` .. `9223372036854775807`).
pub fn parse_int64_decimal(
  raw : String,
  field~ : String,
) -> Int64 raise WireDecodeError {
  if raw.is_empty() {
    raise WireDecodeError::ExpectedInt64(field~, reason="empty string")
  }
  let mut negative = false
  let mut start = 0
  if raw.code_unit_at(0) == '-' {
    negative = true
    start = 1
    if raw.length() == 1 {
      raise WireDecodeError::ExpectedInt64(field~, reason="missing digits")
    }
    if raw.code_unit_at(1) == '0' {
      raise WireDecodeError::ExpectedInt64(
        field~,
        reason="non-canonical leading zero in '\{raw}'",
      )
    }
  } else if raw.length() > 1 && raw.code_unit_at(0) == '0' {
    raise WireDecodeError::ExpectedInt64(
      field~,
      reason="non-canonical leading zero in '\{raw}'",
    )
  }
  // Accumulate as negative Int64 so Int64::MIN_VALUE (-9223372036854775808) never overflows.
  // Limit for negative is -9223372036854775808; limit for positive is -9223372036854775807.
  let min_val : Int64 = -9223372036854775808L
  let limit : Int64 = if negative { min_val } else { -9223372036854775807L }
  let mult_limit : Int64 = limit / 10L
  let mut acc : Int64 = 0L
  for i in start..<raw.length() {
    let cu = raw.code_unit_at(i).to_int()
    if cu < 48 || cu > 57 {
      raise WireDecodeError::ExpectedInt64(
        field~,
        reason="invalid character in decimal integer '\{raw}'",
      )
    }
    let digit = (cu - 48).to_int64()
    if acc < mult_limit {
      raise WireDecodeError::ExpectedInt64(
        field~,
        reason="64-bit integer overflow for '\{raw}'",
      )
    }
    acc = acc * 10L
    if acc < limit + digit {
      raise WireDecodeError::ExpectedInt64(
        field~,
        reason="64-bit integer overflow for '\{raw}'",
      )
    }
    acc = acc - digit
  }
  if negative {
    acc
  } else {
    -acc
  }
}

///|
/// Require a JSON string encoding a strict 64-bit signed decimal integer.
pub fn expect_int64(
  value : Json,
  field~ : String,
) -> Int64 raise WireDecodeError {
  let raw = expect_string(value, field~)
  parse_int64_decimal(raw, field~)
}

///|
/// Encode a 64-bit signed integer as a decimal JSON string so JS `JSON.parse` never loses precision.
pub fn encode_int64(value : Int64) -> Json {
  Json::string(value.to_string())
}

///|
/// Encode an `Int32` as a JSON number.
pub fn encode_int32(value : Int32) -> Json {
  Json::number(value.to_double())
}

///|
/// Encode a `Double`, representing non-finite IEEE-754 values (`NaN`, `Infinity`, `-Infinity`) as string sentinels.
pub fn encode_double(value : Double) -> Json {
  if value != value {
    Json::string("NaN")
  } else if value == @double.infinity {
    Json::string("Infinity")
  } else if value == @double.neg_infinity {
    Json::string("-Infinity")
  } else {
    Json::number(value)
  }
}

///|
/// Decode a `Double`, supporting finite JSON numbers and `"NaN"` / `"Infinity"` / `"-Infinity"` sentinels.
pub fn expect_double(
  value : Json,
  field~ : String,
) -> Double raise WireDecodeError {
  match value {
    Number(n, ..) => n
    String("NaN") => @double.not_a_number
    String("Infinity") => @double.infinity
    String("-Infinity") => @double.neg_infinity
    _ =>
      raise WireDecodeError::ExpectedDouble(
        field~,
        reason="expected JSON number or non-finite sentinel",
      )
  }
}

///|
/// Deep-clone a `Json` value so no mutable container reference aliases across boundaries.
pub fn clone_json(value : Json) -> Json {
  match value {
    Object(map) => {
      let copy : Map[String, Json] = Map([])
      for k, v in map {
        copy[k] = clone_json(v)
      }
      Json::object(copy)
    }
    Array(items) => Json::array(items.map(clone_json))
    _ => value
  }
}
