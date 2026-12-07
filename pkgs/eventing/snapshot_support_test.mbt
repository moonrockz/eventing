///|
test "RetryPolicy smart constructor validates positive attempts and exposes defaults" {
  try {
    ignore(@eventing.RetryPolicy(max_attempts=0))
    fail("expected zero max_attempts to fail")
  } catch {
    @eventing.RetryPolicyError::NonPositiveMaxAttempts(max_attempts=0) => ()
    err => fail("unexpected error: \{Repr(err)}")
  }
  try {
    ignore(@eventing.RetryPolicy(max_attempts=-1))
    fail("expected -1 max_attempts to fail")
  } catch {
    @eventing.RetryPolicyError::NonPositiveMaxAttempts(max_attempts=-1) => ()
    err => fail("unexpected error: \{Repr(err)}")
  }
  try {
    ignore(@eventing.RetryPolicy(max_attempts=@int.MIN_VALUE))
    fail("expected MIN_VALUE max_attempts to fail")
  } catch {
    @eventing.RetryPolicyError::NonPositiveMaxAttempts(max_attempts~) =>
      assert_eq(max_attempts, @int.MIN_VALUE)
    err => fail("unexpected error: \{Repr(err)}")
  }
  let one = @eventing.RetryPolicy(max_attempts=1)
  assert_eq(one, @eventing.RetryPolicy::no_retry())
  assert_eq(one.max_attempts(), 1)
  assert_eq(Show::to_string(one), "1")
  let def = @eventing.RetryPolicy::default()
  let trait_def : @eventing.RetryPolicy = Default::default()
  assert_eq(def, trait_def)
  assert_eq(def, @eventing.RetryPolicy(max_attempts=3))
  assert_eq(def.max_attempts(), 3)
  let max = @eventing.RetryPolicy(max_attempts=@int.MAX_VALUE)
  assert_eq(max.max_attempts(), @int.MAX_VALUE)
  assert_true(one < def)
}

///|
test "SnapshotPolicy validates interval boundaries and evaluates snapshot triggers" {
  try {
    ignore(@eventing.SnapshotPolicy::every(0))
    fail("expected zero interval to fail")
  } catch {
    @eventing.SnapshotPolicyError::NonPositiveInterval(interval=0) => ()
    err => fail("unexpected error: \{Repr(err)}")
  }
  try {
    ignore(@eventing.SnapshotPolicy::every(-3))
    fail("expected negative interval to fail")
  } catch {
    @eventing.SnapshotPolicyError::NonPositiveInterval(interval=-3) => ()
    err => fail("unexpected error: \{Repr(err)}")
  }
  let never = @eventing.SnapshotPolicy::never()
  assert_eq(never.interval(), None)
  assert_false(
    never.should_snapshot(
      previous_snapshot_version=None,
      new_version=@eventing.StreamVersion::first(),
    ),
  )
  let always = @eventing.SnapshotPolicy::always()
  assert_eq(always, @eventing.SnapshotPolicy::every(1))
  assert_eq(always.interval(), Some(1))
  assert_true(
    always.should_snapshot(
      previous_snapshot_version=None,
      new_version=@eventing.StreamVersion::first(),
    ),
  )
  let every_5 = @eventing.SnapshotPolicy::every(5)
  assert_eq(every_5.interval(), Some(5))
  assert_false(
    every_5.should_snapshot(
      previous_snapshot_version=None,
      new_version=@eventing.StreamVersion(4L),
    ),
  )
  assert_true(
    every_5.should_snapshot(
      previous_snapshot_version=None,
      new_version=@eventing.StreamVersion(5L),
    ),
  )
  assert_true(
    every_5.should_snapshot(
      previous_snapshot_version=None,
      new_version=@eventing.StreamVersion(6L),
    ),
  )
  assert_false(
    every_5.should_snapshot(
      previous_snapshot_version=Some(@eventing.StreamVersion(5L)),
      new_version=@eventing.StreamVersion(5L),
    ),
  )
  assert_false(
    every_5.should_snapshot(
      previous_snapshot_version=Some(@eventing.StreamVersion(5L)),
      new_version=@eventing.StreamVersion(3L),
    ),
  )
  assert_false(
    every_5.should_snapshot(
      previous_snapshot_version=Some(@eventing.StreamVersion(5L)),
      new_version=@eventing.StreamVersion(9L),
    ),
  )
  assert_true(
    every_5.should_snapshot(
      previous_snapshot_version=Some(@eventing.StreamVersion(5L)),
      new_version=@eventing.StreamVersion(10L),
    ),
  )
  assert_true(
    every_5.should_snapshot(
      previous_snapshot_version=Some(@eventing.StreamVersion(5L)),
      new_version=@eventing.StreamVersion(12L),
    ),
  )
}

///|
test "SnapshotCodec isolates JSON payloads and enforces SchemaVersion checks" {
  let v1 = @eventing.SchemaVersion::first()
  let v2 = @eventing.SchemaVersion(2)
  let snapshot_type = @eventing.EventType("account.snapshot")
  let codec : @eventing.SnapshotCodec[Int32] = @eventing.SnapshotCodec(
    schema_version=v2,
    encode=balance => {
      @eventing.Payload::Json({ "balance": balance.to_double() })
    },
    decode=payload => {
      match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match fields.get("balance") {
            Some(Number(n, ..)) => n.to_int()
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type=snapshot_type,
                reason="missing balance",
              )
          }
        @eventing.Payload::Json(_) =>
          raise @eventing.CodecError::MalformedPayload(
            event_type=snapshot_type,
            reason="expected object",
          )
        @eventing.Payload::Binary(_, ..) =>
          raise @eventing.CodecError::PayloadMismatch(
            event_type=snapshot_type,
            expected=Json,
            actual=Binary,
          )
      }
    },
  )
  assert_eq(codec.schema_version(), v2)
  let snap = codec.encode_snapshot(
    stream_id=@eventing.StreamId("acc-1"),
    stream_version=@eventing.StreamVersion(4L),
    state=250,
    recorded_at=@eventing.Timestamp(1_000L),
  )
  assert_eq(snap.schema_version(), v2)
  assert_eq(codec.decode_snapshot(snap), Some(250))
  // Mismatched schema version returns None for safe fallback.
  let stale_snap = @eventing.Snapshot(
    stream_id=@eventing.StreamId("acc-1"),
    stream_version=@eventing.StreamVersion(4L),
    schema_version=v1,
    payload=@eventing.Payload::Json({ "balance": 250 }),
    recorded_at=@eventing.Timestamp(1_000L),
  )
  assert_eq(codec.decode_snapshot(stale_snap), None)
  // Matching schema version with malformed payload raises CodecError.
  let broken_snap = @eventing.Snapshot(
    stream_id=@eventing.StreamId("acc-1"),
    stream_version=@eventing.StreamVersion(4L),
    schema_version=v2,
    payload=@eventing.Payload::Json({ "wrong": "field" }),
    recorded_at=@eventing.Timestamp(1_000L),
  )
  try {
    ignore(codec.decode_snapshot(broken_snap))
    fail("expected malformed snapshot payload to raise CodecError")
  } catch {
    @eventing.CodecError::MalformedPayload(..) => ()
    err => fail("unexpected error: \{Repr(err)}")
  }
}

///|
test "CommandOutcome helpers inspect Accepted, NoOp, and Rejected variants" {
  let stored = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-1"),
    stream_id=@eventing.StreamId("acc-1"),
    stream_version=@eventing.StreamVersion::first(),
    global_position=@eventing.GlobalPosition::first(),
    event_type=@eventing.EventType("account.opened.v1"),
    recorded_at=@eventing.Timestamp(1_000L),
    data="opened",
  )
  let accepted : @eventing.CommandOutcome[Int32, String, String] = Accepted(
    state=100,
    events=[stored],
  )
  assert_true(accepted.is_accepted())
  assert_false(accepted.is_no_op())
  assert_false(accepted.is_rejected())
  assert_eq(accepted.state(), Some(100))
  assert_eq(accepted.events(), [stored])
  assert_eq(accepted.rejection(), None)
  let noop : @eventing.CommandOutcome[Int32, String, String] = NoOp(state=100)
  assert_false(noop.is_accepted())
  assert_true(noop.is_no_op())
  assert_false(noop.is_rejected())
  assert_eq(noop.state(), Some(100))
  assert_eq(noop.events(), [])
  assert_eq(noop.rejection(), None)
  let rejected : @eventing.CommandOutcome[Int32, String, String] = Rejected(
    rejection="closed",
  )
  assert_false(rejected.is_accepted())
  assert_false(rejected.is_no_op())
  assert_true(rejected.is_rejected())
  assert_eq(rejected.state(), None)
  assert_eq(rejected.events(), [])
  assert_eq(rejected.rejection(), Some("closed"))
}
