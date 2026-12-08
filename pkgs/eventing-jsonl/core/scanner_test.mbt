///|
fn make_stored_event(
  stream : String,
  ver : Int64,
  gp : Int64,
  id : String,
) -> @eventing.StoredEvent[@eventing.Payload] raise {
  @eventing.StoredEvent(
    event_id=@eventing.EventId(id),
    stream_id=@eventing.StreamId(stream),
    stream_version=@eventing.StreamVersion(ver),
    global_position=@eventing.GlobalPosition(gp),
    event_type=@eventing.EventType("test.event.v1"),
    recorded_at=@eventing.Timestamp(1_700_000_000_000L + gp),
    data=@eventing.Payload::Json({ "n": gp.to_double() }),
  )
}

///|
test "scan_log_bytes classifies complete single and multi-event batches with exact byte offsets" {
  let e1 = make_stored_event("s1", 1L, 1L, "e1")
  let e2 = make_stored_event("s1", 2L, 2L, "e2")
  let e3 = make_stored_event("s1", 3L, 3L, "e3")
  let b1 = @core.encode_event_batch([e1])
  let b2 = @core.encode_event_batch([e2, e3])
  let combined = Bytes::from_array(b1.to_array() + b2.to_array())

  match @core.scan_log_bytes(combined, base_offset=@core.ByteOffset(100L)) {
    @core.LogScanOutcome::Complete(records~, next_offset~) => {
      assert_eq(records.length(), 3)
      assert_eq(records[0].event(), e1)
      assert_eq(records[1].event(), e2)
      assert_eq(records[2].event(), e3)
      assert_eq(records[0].byte_offset(), @core.ByteOffset(100L))
      assert_eq(
        next_offset,
        @core.ByteOffset(100L + combined.length().to_int64()),
      )
    }
    other => fail("expected Complete, got \{@debug.to_string(other)}")
  }
}

///|
test "scan_log_bytes classifies truncated line, invalid UTF-8 tail, and incomplete trailing batch as TornTail" {
  let e1 = make_stored_event("s1", 1L, 1L, "e1")
  let e2 = make_stored_event("s1", 2L, 2L, "e2")
  let valid_prefix = @core.encode_event_batch([e1])
  let valid_len = @core.ByteOffset(valid_prefix.length().to_int64())

  // 1. Unterminated truncated JSON at EOF
  let truncated = Bytes::from_array(
    valid_prefix.to_array() + b"{\"v\":1,\"global_po".to_array(),
  )
  match @core.scan_log_bytes(truncated) {
    @core.LogScanOutcome::TornTail(records~, valid_prefix_bytes~, ..) => {
      assert_eq(records.length(), 1)
      assert_eq(valid_prefix_bytes, valid_len)
    }
    other =>
      fail(
        "expected TornTail for truncated line, got \{@debug.to_string(other)}",
      )
  }

  // 2. Invalid UTF-8 bytes terminated by \n at EOF
  let bad_utf8 = Bytes::from_array(
    valid_prefix.to_array() + [b'\xFF', b'\xFE', b'\n'],
  )
  match @core.scan_log_bytes(bad_utf8) {
    @core.LogScanOutcome::TornTail(records~, valid_prefix_bytes~, ..) => {
      assert_eq(records.length(), 1)
      assert_eq(valid_prefix_bytes, valid_len)
    }
    other =>
      fail(
        "expected TornTail for bad UTF-8 tail, got \{@debug.to_string(other)}",
      )
  }

  // 3. Incomplete multi-event batch (index 0 of 2 at EOF without index 1)
  let partial_batch_line = @core.encode_event_line(
    e2,
    batch=@core.BatchPosition(index=0, size=2),
  )
  let partial_batch_bytes = Bytes::from_array(
    valid_prefix.to_array() + @utf8.encode("\{partial_batch_line}\n").to_array(),
  )
  match @core.scan_log_bytes(partial_batch_bytes) {
    @core.LogScanOutcome::TornTail(records~, valid_prefix_bytes~, ..) => {
      assert_eq(records.length(), 1)
      assert_eq(valid_prefix_bytes, valid_len)
    }
    other =>
      fail(
        "expected TornTail for incomplete trailing batch, got \{@debug.to_string(other)}",
      )
  }
}

///|
test "scan_log_bytes classifies mid-file corruption and broken mid-file batches as MidFileCorruption" {
  let e1 = make_stored_event("s1", 1L, 1L, "e1")
  let e2 = make_stored_event("s1", 2L, 2L, "e2")
  let b1 = @core.encode_event_batch([e1])
  let b2 = @core.encode_event_batch([e2])

  // Corrupt line followed by valid line
  let corrupt_mid = Bytes::from_array(
    b1.to_array() + b"{not-json}\n".to_array() + b2.to_array(),
  )
  match @core.scan_log_bytes(corrupt_mid) {
    @core.LogScanOutcome::MidFileCorruption(line_number=2, ..) => ()
    other =>
      fail(
        "expected MidFileCorruption at line 2, got \{@debug.to_string(other)}",
      )
  }

  // Incomplete batch (index 0 of 2) followed by non-batch event
  let partial_line = @core.encode_event_line(
    e1,
    batch=@core.BatchPosition(index=0, size=2),
  )
  let broken_batch = Bytes::from_array(
    @utf8.encode("\{partial_line}\n").to_array() + b2.to_array(),
  )
  match @core.scan_log_bytes(broken_batch) {
    @core.LogScanOutcome::MidFileCorruption(line_number=2, ..) => ()
    other =>
      fail(
        "expected MidFileCorruption for broken batch, got \{@debug.to_string(other)}",
      )
  }
}
