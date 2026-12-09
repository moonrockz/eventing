///|
/// Encode common string-identifier validation errors as externally tagged camelCase JSON.
fn encode_string_id_error(
  empty : String?,
  whitespace : String?,
  control : String?,
  too_long : (String, Int32, Int32)?,
) -> Json {
  if empty is Some(input) {
    tag_value("empty", obj([("input", Json::string(input))]))
  } else if whitespace is Some(input) {
    tag_value("surroundingWhitespace", obj([("input", Json::string(input))]))
  } else if control is Some(input) {
    tag_value("controlCharacter", obj([("input", Json::string(input))]))
  } else if too_long is Some((input, max_len, actual_len)) {
    tag_value(
      "tooLong",
      obj([
        ("input", Json::string(input)),
        ("maxLength", encode_int32(max_len)),
        ("actualLength", encode_int32(actual_len)),
      ]),
    )
  } else {
    tag_value("empty", obj([("input", Json::string(""))]))
  }
}

///|
pub fn encode_stream_id_error(err : @eventing.StreamIdError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_stream_type_error(err : @eventing.StreamTypeError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_event_id_error(err : @eventing.EventIdError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_event_type_error(err : @eventing.EventTypeError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_content_type_error(err : @eventing.ContentTypeError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
    InvalidFormat(input~) =>
      tag_value("invalidFormat", obj([("input", Json::string(input))]))
  }
}

///|
pub fn encode_correlation_id_error(err : @eventing.CorrelationIdError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_causation_id_error(err : @eventing.CausationIdError) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_projection_name_error(
  err : @eventing.ProjectionNameError,
) -> Json {
  match err {
    Empty(input~) => encode_string_id_error(Some(input), None, None, None)
    SurroundingWhitespace(input~) =>
      encode_string_id_error(None, Some(input), None, None)
    ControlCharacter(input~) =>
      encode_string_id_error(None, None, Some(input), None)
    TooLong(input~, max_length~, actual_length~) =>
      encode_string_id_error(
        None,
        None,
        None,
        Some((input, max_length, actual_length)),
      )
  }
}

///|
pub fn encode_stream_version_error(err : @eventing.StreamVersionError) -> Json {
  match err {
    NonPositive(value~) =>
      tag_value("nonPositive", obj([("value", encode_int64(value))]))
  }
}

///|
pub fn encode_global_position_error(
  err : @eventing.GlobalPositionError,
) -> Json {
  match err {
    NonPositive(value~) =>
      tag_value("nonPositive", obj([("value", encode_int64(value))]))
  }
}

///|
pub fn encode_snapshot_version_error(
  err : @eventing.SnapshotVersionError,
) -> Json {
  match err {
    NonPositive(value~) =>
      tag_value("nonPositive", obj([("value", encode_int64(value))]))
  }
}

///|
pub fn encode_schema_version_error(err : @eventing.SchemaVersionError) -> Json {
  match err {
    NonPositive(value~) =>
      tag_value("nonPositive", obj([("value", encode_int32(value))]))
  }
}

///|
pub fn encode_batch_size_error(err : @eventing.BatchSizeError) -> Json {
  match err {
    NonPositive(value~) =>
      tag_value("nonPositive", obj([("value", encode_int32(value))]))
  }
}

///|
pub fn encode_retry_policy_error(err : @eventing.RetryPolicyError) -> Json {
  match err {
    NonPositiveMaxAttempts(max_attempts~) =>
      tag_value(
        "nonPositiveMaxAttempts",
        obj([("maxAttempts", encode_int32(max_attempts))]),
      )
  }
}

///|
pub fn encode_snapshot_policy_error(
  err : @eventing.SnapshotPolicyError,
) -> Json {
  match err {
    NonPositiveInterval(interval~) =>
      tag_value(
        "nonPositiveInterval",
        obj([("interval", encode_int32(interval))]),
      )
  }
}

///|
pub fn encode_timestamp_error(err : @eventing.TimestampError) -> Json {
  match err {
    Negative(epoch_millis~) =>
      tag_value("negative", obj([("epochMillis", encode_int64(epoch_millis))]))
    Overflow(base_millis~, delta_millis~) =>
      tag_value(
        "overflow",
        obj([
          ("baseMillis", encode_int64(base_millis)),
          ("deltaMillis", encode_int64(delta_millis)),
        ]),
      )
  }
}

///|
pub fn encode_overflow_error(err : @eventing.OverflowError) -> Json {
  match err {
    MaxValueExceeded(type_name~) =>
      tag_value(
        "maxValueExceeded",
        obj([("typeName", Json::string(type_name))]),
      )
  }
}

///|
pub fn encode_payload_kind(kind : @eventing.PayloadKind) -> Json {
  match kind {
    Json => tag_unit("json")
    Binary => tag_unit("binary")
  }
}

///|
pub fn decode_payload_kind(
  value : Json,
) -> @eventing.PayloadKind raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="PayloadKind")
  expect_unit_payload(payload, context="PayloadKind.\{tag}")
  match tag {
    "json" => @eventing.PayloadKind::Json
    "binary" => @eventing.PayloadKind::Binary
    _ => raise WireDecodeError::InvalidVariant(context="PayloadKind", tag~)
  }
}

///|
pub fn encode_codec_error(err : @eventing.CodecError) -> Json {
  match err {
    UnknownEventType(event_type~) =>
      tag_value(
        "unknownEventType",
        obj([("eventType", Json::string(event_type.as_string()))]),
      )
    PayloadMismatch(event_type~, expected~, actual~) =>
      tag_value(
        "payloadMismatch",
        obj([
          ("eventType", Json::string(event_type.as_string())),
          ("expected", encode_payload_kind(expected)),
          ("actual", encode_payload_kind(actual)),
        ]),
      )
    MalformedPayload(event_type~, reason~) =>
      tag_value(
        "malformedPayload",
        obj([
          ("eventType", Json::string(event_type.as_string())),
          ("reason", Json::string(reason)),
        ]),
      )
    EncodeFailed(reason~) =>
      tag_value("encodeFailed", obj([("reason", Json::string(reason))]))
    UpcastFailed(event_type~, reason~) =>
      tag_value(
        "upcastFailed",
        obj([
          ("eventType", Json::string(event_type.as_string())),
          ("reason", Json::string(reason)),
        ]),
      )
  }
}

///|
pub fn decode_codec_error(
  value : Json,
) -> @eventing.CodecError raise WireDecodeError {
  let (tag, payload) = expect_tagged(value, context="CodecError")
  let map = expect_object(payload, context="CodecError.\{tag}")
  match tag {
    "unknownEventType" => {
      let et = decode_event_type(require_field(map, "eventType"))
      @eventing.CodecError::UnknownEventType(event_type=et)
    }
    "payloadMismatch" => {
      let et = decode_event_type(require_field(map, "eventType"))
      let expected = decode_payload_kind(require_field(map, "expected"))
      let actual = decode_payload_kind(require_field(map, "actual"))
      @eventing.CodecError::PayloadMismatch(event_type=et, expected~, actual~)
    }
    "malformedPayload" => {
      let et = decode_event_type(require_field(map, "eventType"))
      let reason = expect_string(require_field(map, "reason"), field="reason")
      @eventing.CodecError::MalformedPayload(event_type=et, reason~)
    }
    "encodeFailed" => {
      let reason = expect_string(require_field(map, "reason"), field="reason")
      @eventing.CodecError::EncodeFailed(reason~)
    }
    "upcastFailed" => {
      let et = decode_event_type(require_field(map, "eventType"))
      let reason = expect_string(require_field(map, "reason"), field="reason")
      @eventing.CodecError::UpcastFailed(event_type=et, reason~)
    }
    _ => raise WireDecodeError::InvalidVariant(context="CodecError", tag~)
  }
}

///|
pub fn decode_stream_id(
  value : Json,
) -> @eventing.StreamId raise WireDecodeError {
  let raw = expect_string(value, field="streamId")
  @eventing.StreamId(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="streamId",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_stream_type(
  value : Json,
) -> @eventing.StreamType raise WireDecodeError {
  let raw = expect_string(value, field="streamType")
  @eventing.StreamType(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="streamType",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_event_id(value : Json) -> @eventing.EventId raise WireDecodeError {
  let raw = expect_string(value, field="eventId")
  @eventing.EventId(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="eventId",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_event_type(
  value : Json,
) -> @eventing.EventType raise WireDecodeError {
  let raw = expect_string(value, field="eventType")
  @eventing.EventType(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="eventType",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_content_type(
  value : Json,
) -> @eventing.ContentType raise WireDecodeError {
  let raw = expect_string(value, field="contentType")
  @eventing.ContentType(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="contentType",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_correlation_id(
  value : Json,
) -> @eventing.CorrelationId raise WireDecodeError {
  let raw = expect_string(value, field="correlationId")
  @eventing.CorrelationId(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="correlationId",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_causation_id(
  value : Json,
) -> @eventing.CausationId raise WireDecodeError {
  let raw = expect_string(value, field="causationId")
  @eventing.CausationId(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="causationId",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_projection_name(
  value : Json,
) -> @eventing.ProjectionName raise WireDecodeError {
  let raw = expect_string(value, field="projectionName")
  @eventing.ProjectionName(raw) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="projectionName",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_stream_version(
  value : Json,
) -> @eventing.StreamVersion raise WireDecodeError {
  let n = expect_int64(value, field="streamVersion")
  @eventing.StreamVersion(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="streamVersion",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_global_position(
  value : Json,
) -> @eventing.GlobalPosition raise WireDecodeError {
  let n = expect_int64(value, field="globalPosition")
  @eventing.GlobalPosition(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="globalPosition",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_snapshot_version(
  value : Json,
) -> @eventing.SnapshotVersion raise WireDecodeError {
  let n = expect_int64(value, field="snapshotVersion")
  @eventing.SnapshotVersion(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="snapshotVersion",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_schema_version(
  value : Json,
) -> @eventing.SchemaVersion raise WireDecodeError {
  let n = expect_int32(value, field="schemaVersion")
  @eventing.SchemaVersion(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="schemaVersion",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_batch_size(
  value : Json,
) -> @eventing.BatchSize raise WireDecodeError {
  let n = expect_int32(value, field="batchSize")
  @eventing.BatchSize(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="batchSize",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_retry_policy(
  value : Json,
) -> @eventing.RetryPolicy raise WireDecodeError {
  let n = expect_int32(value, field="maxAttempts")
  @eventing.RetryPolicy(max_attempts=n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="maxAttempts",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}

///|
pub fn decode_timestamp(
  value : Json,
) -> @eventing.Timestamp raise WireDecodeError {
  let n = expect_int64(value, field="timestamp")
  @eventing.Timestamp(n) catch {
    err =>
      raise WireDecodeError::InvalidDomainValue(
        field="timestamp",
        reason=Debug::to_repr(err).to_string(),
      )
  }
}
