///|
test "golden vectors round-trip identically across all four targets" {
  let root = @wire.parse_json(@wire.golden_vectors_json)
  let root_map = @wire.expect_object(root, context="golden_vectors")
  assert_eq(
    @wire.expect_int32(
      @wire.require_field(root_map, "wireVersion"),
      field="wireVersion",
    ),
    @wire.wire_version,
  )

  // unitOk
  let unit_ok = @wire.require_field(root_map, "unitOk")
  assert_eq(unit_ok.stringify(), @wire.WireReply::ok_unit().json)

  // ExpectedVersion
  let ev_map = @wire.expect_object(
    @wire.require_field(root_map, "expectedVersions"),
    context="expectedVersions",
  )
  assert_eq(
    @wire.decode_expected_version(@wire.require_field(ev_map, "any")),
    @eventing.ExpectedVersion::Any,
  )
  assert_eq(
    @wire.encode_expected_version(@eventing.ExpectedVersion::Any),
    @wire.require_field(ev_map, "any"),
  )
  assert_eq(
    @wire.decode_expected_version(@wire.require_field(ev_map, "noStream")),
    @eventing.ExpectedVersion::NoStream,
  )
  assert_eq(
    @wire.encode_expected_version(@eventing.ExpectedVersion::NoStream),
    @wire.require_field(ev_map, "noStream"),
  )
  assert_eq(
    @wire.decode_expected_version(@wire.require_field(ev_map, "streamExists")),
    @eventing.ExpectedVersion::StreamExists,
  )
  let exact_large = @wire.decode_expected_version(
    @wire.require_field(ev_map, "exactLarge"),
  )
  assert_eq(
    exact_large,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(9007199254740993L)),
  )
  assert_eq(
    @wire.encode_expected_version(exact_large),
    @wire.require_field(ev_map, "exactLarge"),
  )

  // ReadDirection
  let rd_map = @wire.expect_object(
    @wire.require_field(root_map, "readDirections"),
    context="readDirections",
  )
  assert_eq(
    @wire.decode_read_direction(@wire.require_field(rd_map, "forward")),
    @eventing.ReadDirection::Forward,
  )
  assert_eq(
    @wire.decode_read_direction(@wire.require_field(rd_map, "backward")),
    @eventing.ReadDirection::Backward,
  )

  // Payloads (JSON + Binary sidecar)
  let p_map = @wire.expect_object(
    @wire.require_field(root_map, "payloads"),
    context="payloads",
  )
  let blobs_in = @wire.BlobTable::from_blobs([b"\xde\xad\xbe\xef"])
  let json_payload = @wire.decode_payload(
    @wire.require_field(p_map, "json"),
    blobs_in,
  )
  let bin_payload = @wire.decode_payload(
    @wire.require_field(p_map, "binary"),
    blobs_in,
  )
  let blobs_out = @wire.BlobTable::new()
  assert_eq(
    @wire.encode_payload(json_payload, blobs_out),
    @wire.require_field(p_map, "json"),
  )
  assert_eq(
    @wire.encode_payload(bin_payload, blobs_out),
    @wire.require_field(p_map, "binary"),
  )
  assert_eq(blobs_out.to_readonly_array(), [b"\xde\xad\xbe\xef"])

  // Metadata including __proto__ key
  let meta_json = @wire.require_field(root_map, "metadata")
  let meta = @wire.decode_metadata(meta_json)
  assert_eq(meta.get("__proto__"), Some("safe"))
  assert_eq(meta.get("tenant"), Some("acme"))
  assert_eq(@wire.encode_metadata(meta), meta_json)

  // StoredEvent with >53-bit Int64 streamVersion and Int64::MAX globalPosition
  let se_json = @wire.require_field(root_map, "storedEvent")
  let se = @wire.decode_stored_event(se_json, blobs_in)
  assert_eq(se.stream_version().to_int64(), 9007199254740993L)
  assert_eq(se.global_position().to_int64(), 9223372036854775807L)
  let se_blobs = @wire.BlobTable::new()
  assert_eq(@wire.encode_stored_event(se, se_blobs), se_json)

  // Snapshot with binary payload
  let snap_json = @wire.require_field(root_map, "snapshot")
  let snap = @wire.decode_snapshot(snap_json, blobs_in)
  let snap_blobs = @wire.BlobTable::new()
  assert_eq(@wire.encode_snapshot(snap, snap_blobs), snap_json)
  assert_eq(snap_blobs.to_readonly_array(), [b"\xde\xad\xbe\xef"])

  // EventStoreError variants
  let err_map = @wire.expect_object(
    @wire.require_field(root_map, "eventStoreErrors"),
    context="eventStoreErrors",
  )
  for
    key in [
      "concurrencyConflictNoActual", "concurrencyConflictWithActual", "duplicateEventId",
      "codecError", "invalidStream", "storageError",
    ] {
    let raw = @wire.require_field(err_map, key)
    let decoded = @wire.decode_event_store_error(raw)
    assert_eq(@wire.encode_event_store_error(decoded), raw)
  }

  // CodecError variants
  let codec_map = @wire.expect_object(
    @wire.require_field(root_map, "codecErrors"),
    context="codecErrors",
  )
  for
    key in [
      "unknownEventType", "payloadMismatch", "malformedPayload", "encodeFailed",
      "upcastFailed",
    ] {
    let raw = @wire.require_field(codec_map, key)
    let decoded = @wire.decode_codec_error(raw)
    assert_eq(@wire.encode_codec_error(decoded), raw)
  }
}

///|
fn[T] fails(f : () -> T raise @wire.WireDecodeError) -> Bool {
  (Some(f()) catch { _ => None }) is None
}

///|
test "wire codecs enforce strict Int64, Int32, and externally tagged union laws" {
  let bad_int64s = [
    "", "-", "+1", " 1", "1 ", "1.0", "9223372036854775808", "-9223372036854775809",
    "99999999999999999999", "abc",
  ]
  for raw in bad_int64s {
    assert_true(
      fails(fn() raise @wire.WireDecodeError {
        @wire.parse_int64_decimal(raw, field="n")
      }),
    )
  }

  let valid_int64s = [
    -9223372036854775808L, -1L, 0L, 1L, 9007199254740992L, 9007199254740993L, 9223372036854775807L,
  ]
  for n in valid_int64s {
    assert_eq(@wire.parse_int64_decimal(n.to_string(), field="n"), n)
  }

  // Multi-key or empty object rejected as externally tagged union
  let multi = @wire.obj([("any", @wire.obj([])), ("noStream", @wire.obj([]))])
  assert_true(
    fails(fn() raise @wire.WireDecodeError {
      @wire.decode_expected_version(multi)
    }),
  )
  assert_true(
    fails(fn() raise @wire.WireDecodeError {
      @wire.decode_expected_version(@wire.obj([]))
    }),
  )
  // Non-empty payload on unit variant rejected
  let bad_unit = @wire.obj([
    ("any", @wire.obj([("extra", Json::boolean(true))])),
  ])
  assert_true(
    fails(fn() raise @wire.WireDecodeError {
      @wire.decode_expected_version(bad_unit)
    }),
  )
}

///|
test "BlobTable isolates defensive byte copies and rejects out-of-range indices" {
  let table = @wire.BlobTable::new()
  let idx0 = table.push(b"\x01\x02\x03")
  assert_eq(idx0, 0)
  assert_eq(table.get(0), b"\x01\x02\x03")
  assert_true(fails(fn() raise @wire.WireDecodeError { table.get(-1) }))
  assert_true(fails(fn() raise @wire.WireDecodeError { table.get(1) }))
}
