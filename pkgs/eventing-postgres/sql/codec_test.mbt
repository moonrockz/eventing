///|
test "PgEncodedPayload routes JSON without NUL to jsonb, JSON with NUL to json_raw, and Binary to binary" {
  // Standard JSON (including literal backslash-u-zero-zero-zero-zero text and emoji) uses jsonb.
  let normal_json : @json.Json = {
    "amount": 42,
    "literal": "\\u0000",
    "emoji": "🎉",
  }
  assert_false(@sql.json_contains_nul(normal_json))
  let enc_jsonb = @sql.PgEncodedPayload::from_payload(
    @eventing.Payload::Json(normal_json),
  )
  assert_eq(enc_jsonb.kind(), @sql.PgPayloadKind::Jsonb)
  assert_eq(enc_jsonb.kind().as_string(), "jsonb")
  assert_true(enc_jsonb.data_json() is Some(_))
  assert_eq(enc_jsonb.data_binary(), None)
  assert_eq(enc_jsonb.content_type(), None)
  let dec_jsonb = @sql.decode_pg_payload(
    payload_kind=enc_jsonb.kind().as_string(),
    data_json=enc_jsonb.data_json(),
    data_binary=enc_jsonb.data_binary(),
    content_type=enc_jsonb.content_type(),
  )
  assert_eq(dec_jsonb, @eventing.Payload::Json(normal_json))

  // JSON value containing an actual U+0000 code point routes to json_raw and round-trips losslessly.
  let nul_val_json : @json.Json = { "note": "a\u{00}b", "nested": ["x\u{00}y"] }
  assert_true(@sql.json_contains_nul(nul_val_json))
  let enc_raw = @sql.PgEncodedPayload::from_payload(
    @eventing.Payload::Json(nul_val_json),
  )
  assert_eq(enc_raw.kind(), @sql.PgPayloadKind::JsonRaw)
  assert_eq(enc_raw.kind().as_string(), "json_raw")
  assert_eq(enc_raw.data_json(), None)
  assert_true(enc_raw.data_binary() is Some(_))
  assert_eq(enc_raw.content_type(), None)
  let dec_raw = @sql.decode_pg_payload(
    payload_kind=enc_raw.kind().as_string(),
    data_json=enc_raw.data_json(),
    data_binary=enc_raw.data_binary(),
    content_type=enc_raw.content_type(),
  )
  assert_eq(dec_raw, @eventing.Payload::Json(nul_val_json))

  // JSON object key containing U+0000 also routes to json_raw.
  let key_map : Map[String, @json.Json] = Map([])
  key_map["bad\u{00}key"] = @json.Json::string("ok")
  let nul_key_json = @json.Json::object(key_map)
  assert_true(@sql.json_contains_nul(nul_key_json))
  let enc_key_raw = @sql.PgEncodedPayload::from_payload(
    @eventing.Payload::Json(nul_key_json),
  )
  assert_eq(enc_key_raw.kind(), @sql.PgPayloadKind::JsonRaw)
  let dec_key_raw = @sql.decode_pg_payload(
    payload_kind=enc_key_raw.kind().as_string(),
    data_json=enc_key_raw.data_json(),
    data_binary=enc_key_raw.data_binary(),
    content_type=enc_key_raw.content_type(),
  )
  assert_eq(dec_key_raw, @eventing.Payload::Json(nul_key_json))

  // Binary payload preserves raw bytes (including 0x00 and 0xFF) and ContentType.
  let bytes = Bytes::from_array([b'\x00', b'\x01', b'\x7F', b'\xFF'])
  let ct = @eventing.ContentType("application/octet-stream")
  let bin_payload = @eventing.Payload::Binary(bytes, content_type=ct)
  let enc_bin = @sql.PgEncodedPayload::from_payload(bin_payload)
  assert_eq(enc_bin.kind(), @sql.PgPayloadKind::Binary)
  assert_eq(enc_bin.kind().as_string(), "binary")
  assert_eq(enc_bin.data_json(), None)
  assert_eq(enc_bin.data_binary(), Some(bytes))
  assert_eq(enc_bin.content_type(), Some("application/octet-stream"))
  let dec_bin = @sql.decode_pg_payload(
    payload_kind=enc_bin.kind().as_string(),
    data_json=enc_bin.data_json(),
    data_binary=enc_bin.data_binary(),
    content_type=enc_bin.content_type(),
  )
  assert_eq(dec_bin, bin_payload)
}

///|
test "decode_pg_payload rejects unknown kinds, inconsistent columns, and malformed payloads" {
  let bad_cases : ReadOnlyArray[(String, String?, Bytes?, String?)] = [
    ("unknown", Some("{}"), None, None),
    ("jsonb", None, None, None),
    ("jsonb", Some("{}"), Some(b"x"), None),
    ("jsonb", Some("{}"), None, Some("application/json")),
    ("jsonb", Some("{not-json"), None, None),
    ("json_raw", None, None, None),
    ("json_raw", Some("{}"), Some(b"{}"), None),
    ("json_raw", None, Some(b"{}"), Some("application/json")),
    ("json_raw", None, Some(Bytes::from_array([b'\xFF', b'\xFE'])), None),
    ("json_raw", None, Some(b"{broken"), None),
    ("binary", None, Some(b"abc"), None),
    ("binary", None, None, Some("application/octet-stream")),
    ("binary", Some("{}"), Some(b"abc"), Some("application/octet-stream")),
    ("binary", None, Some(b"abc"), Some("invalid content type")),
  ]
  for entry in bad_cases {
    let (kind, data_json, data_binary, content_type) = entry
    let failed = try {
      ignore(
        @sql.decode_pg_payload(
          payload_kind=kind,
          data_json~,
          data_binary~,
          content_type~,
        ),
      )
      false
    } catch {
      @eventing.EventStoreError::StorageError(_) => true
      _ => false
    }
    assert_true(failed)
  }
}

///|
test "PgEncodedMetadata round-trips standard JSONB metadata and U+0000 metadata_raw fallback" {
  let corr = @eventing.CorrelationId("corr-1")
  let caus = @eventing.CausationId("caus-2")
  let normal_meta = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(corr))
    .with_causation_id(Some(caus))
    .with_custom("tenant", "acme")
    .with_custom("region", "us-central")
  let enc = @sql.PgEncodedMetadata::from_metadata(normal_meta)
  assert_eq(enc.correlation_id(), Some("corr-1"))
  assert_eq(enc.causation_id(), Some("caus-2"))
  assert_eq(enc.metadata_raw(), None)
  let dec = @sql.decode_pg_metadata(
    correlation_id=enc.correlation_id(),
    causation_id=enc.causation_id(),
    metadata_json=enc.metadata_json(),
    metadata_raw=enc.metadata_raw(),
  )
  assert_eq(dec, normal_meta)

  // Custom entry containing U+0000 uses metadata_raw fallback while keeping metadata JSONB valid.
  let nul_meta = normal_meta.with_custom("raw\u{00}k", "val\u{00}1")
  let enc_nul = @sql.PgEncodedMetadata::from_metadata(nul_meta)
  assert_eq(enc_nul.metadata_json(), "{}")
  assert_true(enc_nul.metadata_raw() is Some(_))
  let dec_nul = @sql.decode_pg_metadata(
    correlation_id=enc_nul.correlation_id(),
    causation_id=enc_nul.causation_id(),
    metadata_json=enc_nul.metadata_json(),
    metadata_raw=enc_nul.metadata_raw(),
  )
  assert_eq(dec_nul, nul_meta)
}

///|
test "encode_expected_version and PgAppendStatus::parse map every variant cleanly" {
  assert_eq(
    @sql.encode_expected_version(@eventing.ExpectedVersion::Any),
    ("any", None),
  )
  assert_eq(
    @sql.encode_expected_version(@eventing.ExpectedVersion::NoStream),
    ("no_stream", None),
  )
  assert_eq(
    @sql.encode_expected_version(@eventing.ExpectedVersion::StreamExists),
    ("stream_exists", None),
  )
  assert_eq(
    @sql.encode_expected_version(
      @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(7L)),
    ),
    ("exact", Some(7L)),
  )
  assert_eq(@sql.PgAppendStatus::parse("ok"), Some(@sql.PgAppendStatus::Ok))
  assert_eq(
    @sql.PgAppendStatus::parse("idempotent"),
    Some(@sql.PgAppendStatus::Idempotent),
  )
  assert_eq(
    @sql.PgAppendStatus::parse("conflict"),
    Some(@sql.PgAppendStatus::Conflict),
  )
  assert_eq(
    @sql.PgAppendStatus::parse("archived"),
    Some(@sql.PgAppendStatus::Archived),
  )
  assert_eq(
    @sql.PgAppendStatus::parse("invalid_stream_type"),
    Some(@sql.PgAppendStatus::InvalidStreamType),
  )
  assert_eq(
    @sql.PgAppendStatus::parse("duplicate_event_id"),
    Some(@sql.PgAppendStatus::DuplicateEventId),
  )
  assert_eq(@sql.PgAppendStatus::parse("unexpected"), None)
}
