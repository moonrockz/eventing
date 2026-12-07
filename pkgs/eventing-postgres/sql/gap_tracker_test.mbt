///|
fn make_test_stored_event(pos : Int64) -> @eventing.StoredEvent[Int64] raise {
  @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-\{pos}"),
    stream_id=@eventing.StreamId("stream-1"),
    stream_version=@eventing.StreamVersion(pos),
    global_position=@eventing.GlobalPosition(pos),
    event_type=@eventing.EventType("test.event.v1"),
    recorded_at=@eventing.Timestamp(1_000L + pos),
    data=pos,
  )
}

///|
fn positions_of(
  events : ReadOnlyArray[@eventing.StoredEvent[Int64]],
) -> Array[Int64] {
  let out : Array[Int64] = []
  for ev in events {
    out.push(ev.global_position().to_int64())
  }
  out
}

///|
test "PgXid8 and PgTxSnapshot smart constructors enforce boundaries" {
  // Valid boundaries: 1 and UInt64::MAX
  let one = @sql.PgXid8(1UL)
  assert_eq(one.to_uint64(), 1UL)
  assert_eq(@sql.PgXid8::parse("1"), one)
  assert_eq(Show::to_string(one), "1")

  let max_u64 = @sql.PgXid8::parse("18446744073709551615")
  assert_eq(max_u64.to_uint64(), 18446744073709551615UL)

  let eq_snap = @sql.PgTxSnapshot(xmin=one, xmax=one)
  assert_true(eq_snap.proves_completed(one))
  let open_snap = @sql.PgTxSnapshot(xmin=one, xmax=@sql.PgXid8(10UL))
  assert_false(open_snap.proves_completed(@sql.PgXid8(10UL)))
  assert_true(open_snap.proves_completed(one))

  // Reject 0UL and "0"
  try ignore(@sql.PgXid8(0UL)) catch {
    @sql.PgSnapshotError::ZeroXid => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected ZeroXid")
  }
  try ignore(@sql.PgXid8::parse("0")) catch {
    @sql.PgSnapshotError::ZeroXid => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected ZeroXid")
  }

  // Reject empty, whitespace, sign, non-digit, and UInt64 overflow
  try ignore(@sql.PgXid8::parse("")) catch {
    @sql.PgSnapshotError::EmptyXid(input="") => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected EmptyXid")
  }
  for bad in [" 1", "1 ", "+1", "-1", "12a", "18446744073709551616"] {
    try ignore(@sql.PgXid8::parse(bad)) catch {
      @sql.PgSnapshotError::InvalidXid(input~) => assert_eq(input, bad)
      err => fail("unexpected error: \{@debug.to_string(err)}")
    } noraise {
      _ => fail("expected InvalidXid for \{bad}")
    }
  }

  // Reject xmin > xmax
  try
    ignore(@sql.PgTxSnapshot(xmin=@sql.PgXid8(11UL), xmax=@sql.PgXid8(10UL)))
  catch {
    @sql.PgSnapshotError::XminExceedsXmax(xmin~, xmax~) => {
      assert_eq(xmin.to_uint64(), 11UL)
      assert_eq(xmax.to_uint64(), 10UL)
    }
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected XminExceedsXmax")
  }
}

///|
test "SequenceGapTracker delivers contiguous prefix, holds gap, warns on stall, and delivers delayed commit in order" {
  let mut now_ms = 1_000L
  let clock = @eventing.Clock(() => try! @eventing.Timestamp(now_ms))
  let policy = @sql.GapPolicy(stall_warning_threshold=@sql.DurationMillis(500L))
  let t0 = @sql.SequenceGapTracker(
    clock~,
    policy~,
    last_checkpoint=Some(@eventing.GlobalPosition(9L)),
  )

  // Step 1: seq 11 commits while seq 10 is still open (xmin=500, xmax=502).
  let ev11 = make_test_stored_event(11L)
  let snap1 = @sql.PgTxSnapshot(
    xmin=@sql.PgXid8(500UL),
    xmax=@sql.PgXid8(502UL),
  )
  let (t1, step1) = t0.advance([ev11], snap1)
  assert_eq(positions_of(step1.deliverable()), [])
  assert_eq(step1.next_checkpoint(), Some(@eventing.GlobalPosition(9L)))
  assert_eq(
    step1.status(),
    @sql.CatchUpStatus::HoldingGap(
      missing_from=@eventing.GlobalPosition(10L),
      observed_xmax=@sql.PgXid8(502UL),
    ),
  )
  // Original tracker stays immutable.
  assert_eq(t0.pending_gap(), None)
  assert_eq(
    t1.pending_gap(),
    Some(
      @sql.PendingGap(
        missing_from=@eventing.GlobalPosition(10L),
        observed_at=@eventing.Timestamp(1_000L),
        observed_xmax=@sql.PgXid8(502UL),
      ),
    ),
  )

  // Step 2: 499ms elapsed (< 500ms threshold), xmin still 500 < 502 -> HoldingGap.
  now_ms = 1_499L
  let snap2 = @sql.PgTxSnapshot(
    xmin=@sql.PgXid8(500UL),
    xmax=@sql.PgXid8(510UL),
  )
  let (t2, step2) = t1.advance([ev11], snap2)
  assert_eq(positions_of(step2.deliverable()), [])
  assert_eq(
    step2.status(),
    @sql.CatchUpStatus::HoldingGap(
      missing_from=@eventing.GlobalPosition(10L),
      observed_xmax=@sql.PgXid8(502UL),
    ),
  )
  // Must retain original observed_xmax (502), never overwrite with newer 510!
  assert_eq(
    t2.pending_gap().map(g => g.observed_xmax()),
    Some(@sql.PgXid8(502UL)),
  )

  // Step 3: 500ms elapsed (>= threshold) and even 60_000ms later, xmin=501 < 502 ->
  // emits WaitingForActiveWriters and NEVER skips while writer is active.
  now_ms = 1_500L
  let snap3 = @sql.PgTxSnapshot(
    xmin=@sql.PgXid8(501UL),
    xmax=@sql.PgXid8(520UL),
  )
  let (t3, step3) = t2.advance([ev11], snap3)
  assert_eq(positions_of(step3.deliverable()), [])
  assert_eq(step3.next_checkpoint(), Some(@eventing.GlobalPosition(9L)))
  assert_eq(
    step3.status(),
    @sql.CatchUpStatus::WaitingForActiveWriters(
      missing_from=@eventing.GlobalPosition(10L),
      elapsed_ms=@sql.DurationMillis(500L),
    ),
  )

  now_ms = 61_000L
  let (t4, step4) = t3.advance([ev11], snap3)
  assert_eq(positions_of(step4.deliverable()), [])
  assert_eq(
    step4.status(),
    @sql.CatchUpStatus::WaitingForActiveWriters(
      missing_from=@eventing.GlobalPosition(10L),
      elapsed_ms=@sql.DurationMillis(60_000L),
    ),
  )

  // Step 4: delayed tx A finally commits seq 10 -> deliver [10, 11] in strict order!
  let ev10 = make_test_stored_event(10L)
  let snap5 = @sql.PgTxSnapshot(
    xmin=@sql.PgXid8(520UL),
    xmax=@sql.PgXid8(520UL),
  )
  let (t5, step5) = t4.advance([ev10, ev11], snap5)
  assert_eq(positions_of(step5.deliverable()), [10L, 11L])
  assert_eq(step5.next_checkpoint(), Some(@eventing.GlobalPosition(11L)))
  assert_eq(step5.pending_gap(), None)
  assert_eq(t5.pending_gap(), None)
  assert_eq(step5.status(), @sql.CatchUpStatus::Delivered)
}

///|
test "SequenceGapTracker delivers contiguous prefix immediately and advances past permanent gap only once xmin >= observed_xmax" {
  let mut now_ms = 2_000L
  let clock = @eventing.Clock(() => try! @eventing.Timestamp(now_ms))
  let t0 = @sql.SequenceGapTracker(
    clock~,
    policy=@sql.GapPolicy(stall_warning_threshold=@sql.DurationMillis(100L)),
  )

  // Batch [1, 2, 4]: delivers [1, 2] immediately and records PendingGap at 3 with observed_xmax=205.
  let ev1 = make_test_stored_event(1L)
  let ev2 = make_test_stored_event(2L)
  let ev4 = make_test_stored_event(4L)
  let ev5 = make_test_stored_event(5L)
  let (t1, step1) = t0.advance(
    [ev1, ev2, ev4],
    @sql.PgTxSnapshot(xmin=@sql.PgXid8(200UL), xmax=@sql.PgXid8(205UL)),
  )
  assert_eq(positions_of(step1.deliverable()), [1L, 2L])
  assert_eq(step1.next_checkpoint(), Some(@eventing.GlobalPosition(2L)))
  assert_eq(step1.status(), @sql.CatchUpStatus::Delivered)
  assert_eq(
    t1.pending_gap(),
    Some(
      @sql.PendingGap(
        missing_from=@eventing.GlobalPosition(3L),
        observed_at=@eventing.Timestamp(2_000L),
        observed_xmax=@sql.PgXid8(205UL),
      ),
    ),
  )

  // Still xmin=204 < 205 -> must retain even after threshold.
  now_ms = 3_000L
  let (t2, step2) = t1.advance(
    [ev4, ev5],
    @sql.PgTxSnapshot(xmin=@sql.PgXid8(204UL), xmax=@sql.PgXid8(206UL)),
  )
  assert_eq(positions_of(step2.deliverable()), [])
  assert_eq(
    step2.status(),
    @sql.CatchUpStatus::WaitingForActiveWriters(
      missing_from=@eventing.GlobalPosition(3L),
      elapsed_ms=@sql.DurationMillis(1_000L),
    ),
  )

  // Now xmin=205 == observed_xmax (205) -> proves rolled back! Skip 3 and deliver [4, 5].
  now_ms = 3_100L
  let (t3, step3) = t2.advance(
    [ev4, ev5],
    @sql.PgTxSnapshot(xmin=@sql.PgXid8(205UL), xmax=@sql.PgXid8(206UL)),
  )
  assert_eq(positions_of(step3.deliverable()), [4L, 5L])
  assert_eq(step3.next_checkpoint(), Some(@eventing.GlobalPosition(5L)))
  assert_eq(t3.pending_gap(), None)
  match step3.status() {
    @sql.CatchUpStatus::AdvancedPastPermanentGap(skipped~) => {
      assert_eq(skipped.from(), @eventing.GlobalPosition(3L))
      assert_eq(skipped.through(), @eventing.GlobalPosition(3L))
    }
    other =>
      fail("expected AdvancedPastPermanentGap, got \{@debug.to_string(other)}")
  }
}
