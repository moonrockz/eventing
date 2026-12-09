///|
/// Non-negative Int64 spanning small values, 2^53 boundaries, and full 63-bit range.
#derive(Debug)
priv struct NonNegInt64(Int64)

///|
impl @quickcheck.Arbitrary for NonNegInt64 with fn arbitrary(_size, rng) {
  let bucket = rng.next_positive_int() % 4
  let v : Int64 = match bucket {
    0 => rng.next_positive_int().to_int64()
    1 =>
      @idb_core.max_indexeddb_schema_version -
      1000L +
      (rng.next_positive_int() % 2001).to_int64()
    2 => {
      let hi = (rng.next_positive_int() & 0x7fff_ffff).to_int64() << 32
      let lo = rng.next_positive_int().to_int64() & 0xffff_ffffL
      hi | lo
    }
    _ => @int64.MAX_VALUE - (rng.next_positive_int() % 10_000).to_int64()
  }
  NonNegInt64(if v < 0L { -v } else { v })
}

///|
impl @quickcheck.Shrink for NonNegInt64 with fn shrink(self) {
  let NonNegInt64(v) = self
  if v > 0L {
    [NonNegInt64(0L), NonNegInt64(v / 2L)].iter()
  } else {
    [].iter()
  }
}

///|
/// Valid positive schema version in 1..=2^53-1.
#derive(Debug)
priv struct ValidSchemaVer(Int64)

///|
impl @quickcheck.Arbitrary for ValidSchemaVer with fn arbitrary(_size, rng) {
  let bucket = rng.next_positive_int() % 3
  let v : Int64 = match bucket {
    0 => 1L + (rng.next_positive_int() % 1000).to_int64()
    1 =>
      @idb_core.max_indexeddb_schema_version -
      (rng.next_positive_int() % 1000).to_int64()
    _ => {
      let raw = (rng.next_positive_int().to_int64() << 20) ^
        rng.next_positive_int().to_int64()
      let masked = raw & @idb_core.max_indexeddb_schema_version
      if masked < 1L {
        1L
      } else {
        masked
      }
    }
  }
  ValidSchemaVer(v)
}

///|
impl @quickcheck.Shrink for ValidSchemaVer with fn shrink(self) {
  let ValidSchemaVer(v) = self
  if v > 1L {
    [ValidSchemaVer(1L)].iter()
  } else {
    [].iter()
  }
}

///|
test "Law: encode_int64_key and decode_int64_key form a lossless bijection across [0, Int64::MAX]" {
  @expect.for_all(
    (x : NonNegInt64) => {
      let NonNegInt64(v) = x
      let encoded = @idb_core.encode_int64_key(v)
      let decoded = @idb_core.decode_int64_key(encoded)
      @expect.expect_all(s => {
        s.expect(encoded.length()).to_equal(8)
        s.expect(decoded).to_equal(v)
      })
    },
    count=200,
    max_size=64,
    seed=2026120901UL,
  )
}

///|
test "Law: encode_int64_key strictly preserves unsigned lexicographical order for all pairs" {
  @expect.for_all(
    (pair : (NonNegInt64, NonNegInt64)) => {
      let (NonNegInt64(a), NonNegInt64(b)) = pair
      let ka = @idb_core.encode_int64_key(a)
      let kb = @idb_core.encode_int64_key(b)
      let cmp_int = Compare::compare(a, b)
      let cmp_bytes = @idb_core.compare_key_bytes(ka, kb)
      let sign_int = if cmp_int < 0 { -1 } else if cmp_int > 0 { 1 } else { 0 }
      let sign_bytes = if cmp_bytes < 0 {
        -1
      } else if cmp_bytes > 0 {
        1
      } else {
        0
      }
      @expect.expect(sign_bytes).to_equal(sign_int)
    },
    count=250,
    max_size=64,
    seed=2026120902UL,
  )
}

///|
test "Law: IndexedDbSchemaVersion accepts all 1..=2^53-1 and round-trips Int64" {
  @expect.for_all(
    (x : ValidSchemaVer) => {
      let ValidSchemaVer(v) = x
      let parsed = @idb_core.IndexedDbSchemaVersion(v)
      @expect.expect(parsed.to_int64()).to_equal(v)
    },
    count=150,
    max_size=64,
    seed=2026120903UL,
  )
}

///|
test "Law: IdbEventRecord and CommitNotification round-trip lossless 64-bit coordinates" {
  @expect.for_all(
    (pair : (NonNegInt64, NonNegInt64)) => {
      let (NonNegInt64(raw_pos), NonNegInt64(raw_ver)) = pair
      let pos_val = if raw_pos < 1L { 1L } else { raw_pos }
      let ver_val = if raw_ver < 1L { 1L } else { raw_ver }
      let gp = @eventing.GlobalPosition(pos_val)
      let sv = @eventing.StreamVersion(ver_val)
      let stored = @eventing.StoredEvent(
        event_id=@eventing.EventId("ev-\{pos_val}"),
        stream_id=@eventing.StreamId("stream-\{ver_val}"),
        stream_type=@eventing.StreamType("order"),
        stream_version=sv,
        global_position=gp,
        event_type=@eventing.EventType("OrderPlaced"),
        schema_version=@eventing.SchemaVersion::first(),
        recorded_at=@eventing.Timestamp(1_700_000_000_000L),
        metadata=@eventing.EventMetadata(
          correlation_id=@eventing.CorrelationId("corr-1"),
          custom=Map([("origin", "browser")]),
        ),
        data=@eventing.Payload::Json(@json.parse("{\"qty\":2}")),
      )
      let dto = @idb_core.IdbEventRecord::from_stored_event(stored)
      let decoded = dto.to_stored_event()
      let notif = @idb_core.CommitNotification(
        database=@idb_core.IndexedDbName("laws-db"),
        stream_id=stored.stream_id(),
        stream_type=stored.stream_type(),
        first_position=gp,
        last_position=gp,
        stream_version=sv,
      )
      let parsed_notif = @idb_core.CommitNotification::parse_untrusted(
        notif.to_json_string(),
      )
      @expect.expect_all(s => {
        s.expect(decoded).to_equal(stored)
        s.expect(parsed_notif).to_equal(Some(notif))
      })
    },
    count=120,
    max_size=64,
    seed=2026120904UL,
  )
}
