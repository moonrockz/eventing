///|
test "encode_event_line and decode_event_line round-trip externally tagged JSON and Binary payloads with full Int64 precision" {
  let corr = @eventing.CorrelationId("corr-1")
  let caus = @eventing.CausationId("caus-2")
  let meta = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(corr))
    .with_causation_id(Some(caus))
    .with_custom("actor", "agent-7")
    .with_custom("nul_val", "a\u{00}b\nc")

  let json_evt = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-json-1"),
    stream_id=@eventing.StreamId("session/Agent:42"),
    stream_type=@eventing.StreamType("agent_session"),
    stream_version=@eventing.StreamVersion(@int64.MAX_VALUE),
    global_position=@eventing.GlobalPosition(@int64.MAX_VALUE - 1L),
    event_type=@eventing.EventType("session.started.v1"),
    schema_version=@eventing.SchemaVersion(2),
    recorded_at=@eventing.Timestamp(@int64.MAX_VALUE - 2L),
    metadata=meta,
    data=@eventing.Payload::Json({
      "model": "gemini",
      "multiline": "line1\nline2\u{00}end",
    }),
  )

  let encoded_json = @core.encode_event_line(json_evt)
  // Must be single-line UTF-8 with no unescaped newlines and externally tagged payload.
  assert_false(encoded_json.contains("\n"))
  assert_false(encoded_json.contains("\r"))
  assert_true(encoded_json.contains("\"payload\":{\"json\":"))
  assert_true(encoded_json.contains("9223372036854775807"))
  assert_false(encoded_json.contains("\"batch\""))

  let decoded_json = @core.decode_event_line(encoded_json)
  assert_eq(decoded_json.event(), json_evt)
  assert_eq(decoded_json.batch(), None)

  // Binary payload with arbitrary bytes and multi-event batch framing.
  let raw_bytes = Bytes::from_array([
    b'\x00', b'\x01', b'\x7F', b'\xFE', b'\xFF',
  ])
  let bin_evt = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-bin-2"),
    stream_id=@eventing.StreamId("session/Agent:42"),
    stream_version=@eventing.StreamVersion(2L),
    global_position=@eventing.GlobalPosition(2L),
    event_type=@eventing.EventType("tool.blob.v1"),
    recorded_at=@eventing.Timestamp(1_700_000_000_000L),
    data=@eventing.Payload::Binary(
      raw_bytes,
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
  )
  let bp = @core.BatchPosition(index=0, size=2)
  let encoded_bin = @core.encode_event_line(bin_evt, batch=bp)
  assert_true(encoded_bin.contains("\"payload\":{\"binary\":"))
  assert_true(encoded_bin.contains("\"batch\":{\"index\":0,\"size\":2}"))
  // Optional empty metadata and None stream_type omitted.
  assert_false(encoded_bin.contains("\"metadata\""))
  assert_false(encoded_bin.contains("\"stream_type\""))

  let decoded_bin = @core.decode_event_line(encoded_bin)
  assert_eq(decoded_bin.event(), bin_evt)
  assert_eq(decoded_bin.batch(), Some(bp))
}

///|
test "decode_event_line rejects empty, unknown, and ambiguous externally tagged payload unions" {
  let base_prefix = "{\"v\":1,\"global_position\":1,\"stream_id\":\"s1\",\"stream_version\":1,\"event_id\":\"e1\",\"event_type\":\"t1\",\"schema_version\":1,\"recorded_at\":1,\"payload\":"

  // Empty payload object {}
  assert_true(
    try {
      ignore(@core.decode_event_line("\{base_prefix}{}}"))
      false
    } catch {
      @core.JsonlFormatError::InvalidPayloadUnion(..) => true
      _ => false
    },
  )

  // Both json and binary keys present
  assert_true(
    try {
      ignore(
        @core.decode_event_line(
          "\{base_prefix}{\"json\":1,\"binary\":{\"content_type\":\"a/b\",\"data_base64\":\"\"}}}",
        ),
      )
      false
    } catch {
      @core.JsonlFormatError::InvalidPayloadUnion(..) => true
      _ => false
    },
  )

  // Unknown tag key
  assert_true(
    try {
      ignore(@core.decode_event_line("\{base_prefix}{\"xml\":\"<a/>\"}}"))
      false
    } catch {
      @core.JsonlFormatError::InvalidPayloadUnion(..) => true
      _ => false
    },
  )

  // Unsupported record version
  assert_true(
    try {
      ignore(
        @core.decode_event_line(
          "{\"v\":99,\"global_position\":1,\"stream_id\":\"s1\",\"stream_version\":1,\"event_id\":\"e1\",\"event_type\":\"t1\",\"schema_version\":1,\"recorded_at\":1,\"payload\":{\"json\":1}}",
        ),
      )
      false
    } catch {
      @core.JsonlFormatError::UnsupportedRecordVersion(
        found=99,
        max_supported=1,
      ) => true
      _ => false
    },
  )
}

///|
test "manifest, checkpoint, and snapshot codecs round-trip cleanly" {
  let manifest = @core.StoreManifest(layout=@core.JsonlLayout::PerStream)
  let m_json = @core.encode_manifest(manifest)
  assert_eq(m_json, "{\"format_version\":1,\"layout\":\"per_stream\"}")
  assert_eq(@core.decode_manifest(m_json), manifest)

  let cp = @core.CheckpointRecord(
    projection_name=@eventing.ProjectionName("session-audit"),
    global_position=@eventing.GlobalPosition(@int64.MAX_VALUE),
    updated_at=@eventing.Timestamp(1_733_600_000_000L),
  )
  let cp_json = @core.encode_checkpoint(cp)
  assert_eq(@core.decode_checkpoint(cp_json), cp)

  let snap_json_val = @eventing.Snapshot(
    stream_id=@eventing.StreamId("session-1"),
    stream_version=@eventing.StreamVersion(50L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Json(
      @json.Json::object(Map([("ok", @json.Json::boolean(true))])),
    ),
    recorded_at=@eventing.Timestamp(1_733_600_000_000L),
  )
  let sj = @core.encode_snapshot(snap_json_val)
  assert_true(sj.contains("\"payload\":{\"json\":"))
  assert_eq(@core.decode_snapshot(sj), snap_json_val)

  let snap_bin_val = @eventing.Snapshot(
    stream_id=@eventing.StreamId("session-2"),
    stream_version=@eventing.StreamVersion(51L),
    payload=@eventing.Payload::Binary(
      Bytes::from_array([b'\xDE', b'\xAD', b'\xBE', b'\xEF']),
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
    recorded_at=@eventing.Timestamp(1_733_600_000_001L),
  )
  let sb = @core.encode_snapshot(snap_bin_val)
  assert_true(sb.contains("\"payload\":{\"binary\":"))
  assert_eq(@core.decode_snapshot(sb), snap_bin_val)
}

///|
test "BatchPosition and StoreManifest smart constructors enforce boundary rules" {
  // Valid BatchPosition boundaries: size == 2 with index == 0 and index == 1.
  let b0 = @core.BatchPosition(index=0, size=2)
  assert_eq(b0.index(), 0)
  assert_eq(b0.size(), 2)
  let b1 = @core.BatchPosition(index=1, size=2)
  assert_eq(b1.index(), 1)
  assert_eq(b1.size(), 2)

  // Invalid BatchPosition boundaries: size < 2, index < 0, index >= size.
  let invalid_batches : Array[(Int32, Int32)] = [
    (0, 1),
    (0, 0),
    (-1, 2),
    (2, 2),
    (3, 2),
  ]
  for pair in invalid_batches {
    let (idx, sz) = pair
    assert_true(
      try {
        ignore(@core.BatchPosition(index=idx, size=sz))
        false
      } catch {
        @core.JsonlFormatError::InvalidBatchFraming(..) => true
        _ => false
      },
    )
  }

  // Valid StoreManifest boundary: format_version == 1.
  let m1 = @core.StoreManifest(
    layout=@core.JsonlLayout::SingleLog,
    format_version=1,
  )
  assert_eq(m1.format_version(), 1)
  assert_eq(m1.layout(), @core.JsonlLayout::SingleLog)

  // Invalid StoreManifest boundaries: format_version <= 0.
  for bad_ver in [0, -1] {
    assert_true(
      try {
        ignore(
          @core.StoreManifest(
            layout=@core.JsonlLayout::SingleLog,
            format_version=bad_ver,
          ),
        )
        false
      } catch {
        @core.JsonlFormatError::InvalidField(field="format_version", ..) => true
        _ => false
      },
    )
  }
}
