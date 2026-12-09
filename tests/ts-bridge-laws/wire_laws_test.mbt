///|
/// Four-target property-based wire codec and golden-vector laws (`wasm`, `wasm-gc`, `js`, `native`).

///|
let id_alphabet : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', '0', '1', '2', '3', '-', '_', '.',
]

///|
fn gen_id_string(size : Int32, rng : @quickcheck.RandomState) -> String {
  let len = if size <= 0 {
    1
  } else {
    1 + rng.next_positive_int() % (if size > 24 { 24 } else { size })
  }
  let buf = StringBuilder()
  for _ in 0..<len {
    let idx = rng.next_positive_int() % id_alphabet.length()
    buf.write_char(id_alphabet[idx])
  }
  buf.to_string()
}

///|
fn gen_bytes(size : Int32, rng : @quickcheck.RandomState) -> Bytes {
  let cap = if size <= 0 { 1 } else if size > 32 { 32 } else { size }
  let len = rng.next_positive_int() % (cap + 1)
  Bytes::makei(len, _ => (rng.next_positive_int() % 256).to_byte())
}

///|
#derive(Debug)
priv struct ArbInt64 {
  value : Int64
}

///|
impl @quickcheck.Arbitrary for ArbInt64 with fn arbitrary(_size, rng) {
  let mode = rng.next_positive_int() % 8
  let value : Int64 = match mode {
    0 => @int64.MIN_VALUE
    1 => @int64.MAX_VALUE
    2 => 0L
    3 => -1L
    4 => 1L
    5 => 9_007_199_254_740_993L
    6 => -9_007_199_254_740_993L
    _ => rng.next_uint64().reinterpret_as_int64()
  }
  { value, }
}

///|
impl @quickcheck.Shrink for ArbInt64 with fn shrink(self) {
  let out : Array[ArbInt64] = []
  if self.value != 0L {
    out.push({ value: 0L, })
    out.push({ value: self.value / 2L, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct ArbInt32 {
  value : Int32
}

///|
impl @quickcheck.Arbitrary for ArbInt32 with fn arbitrary(_size, rng) {
  let mode = rng.next_positive_int() % 6
  let value : Int32 = match mode {
    0 => @int.MIN_VALUE
    1 => @int.MAX_VALUE
    2 => 0
    3 => -1
    4 => 1
    _ => rng.next_int()
  }
  { value, }
}

///|
impl @quickcheck.Shrink for ArbInt32 with fn shrink(self) {
  let out : Array[ArbInt32] = []
  if self.value != 0 {
    out.push({ value: 0, })
    out.push({ value: self.value / 2, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct ArbWireEnvelope {
  stream_id : String
  stream_type : String?
  event_id : String
  event_type : String
  stream_version : Int64
  global_position : Int64
  schema_version : Int32
  recorded_at : Int64
  is_binary : Bool
  raw_bytes : Bytes
  include_proto : Bool
  custom_val : String
  expected_mode : Int32
}

///|
impl @quickcheck.Arbitrary for ArbWireEnvelope with fn arbitrary(size, rng) {
  let stream_id = gen_id_string(size, rng)
  let stream_type = if rng.next_positive_int() % 2 == 0 {
    Some(gen_id_string(size, rng))
  } else {
    None
  }
  let event_id = gen_id_string(size, rng)
  let event_type = gen_id_string(size, rng)
  let sv_raw = rng
    .next_uint64(limit=9_007_199_254_740_999UL)
    .reinterpret_as_int64()
  let stream_version = if sv_raw <= 0L { 1L } else { sv_raw }
  let gp_raw = rng
    .next_uint64(limit=9_223_372_036_854_775_807UL)
    .reinterpret_as_int64()
  let global_position = if gp_raw <= 0L { 1L } else { gp_raw }
  let schema_version = 1 + rng.next_positive_int() % 50
  let recorded_at = rng
    .next_uint64(limit=2_000_000_000_000UL)
    .reinterpret_as_int64()
  let is_binary = rng.next_positive_int() % 2 == 0
  let raw_bytes = gen_bytes(size, rng)
  let include_proto = rng.next_positive_int() % 2 == 0
  let custom_val = gen_id_string(size, rng)
  let expected_mode = rng.next_positive_int() % 4
  {
    stream_id,
    stream_type,
    event_id,
    event_type,
    stream_version,
    global_position,
    schema_version,
    recorded_at,
    is_binary,
    raw_bytes,
    include_proto,
    custom_val,
    expected_mode,
  }
}

///|
impl @quickcheck.Shrink for ArbWireEnvelope with fn shrink(_self) {
  [].iter()
}

///|
#derive(Debug)
priv struct ArbAdapterEnums {
  idb_durability : Int32
  idb_binary : Bool
  idb_bytes : Bytes
  idb_delete : Bool
  jsonl_layout : Int32
  jsonl_sync : Int32
  jsonl_recovery : Int32
}

///|
impl @quickcheck.Arbitrary for ArbAdapterEnums with fn arbitrary(size, rng) {
  {
    idb_durability: rng.next_positive_int() % 3,
    idb_binary: rng.next_positive_int() % 2 == 0,
    idb_bytes: gen_bytes(size, rng),
    idb_delete: rng.next_positive_int() % 2 == 0,
    jsonl_layout: rng.next_positive_int() % 2,
    jsonl_sync: rng.next_positive_int() % 3,
    jsonl_recovery: rng.next_positive_int() % 2,
  }
}

///|
impl @quickcheck.Shrink for ArbAdapterEnums with fn shrink(_self) {
  [].iter()
}

///|
test "law: Int64 decimal wire codec round-trips across full 64-bit signed range" {
  @expect.for_all(
    (sample : ArbInt64) => {
      let encoded = @wire.encode_int64(sample.value)
      let decoded = @wire.expect_int64(encoded, field="v")
      @expect.expect(decoded).to_equal(sample.value)
    },
    count=120,
    max_size=64,
    seed=2026120901UL,
  )
}

///|
test "law: Int32 wire codec round-trips across full 32-bit signed range" {
  @expect.for_all(
    (sample : ArbInt32) => {
      let encoded = @wire.encode_int32(sample.value)
      let decoded = @wire.expect_int32(encoded, field="v")
      @expect.expect(decoded).to_equal(sample.value)
    },
    count=120,
    max_size=64,
    seed=2026120902UL,
  )
}

///|
test "law: core wire codecs round-trip ExpectedVersion, Payload, Metadata (__proto__), StoredEvent, AppendResult, and Snapshot" {
  @expect.for_all(
    (sample : ArbWireEnvelope) => {
      let sid = @eventing.StreamId(sample.stream_id)
      let st = match sample.stream_type {
        Some(s) => Some(@eventing.StreamType(s))
        None => None
      }
      let eid = @eventing.EventId(sample.event_id)
      let et = @eventing.EventType(sample.event_type)
      let sv = @eventing.StreamVersion(sample.stream_version)
      let gp = @eventing.GlobalPosition(sample.global_position)
      let schema = @eventing.SchemaVersion(sample.schema_version)
      let ts = @eventing.Timestamp(sample.recorded_at)

      let expected : @eventing.ExpectedVersion = match sample.expected_mode {
        0 => Any
        1 => NoStream
        2 => StreamExists
        _ => Exact(sv)
      }
      @expect.expect(
        @wire.decode_expected_version(@wire.encode_expected_version(expected)),
      ).to_equal(expected)

      let mut meta = @eventing.EventMetadata::empty().with_custom(
        "tenant",
        sample.custom_val,
      )
      if sample.include_proto {
        meta = meta.with_custom("__proto__", "safe-prop")
      }
      @expect.expect(@wire.decode_metadata(@wire.encode_metadata(meta))).to_equal(
        meta,
      )

      let ct = @eventing.ContentType("application/octet-stream")
      let payload = if sample.is_binary {
        @eventing.Payload::Binary(sample.raw_bytes, content_type=ct)
      } else {
        @eventing.Payload::Json(
          @wire.obj([("k", Json::string(sample.custom_val))]),
        )
      }
      let p_blobs = @wire.BlobTable::new()
      let p_json = @wire.encode_payload(payload, p_blobs)
      let decoded_payload = @wire.decode_payload(p_json, p_blobs)
      @expect.expect(decoded_payload).to_equal(payload)

      let stored = @eventing.StoredEvent(
        event_id=eid,
        stream_id=sid,
        stream_type?=st,
        stream_version=sv,
        global_position=gp,
        event_type=et,
        schema_version=schema,
        recorded_at=ts,
        metadata=meta,
        data=payload,
      )
      let se_blobs = @wire.BlobTable::new()
      let se_json = @wire.encode_stored_event(stored, se_blobs)
      @expect.expect(@wire.decode_stored_event(se_json, se_blobs)).to_equal(
        stored,
      )

      let append_res = @eventing.AppendResult(
        stream_id=sid,
        next_expected_version=Some(sv),
        last_global_position=Some(gp),
        recorded_events=[stored],
      )
      let ar_blobs = @wire.BlobTable::new()
      let ar_json = @wire.encode_append_result(append_res, ar_blobs)
      @expect.expect(@wire.decode_append_result(ar_json, ar_blobs)).to_equal(
        append_res,
      )

      let snap = @eventing.Snapshot(
        stream_id=sid,
        stream_version=sv,
        schema_version=schema,
        payload~,
        recorded_at=ts,
      )
      let sn_blobs = @wire.BlobTable::new()
      let sn_json = @wire.encode_snapshot(snap, sn_blobs)
      @expect.expect(@wire.decode_snapshot(sn_json, sn_blobs)).to_equal(snap)
    },
    count=80,
    max_size=32,
    seed=2026120903UL,
  )
}

///|
test "law: four-target IndexedDB and JSONL adapter wire codecs round-trip losslessly" {
  @expect.for_all(
    (sample : ArbAdapterEnums) => {
      let dur : @idb_core.IdbDurability = match sample.idb_durability {
        0 => Strict
        1 => Relaxed
        _ => Default
      }
      @expect.expect(
        @idb_wire.decode_durability(@idb_wire.encode_durability(dur)),
      ).to_equal(dur)

      let store_name = @idb_core.ObjectStoreName("balances")
      let proj_val : @idb_core.IdbProjectionValue = if sample.idb_binary {
        Binary(sample.idb_bytes)
      } else {
        Json(@wire.obj([("ok", Json::boolean(true))]))
      }
      let pv_blobs = @wire.BlobTable::new()
      let pv_json = @idb_wire.encode_projection_value(proj_val, pv_blobs)
      @expect.expect(@idb_wire.decode_projection_value(pv_json, pv_blobs)).to_equal(
        proj_val,
      )

      let op : @idb_core.IdbProjectionOp = if sample.idb_delete {
        Delete(store=store_name, key="k-1")
      } else {
        Put(store=store_name, key="k-1", value=proj_val)
      }
      let op_blobs = @wire.BlobTable::new()
      let op_json = @idb_wire.encode_projection_op(op, op_blobs)
      @expect.expect(@idb_wire.decode_projection_op(op_json, op_blobs)).to_equal(
        op,
      )

      let layout : @jsonl_core.JsonlLayout = if sample.jsonl_layout == 0 {
        SingleLog
      } else {
        PerStream
      }
      @expect.expect(
        @jsonl_wire.decode_layout(@jsonl_wire.encode_layout(layout)),
      ).to_equal(layout)

      let sync : @jsonl_core.SyncPolicy = match sample.jsonl_sync {
        0 => NoSync
        1 => Data
        _ => Full
      }
      @expect.expect(
        @jsonl_wire.decode_sync_policy(@jsonl_wire.encode_sync_policy(sync)),
      ).to_equal(sync)

      let recovery : @jsonl_core.RecoveryPolicy = if sample.jsonl_recovery == 0 {
        RepairTornTail
      } else {
        Strict
      }
      @expect.expect(
        @jsonl_wire.decode_recovery_policy(
          @jsonl_wire.encode_recovery_policy(recovery),
        ),
      ).to_equal(recovery)
    },
    count=80,
    max_size=32,
    seed=2026120904UL,
  )
}

///|
test "law: wire rejects out-of-range Int64 decimals and non-integer Int32 values" {
  let bad_i64 : ReadOnlyArray[String] = [
    "", " ", "+1", "-0", "01", "9223372036854775808", "-9223372036854775809", "1e5",
    "abc",
  ]
  for raw in bad_i64 {
    let rejected = try {
      ignore(@wire.parse_int64_decimal(raw, field="n"))
      false
    } catch {
      @wire.WireDecodeError::ExpectedInt64(_) => true
      _ => false
    }
    assert_true(rejected)
  }

  let bad_i32 : ReadOnlyArray[Json] = [
    Json::number(1.5),
    Json::number(2147483648.0),
    Json::number(-2147483649.0),
    Json::string("42"),
    Json::null(),
  ]
  for raw in bad_i32 {
    let rejected = try {
      ignore(@wire.expect_int32(raw, field="n"))
      false
    } catch {
      @wire.WireDecodeError::ExpectedInt32(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "golden vectors: every core, IndexedDB, and JSONL vector matches wire codecs across all four targets" {
  let parsed = @wire.parse_json(@wire.golden_vectors_json)
  let root = @wire.expect_object(parsed, context="vectors.json")

  // wireVersion & unitOk
  assert_eq(
    @wire.expect_int32(
      @wire.require_field(root, "wireVersion"),
      field="wireVersion",
    ),
    @wire.wire_version,
  )
  assert_eq(
    @wire.WireReply::ok_unit().json,
    @wire.require_field(root, "unitOk").stringify(),
  )

  // expectedVersions
  let evs = @wire.expect_object(
    @wire.require_field(root, "expectedVersions"),
    context="expectedVersions",
  )
  for _, v in evs {
    assert_eq(
      @wire.encode_expected_version(@wire.decode_expected_version(v)),
      v,
    )
  }

  // readDirections
  let dirs = @wire.expect_object(
    @wire.require_field(root, "readDirections"),
    context="readDirections",
  )
  for _, v in dirs {
    assert_eq(@wire.encode_read_direction(@wire.decode_read_direction(v)), v)
  }

  // readStreamOptions & readAllOptions
  let rso = @wire.require_field(root, "readStreamOptions")
  assert_eq(
    @wire.encode_read_stream_options(@wire.decode_read_stream_options(rso)),
    rso,
  )
  let rao = @wire.require_field(root, "readAllOptions")
  assert_eq(
    @wire.encode_read_all_options(@wire.decode_read_all_options(rao)),
    rao,
  )

  // payloads
  let blobs = @wire.BlobTable::from_blobs([b"\xde\xad\xbe\xef"])
  let payloads = @wire.expect_object(
    @wire.require_field(root, "payloads"),
    context="payloads",
  )
  for _, v in payloads {
    let out_b = @wire.BlobTable::new()
    assert_eq(@wire.encode_payload(@wire.decode_payload(v, blobs), out_b), v)
  }

  // metadata
  let meta_json = @wire.require_field(root, "metadata")
  assert_eq(@wire.encode_metadata(@wire.decode_metadata(meta_json)), meta_json)

  // storedEvent, appendResult, snapshot
  let se_json = @wire.require_field(root, "storedEvent")
  assert_eq(
    @wire.encode_stored_event(
      @wire.decode_stored_event(se_json, blobs),
      @wire.BlobTable::new(),
    ),
    se_json,
  )
  let ar_json = @wire.require_field(root, "appendResult")
  assert_eq(
    @wire.encode_append_result(
      @wire.decode_append_result(ar_json, blobs),
      @wire.BlobTable::new(),
    ),
    ar_json,
  )
  let sn_json = @wire.require_field(root, "snapshot")
  assert_eq(
    @wire.encode_snapshot(
      @wire.decode_snapshot(sn_json, blobs),
      @wire.BlobTable::new(),
    ),
    sn_json,
  )

  // snapshotPolicies
  let policies = @wire.expect_object(
    @wire.require_field(root, "snapshotPolicies"),
    context="snapshotPolicies",
  )
  for _, v in policies {
    assert_eq(@wire.encode_snapshot_policy(@wire.decode_snapshot_policy(v)), v)
  }

  // primitiveErrors
  let prim_errs = @wire.expect_object(
    @wire.require_field(root, "primitiveErrors"),
    context="primitiveErrors",
  )
  let sid_err_json : Json = try {
    ignore(@eventing.StreamId(""))
    Json::null()
  } catch {
    err => @wire.encode_stream_id_error(err)
  }
  assert_eq(sid_err_json, @wire.require_field(prim_errs, "streamIdEmpty"))
  let sv_err_json : Json = try {
    ignore(@eventing.StreamVersion(0L))
    Json::null()
  } catch {
    err => @wire.encode_stream_version_error(err)
  }
  assert_eq(
    sv_err_json,
    @wire.require_field(prim_errs, "streamVersionNonPositive"),
  )
  let ts_err_json : Json = try {
    ignore(@eventing.Timestamp(-1L))
    Json::null()
  } catch {
    err => @wire.encode_timestamp_error(err)
  }
  assert_eq(ts_err_json, @wire.require_field(prim_errs, "timestampNegative"))
  let bs_err_json : Json = try {
    ignore(@eventing.BatchSize(0))
    Json::null()
  } catch {
    err => @wire.encode_batch_size_error(err)
  }
  assert_eq(bs_err_json, @wire.require_field(prim_errs, "batchSizeNonPositive"))

  // eventStoreErrors & codecErrors
  let es_errs = @wire.expect_object(
    @wire.require_field(root, "eventStoreErrors"),
    context="eventStoreErrors",
  )
  for _, v in es_errs {
    assert_eq(
      @wire.encode_event_store_error(@wire.decode_event_store_error(v)),
      v,
    )
  }
  let codec_errs = @wire.expect_object(
    @wire.require_field(root, "codecErrors"),
    context="codecErrors",
  )
  for _, v in codec_errs {
    assert_eq(@wire.encode_codec_error(@wire.decode_codec_error(v)), v)
  }

  // indexeddb section
  let idb = @wire.expect_object(
    @wire.require_field(root, "indexeddb"),
    context="indexeddb",
  )
  for
    _, v in @wire.expect_object(
      @wire.require_field(idb, "durability"),
      context="durability",
    ) {
    assert_eq(@idb_wire.encode_durability(@idb_wire.decode_durability(v)), v)
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(idb, "projectionValues"),
      context="projectionValues",
    ) {
    assert_eq(
      @idb_wire.encode_projection_value(
        @idb_wire.decode_projection_value(v, blobs),
        @wire.BlobTable::new(),
      ),
      v,
    )
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(idb, "projectionOps"),
      context="projectionOps",
    ) {
    assert_eq(
      @idb_wire.encode_projection_op(
        @idb_wire.decode_projection_op(v, blobs),
        @wire.BlobTable::new(),
      ),
      v,
    )
  }

  // jsonl section
  let jsonl = @wire.expect_object(
    @wire.require_field(root, "jsonl"),
    context="jsonl",
  )
  for
    _, v in @wire.expect_object(
      @wire.require_field(jsonl, "layouts"),
      context="layouts",
    ) {
    assert_eq(@jsonl_wire.encode_layout(@jsonl_wire.decode_layout(v)), v)
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(jsonl, "syncPolicies"),
      context="syncPolicies",
    ) {
    assert_eq(
      @jsonl_wire.encode_sync_policy(@jsonl_wire.decode_sync_policy(v)),
      v,
    )
  }
  for
    _, v in @wire.expect_object(
      @wire.require_field(jsonl, "recoveryPolicies"),
      context="recoveryPolicies",
    ) {
    assert_eq(
      @jsonl_wire.encode_recovery_policy(@jsonl_wire.decode_recovery_policy(v)),
      v,
    )
  }
}
