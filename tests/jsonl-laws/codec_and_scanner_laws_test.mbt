///|
/// Arbitrary valid 64-bit positive integer spanning small values, > 2^53, and Int64::MAX_VALUE.
#derive(Debug)
priv struct PositiveInt64(Int64)

///|
impl @quickcheck.Arbitrary for PositiveInt64 with fn arbitrary(_, rng) {
  let mode = rng.next_positive_int() % 4
  if mode == 0 {
    PositiveInt64(1L + (rng.next_positive_int() % 10_000).to_int64())
  } else if mode == 1 {
    PositiveInt64(
      9_007_199_254_740_993L + (rng.next_positive_int() % 100_000).to_int64(),
    )
  } else if mode == 2 {
    PositiveInt64(
      @int64.MAX_VALUE - (rng.next_positive_int() % 1_000).to_int64(),
    )
  } else {
    let raw = rng.next_uint64(limit=@int64.MAX_VALUE.reinterpret_as_uint64())
    PositiveInt64(raw.reinterpret_as_int64() + 1L)
  }
}

///|
impl @quickcheck.Shrink for PositiveInt64 with fn shrink(self) {
  let PositiveInt64(v) = self
  if v > 1L {
    [PositiveInt64(1L)].iter()
  } else {
    [].iter()
  }
}

///|
/// Arbitrary small byte payload for binary round-trip laws.
#derive(Debug)
priv struct ArbitraryBytes {
  bytes : Array[Byte]
}

///|
impl @quickcheck.Arbitrary for ArbitraryBytes with fn arbitrary(size, rng) {
  let len = rng.next_positive_int() % (clamp_int(size, 0, 64) + 1)
  let bytes : Array[Byte] = []
  for _ in 0..<len {
    bytes.push((rng.next_positive_int() % 256).to_byte())
  }
  { bytes, }
}

///|
impl @quickcheck.Shrink for ArbitraryBytes with fn shrink(self) {
  if !self.bytes.is_empty() {
    [{ bytes: [], }].iter()
  } else {
    [].iter()
  }
}

///|
test "Law: StoredEvent JSONL encode/decode is lossless across arbitrary Int64 coordinates and binary bytes" {
  @expect.for_all(
    (triple : (PositiveInt64, PositiveInt64, ArbitraryBytes)) => {
      let (PositiveInt64(gp), PositiveInt64(sv), payload_bytes) = triple
      let bin_bytes = Bytes::from_array(payload_bytes.bytes)
      let event = @eventing.StoredEvent(
        event_id=@eventing.EventId("law-evt-\{gp}"),
        stream_id=@eventing.StreamId("law/stream:\{sv}"),
        stream_type=@eventing.StreamType("law_type"),
        stream_version=@eventing.StreamVersion(sv),
        global_position=@eventing.GlobalPosition(gp),
        event_type=@eventing.EventType("law.binary.v1"),
        schema_version=@eventing.SchemaVersion(3),
        recorded_at=@eventing.Timestamp(gp),
        metadata=@eventing.EventMetadata::empty()
          .with_correlation_id(Some(@eventing.CorrelationId("corr-\{gp}")))
          .with_custom("k", "v\u{00}\n\r\"\\"),
        data=@eventing.Payload::Binary(
          bin_bytes,
          content_type=@eventing.ContentType("application/octet-stream"),
        ),
      )
      let line = @jsonl_core.encode_event_line(event)
      let decoded = @jsonl_core.decode_event_line(line)
      @expect.expect_all(s => {
        s.expect(line.contains("\n")).to_be_false()
        s.expect(line.contains("\r")).to_be_false()
        s.expect(line.contains("\"payload\":{\"binary\":")).to_be_true()
        s.expect(decoded.event()).to_equal(event)
        s.expect(decoded.batch()).to_equal(None)
      })
    },
    count=120,
    max_size=64,
    seed=2026120810UL,
  )
}

///|
test "Law: Truncating any encoded batch before final byte yields TornTail at offset 0 (atomic batch law)" {
  @expect.for_all(
    (pair : (PositiveInt64, ArbitraryBytes)) => {
      let (PositiveInt64(gp), raw) = pair
      let gp2 = if gp == @int64.MAX_VALUE { gp - 1L } else { gp }
      let e1 = @eventing.StoredEvent(
        event_id=@eventing.EventId("b1-\{gp2}"),
        stream_id=@eventing.StreamId("batch-stream"),
        stream_version=@eventing.StreamVersion(1L),
        global_position=@eventing.GlobalPosition(gp2),
        event_type=@eventing.EventType("batch.one.v1"),
        recorded_at=@eventing.Timestamp(gp2),
        data=@eventing.Payload::Json({ "i": 1 }),
      )
      let e2 = @eventing.StoredEvent(
        event_id=@eventing.EventId("b2-\{gp2}"),
        stream_id=@eventing.StreamId("batch-stream"),
        stream_version=@eventing.StreamVersion(2L),
        global_position=@eventing.GlobalPosition(gp2 + 1L),
        event_type=@eventing.EventType("batch.two.v1"),
        recorded_at=@eventing.Timestamp(gp2),
        data=@eventing.Payload::Binary(
          Bytes::from_array(raw.bytes),
          content_type=@eventing.ContentType("application/octet-stream"),
        ),
      )
      let encoded = @jsonl_core.encode_event_batch([e1, e2])
      let cut = encoded.length() / 2
      let torn = encoded[:cut]
      let outcome = @jsonl_core.scan_log_bytes(torn)
      let is_clean_torn_at_zero = match outcome {
        @jsonl_core.LogScanOutcome::TornTail(records~, valid_prefix_bytes~, ..) =>
          records.is_empty() && valid_prefix_bytes.as_int64() == 0L
        _ => false
      }
      @expect.expect(is_clean_torn_at_zero).to_be_true()
      let full_outcome = @jsonl_core.scan_log_bytes(encoded)
      let is_full_ok = match full_outcome {
        @jsonl_core.LogScanOutcome::Complete(records~, next_offset~) =>
          records.length() == 2 &&
          next_offset.as_int64() == encoded.length().to_int64()
        _ => false
      }
      @expect.expect(is_full_ok).to_be_true()
    },
    count=100,
    max_size=48,
    seed=2026120811UL,
  )
}
