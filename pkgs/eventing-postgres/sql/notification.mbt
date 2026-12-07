///|
/// Parse failure raised when decoding a compact PostgreSQL `pg_notify` event payload into an
/// `EventNotification`.
#derive(Eq, Debug)
pub suberror EventNotificationError {
  /// The notification payload is not valid JSON.
  InvalidJson(input~ : String, reason~ : String)
  /// The notification payload JSON value is not a JSON object.
  ExpectedJsonObject(input~ : String)
  /// A required field is absent from the notification JSON object.
  MissingField(field~ : String)
  /// A notification field has an unexpected JSON type or non-integral numeric value.
  InvalidFieldType(field~ : String, expected~ : String)
  /// The `stream_id` field failed `@eventing.StreamId` domain parsing.
  InvalidStreamId(input~ : String, error~ : @eventing.StreamIdError)
  /// The `stream_type` field failed `@eventing.StreamType` domain parsing.
  InvalidStreamType(input~ : String, error~ : @eventing.StreamTypeError)
  /// The `last_seq_id` field failed `@eventing.GlobalPosition` domain parsing.
  InvalidGlobalPosition(value~ : Int64, error~ : @eventing.GlobalPositionError)
  /// The `event_count` field failed `@eventing.BatchSize` domain parsing.
  InvalidEventCount(value~ : Int32, error~ : @eventing.BatchSizeError)
}

///|
/// Typed domain representation of the compact JSON wake-up payload emitted by transactional
/// `pg_notify` calls on committed appends.
///
/// Carries only stream routing metadata and the highest committed `GlobalPosition` (never full
/// event payloads), keeping every notification well below PostgreSQL's 8000-byte `NOTIFY` limit.
#derive(Eq, Debug)
pub struct EventNotification {
  priv stream_id : @eventing.StreamId
  priv stream_type : @eventing.StreamType?
  priv last_global_position : @eventing.GlobalPosition
  priv event_count : @eventing.BatchSize
}

///|
/// Construct an immutable `EventNotification` from validated domain values.
pub fn EventNotification::EventNotification(
  stream_id~ : @eventing.StreamId,
  stream_type~ : @eventing.StreamType? = None,
  last_global_position~ : @eventing.GlobalPosition,
  event_count~ : @eventing.BatchSize,
) -> EventNotification {
  EventNotification::{
    stream_id,
    stream_type,
    last_global_position,
    event_count,
  }
}

///|
/// Return the validated `@eventing.StreamId` that received the committed append.
pub fn EventNotification::stream_id(
  self : EventNotification,
) -> @eventing.StreamId {
  self.stream_id
}

///|
/// Return the optional `@eventing.StreamType` of the appended stream.
pub fn EventNotification::stream_type(
  self : EventNotification,
) -> @eventing.StreamType? {
  self.stream_type
}

///|
/// Return the highest committed `@eventing.GlobalPosition` (`seq_id`) assigned by the append.
pub fn EventNotification::last_global_position(
  self : EventNotification,
) -> @eventing.GlobalPosition {
  self.last_global_position
}

///|
/// Return the number of events persisted in the committed append batch (`>= 1`).
pub fn EventNotification::event_count(
  self : EventNotification,
) -> @eventing.BatchSize {
  self.event_count
}

///|
/// Parse an exact signed 64-bit integer from a JSON number representation (`repr` when preserved
/// by `@json.parse`, falling back to exact whole-number `Double` conversion).
fn parse_json_int64_field(
  field : String,
  value : Json,
) -> Int64 raise EventNotificationError {
  match value {
    Number(n, repr~) =>
      match repr {
        Some(text) => parse_exact_decimal_int64(field, text)
        None => {
          if n.is_nan() || n.is_inf() || n.floor() != n {
            raise EventNotificationError::InvalidFieldType(
              field~,
              expected="integer",
            )
          }
          // Reject values outside the exact IEEE-754 integer range when no repr is present.
          if n < -9007199254740992.0 || n > 9007199254740992.0 {
            raise EventNotificationError::InvalidFieldType(
              field~,
              expected="exact 64-bit integer",
            )
          }
          n.to_int64()
        }
      }
    _ =>
      raise EventNotificationError::InvalidFieldType(field~, expected="integer")
  }
}

///|
/// Parse an exact signed 64-bit decimal integer string without fractional or exponent syntax.
fn parse_exact_decimal_int64(
  field : String,
  text : String,
) -> Int64 raise EventNotificationError {
  if text.is_empty() {
    raise EventNotificationError::InvalidFieldType(field~, expected="integer")
  }
  let mut idx = 0
  let mut negative = false
  if text[0].to_int() == 45 {
    negative = true
    idx = 1
  }
  if idx >= text.length() {
    raise EventNotificationError::InvalidFieldType(field~, expected="integer")
  }
  let max_pos_u : UInt64 = 9223372036854775807UL
  let max_neg_u : UInt64 = 9223372036854775808UL
  let limit = if negative { max_neg_u } else { max_pos_u }
  let mut acc : UInt64 = 0UL
  for i in idx..<text.length() {
    let code = text[i].to_int()
    if code < 48 || code > 57 {
      raise EventNotificationError::InvalidFieldType(field~, expected="integer")
    }
    let digit = (code - 48).to_uint64()
    if acc > (limit - digit) / 10UL {
      raise EventNotificationError::InvalidFieldType(
        field~,
        expected="64-bit integer",
      )
    }
    acc = acc * 10UL + digit
  }
  if negative {
    if acc == max_neg_u {
      -9223372036854775807L - 1L
    } else {
      -acc.reinterpret_as_int64()
    }
  } else {
    acc.reinterpret_as_int64()
  }
}

///|
/// Parse a compact PostgreSQL `pg_notify` JSON string into a validated `EventNotification`.
///
/// Expects a JSON object containing:
/// - `"stream_id"`: non-empty string valid for `@eventing.StreamId`
/// - `"stream_type"`: optional string valid for `@eventing.StreamType`, or `null` / omitted
/// - `"last_seq_id"`: positive 64-bit integer valid for `@eventing.GlobalPosition`
/// - `"event_count"`: positive 32-bit integer valid for `@eventing.BatchSize`
pub fn EventNotification::parse_json(
  payload : String,
) -> EventNotification raise EventNotificationError {
  let parsed = @json.parse(payload) catch {
    err =>
      raise EventNotificationError::InvalidJson(
        input=payload,
        reason=@debug.to_string(err),
      )
  }
  let fields = match parsed {
    Object(map) => map
    _ => raise EventNotificationError::ExpectedJsonObject(input=payload)
  }
  let stream_id_raw = match fields.get("stream_id") {
    None => raise EventNotificationError::MissingField(field="stream_id")
    Some(String(s)) => s
    Some(_) =>
      raise EventNotificationError::InvalidFieldType(
        field="stream_id",
        expected="string",
      )
  }
  let stream_id = @eventing.StreamId(stream_id_raw) catch {
    error =>
      raise EventNotificationError::InvalidStreamId(input=stream_id_raw, error~)
  }
  let stream_type : @eventing.StreamType? = match fields.get("stream_type") {
    None | Some(Null) => None
    Some(String(s)) => {
      let parsed_type = @eventing.StreamType(s) catch {
        error =>
          raise EventNotificationError::InvalidStreamType(input=s, error~)
      }
      Some(parsed_type)
    }
    Some(_) =>
      raise EventNotificationError::InvalidFieldType(
        field="stream_type",
        expected="string or null",
      )
  }
  let raw_seq_id = match fields.get("last_seq_id") {
    None => raise EventNotificationError::MissingField(field="last_seq_id")
    Some(v) => parse_json_int64_field("last_seq_id", v)
  }
  let last_global_position = @eventing.GlobalPosition(raw_seq_id) catch {
    error =>
      raise EventNotificationError::InvalidGlobalPosition(
        value=raw_seq_id,
        error~,
      )
  }
  let raw_event_count_i64 = match fields.get("event_count") {
    None => raise EventNotificationError::MissingField(field="event_count")
    Some(v) => parse_json_int64_field("event_count", v)
  }
  let max_i32 : Int64 = 2147483647L
  let min_i32 : Int64 = -2147483648L
  if raw_event_count_i64 < min_i32 || raw_event_count_i64 > max_i32 {
    raise EventNotificationError::InvalidFieldType(
      field="event_count",
      expected="32-bit integer",
    )
  }
  let raw_event_count = raw_event_count_i64.to_int()
  let event_count = @eventing.BatchSize(raw_event_count) catch {
    error =>
      raise EventNotificationError::InvalidEventCount(
        value=raw_event_count,
        error~,
      )
  }
  EventNotification::{
    stream_id,
    stream_type,
    last_global_position,
    event_count,
  }
}

///|
/// Serialize this `EventNotification` into the exact compact JSON format emitted by
/// `append_events` and deferred `pg_notify` calls.
pub fn EventNotification::to_json_string(self : EventNotification) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"stream_id\":")
  sb.write_string(Json::string(self.stream_id.as_string()).stringify())
  sb.write_string(",\"stream_type\":")
  match self.stream_type {
    Some(st) => sb.write_string(Json::string(st.as_string()).stringify())
    None => sb.write_string("null")
  }
  sb.write_string(",\"last_seq_id\":")
  sb.write_string(self.last_global_position.to_int64().to_string())
  sb.write_string(",\"event_count\":")
  sb.write_string(self.event_count.to_int().to_string())
  sb.write_char('}')
  sb.to_string()
}
