///|
#derive(Debug)
priv struct ValidXidPair {
  xmin : UInt64
  delta : UInt64
}

///|
impl @quickcheck.Arbitrary for ValidXidPair with fn arbitrary(size, rng) {
  let cap : UInt64 = if size <= 0 {
    16UL
  } else {
    size.to_int64().reinterpret_as_uint64() * 1000UL
  }
  let xmin = rng.next_uint64(limit=cap) + 1UL
  let delta = rng.next_uint64(limit=cap)
  { xmin, delta, }
}

///|
impl @quickcheck.Shrink for ValidXidPair with fn shrink(self) {
  let out : Array[ValidXidPair] = []
  if self.xmin > 1UL {
    out.push({ xmin: 1UL, delta: self.delta, })
    out.push({ xmin: self.xmin / 2UL, delta: self.delta, })
  }
  if self.delta > 0UL {
    out.push({ xmin: self.xmin, delta: 0UL, })
    out.push({ xmin: self.xmin, delta: self.delta / 2UL, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct ValidNotificationInput {
  stream_id : ValidPgIdent
  stream_type : ValidPgIdent?
  last_seq_id : Int64
  event_count : Int32
}

///|
impl @quickcheck.Arbitrary for ValidNotificationInput with fn arbitrary(
  size,
  rng,
) {
  let stream_id : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(
    clamp_int(size, 1, 32),
    rng,
  )
  let has_type = rng.next_positive_int() % 2 == 0
  let stream_type : ValidPgIdent? = if has_type {
    Some(@quickcheck.Arbitrary::arbitrary(clamp_int(size, 1, 24), rng))
  } else {
    None
  }
  let seq_cap : UInt64 = if size <= 0 {
    100UL
  } else {
    size.to_int64().reinterpret_as_uint64() * 100_000UL
  }
  let last_seq_id = (rng.next_uint64(limit=seq_cap) + 1UL).reinterpret_as_int64()
  let count_cap = clamp_int(size, 1, 512)
  let event_count = rng.next_positive_int() % count_cap + 1
  { stream_id, stream_type, last_seq_id, event_count, }
}

///|
impl @quickcheck.Shrink for ValidNotificationInput with fn shrink(self) {
  let out : Array[ValidNotificationInput] = []
  if self.stream_type is Some(_) {
    out.push({
      stream_id: self.stream_id,
      stream_type: None,
      last_seq_id: self.last_seq_id,
      event_count: self.event_count,
    })
  }
  if self.last_seq_id > 1L {
    out.push({
      stream_id: self.stream_id,
      stream_type: self.stream_type,
      last_seq_id: 1L,
      event_count: self.event_count,
    })
  }
  if self.event_count > 1 {
    out.push({
      stream_id: self.stream_id,
      stream_type: self.stream_type,
      last_seq_id: self.last_seq_id,
      event_count: 1,
    })
  }
  out.iter()
}

///|
/// Simulated writer transaction allocating a `BIGSERIAL` `seq_id` after acquiring `xid8`,
/// finishing at `finish_tick` (either committing or rolling back).
#derive(Debug)
priv struct SimWriterSpec {
  batch_len : Int32
  commits : Bool
  finish_delay_ticks : Int32
}

///|
#derive(Debug)
priv struct SimSchedule {
  threshold_ms : Int64
  tick_ms : Int64
  writers : Array[SimWriterSpec]
}

///|
impl @quickcheck.Arbitrary for SimSchedule with fn arbitrary(size, rng) {
  let writer_cap = clamp_int(size, 2, 16)
  let writer_count = rng.next_positive_int() % writer_cap + 2
  let threshold_ms = (rng.next_positive_int() % 200 + 10).to_int64()
  let tick_ms = (rng.next_positive_int() % 150 + 25).to_int64()
  let writers : Array[SimWriterSpec] = []
  for _ in 0..<writer_count {
    let batch_len = rng.next_positive_int() % 3 + 1
    let commits = rng.next_positive_int() % 3 != 0
    // Delay up to 8 ticks so writers frequently exceed stall_warning_threshold.
    let finish_delay_ticks = rng.next_positive_int() % 9
    writers.push({ batch_len, commits, finish_delay_ticks, })
  }
  { threshold_ms, tick_ms, writers, }
}

///|
impl @quickcheck.Shrink for SimSchedule with fn shrink(self) {
  let out : Array[SimSchedule] = []
  if self.writers.length() > 2 {
    let half = self.writers.length() / 2
    let prefix : Array[SimWriterSpec] = []
    for i in 0..<half {
      prefix.push(self.writers[i])
    }
    out.push({
      threshold_ms: self.threshold_ms,
      tick_ms: self.tick_ms,
      writers: prefix,
    })
    let drop_last : Array[SimWriterSpec] = []
    for i in 0..<(self.writers.length() - 1) {
      drop_last.push(self.writers[i])
    }
    out.push({
      threshold_ms: self.threshold_ms,
      tick_ms: self.tick_ms,
      writers: drop_last,
    })
  }
  out.iter()
}

///|
priv struct SimTxRuntime {
  xid : UInt64
  seq_ids : Array[Int64]
  commits : Bool
  finish_tick : Int32
  mut state : Int32 // 0 = active, 1 = committed, 2 = rolled_back
}

///|
fn make_law_stored_event(pos : Int64) -> @eventing.StoredEvent[Int64] raise {
  @eventing.StoredEvent(
    event_id=@eventing.EventId("law-evt-\{pos}"),
    stream_id=@eventing.StreamId("law-stream"),
    stream_version=@eventing.StreamVersion(pos),
    global_position=@eventing.GlobalPosition(pos),
    event_type=@eventing.EventType("law.event.v1"),
    recorded_at=@eventing.Timestamp(10_000L + pos),
    data=pos,
  )
}

///|
test "law: PgXid8 and PgTxSnapshot round-trip valid bounds and reject invalid ordering" {
  @expect.for_all(
    (pair : ValidXidPair) => {
      let max_u64 : UInt64 = 18446744073709551615UL
      let xmax_u = if max_u64 - pair.xmin < pair.delta {
        max_u64
      } else {
        pair.xmin + pair.delta
      }
      let xmin = @sql.PgXid8(pair.xmin)
      let xmax = @sql.PgXid8(xmax_u)
      let snap = @sql.PgTxSnapshot(xmin~, xmax~)
      let reparsed = @sql.PgTxSnapshot::parse(
        xmin_text=Show::to_string(xmin),
        xmax_text=Show::to_string(xmax),
      )
      @expect.expect_all(s => {
        s.expect(reparsed).to_equal(snap)
        s.expect(snap.xmin()).to_equal(xmin)
        s.expect(snap.xmax()).to_equal(xmax)
        s.expect(snap.proves_completed(xmin)).to_be_true()
        s.expect(snap.proves_completed(xmax)).to_equal(xmin == xmax)
      })
      if xmax > xmin {
        try ignore(@sql.PgTxSnapshot(xmin=xmax, xmax=xmin)) catch {
          @sql.PgSnapshotError::XminExceedsXmax(xmin=a, xmax=b) => {
            @expect.expect(a).to_equal(xmax)
            @expect.expect(b).to_equal(xmin)
          }
          err => fail("unexpected error: \{Repr(err)}")
        } noraise {
          _ => fail("expected XminExceedsXmax")
        }
      }
    },
    count=80,
    max_size=64,
    seed=20260710UL,
  )
}

///|
test "law: EventNotification JSON serialization round-trips losslessly" {
  @expect.for_all(
    (input : ValidNotificationInput) => {
      let stream_id = @eventing.StreamId(input.stream_id.text())
      let stream_type : @eventing.StreamType? = match input.stream_type {
        Some(ident) => Some(@eventing.StreamType(ident.text()))
        None => None
      }
      let last_global_position = @eventing.GlobalPosition(input.last_seq_id)
      let event_count = @eventing.BatchSize(input.event_count)
      let notif = @sql.EventNotification(
        stream_id~,
        stream_type~,
        last_global_position~,
        event_count~,
      )
      let json_text = notif.to_json_string()
      let decoded = @sql.EventNotification::parse_json(json_text)
      @expect.expect_all(s => {
        s.expect(decoded).to_equal(notif)
        s.expect(decoded.stream_id()).to_equal(stream_id)
        s.expect(decoded.stream_type()).to_equal(stream_type)
        s.expect(decoded.last_global_position()).to_equal(last_global_position)
        s.expect(decoded.event_count()).to_equal(event_count)
        // Compact payload must stay far below PostgreSQL's 8000-byte NOTIFY limit.
        s.expect(json_text.length() < 8000).to_be_true()
      })
    },
    count=80,
    max_size=64,
    seed=20260711UL,
  )
}

///|
test "law: SequenceGapTracker delivers every committed event exactly once in strict order across concurrent MVCC commits, delays, and rollbacks" {
  @expect.for_all(
    (schedule : SimSchedule) => {
      let mut now_ms = 10_000L
      let clock = @eventing.Clock(() => try! @eventing.Timestamp(now_ms))
      let policy = @sql.GapPolicy(
        stall_warning_threshold=@sql.DurationMillis(schedule.threshold_ms),
      )
      let mut tracker = @sql.SequenceGapTracker(clock~, policy~)

      let txs : Array[SimTxRuntime] = []
      let mut next_xid : UInt64 = 100UL
      let mut next_seq : Int64 = 1L
      let expected_committed : Array[Int64] = []
      let mut max_finish_tick = 0
      for idx in 0..<schedule.writers.length() {
        let w = schedule.writers[idx]
        let xid = next_xid
        next_xid += 1UL
        let seq_ids : Array[Int64] = []
        for _ in 0..<w.batch_len {
          seq_ids.push(next_seq)
          if w.commits {
            expected_committed.push(next_seq)
          }
          next_seq += 1L
        }
        // Start writer `idx` at tick `idx`, finishing at `idx + w.finish_delay_ticks`.
        let finish_tick = idx + w.finish_delay_ticks
        if finish_tick > max_finish_tick {
          max_finish_tick = finish_tick
        }
        txs.push({ xid, seq_ids, commits: w.commits, finish_tick, state: 0, })
      }

      let delivered : Array[Int64] = []
      // Run ticks until every writer finishes, plus 2 post-completion catch-up passes.
      let total_ticks = max_finish_tick + 3
      for tick in 0..<=total_ticks {
        now_ms += schedule.tick_ms
        // Transition any transactions scheduled to finish at this tick.
        for i in 0..<txs.length() {
          if i <= tick && txs[i].state == 0 && txs[i].finish_tick <= tick {
            txs[i].state = if txs[i].commits { 1 } else { 2 }
          }
        }
        // Compute MVCC snapshot over transactions that have started (i <= tick).
        let started_count = if tick + 1 < txs.length() {
          tick + 1
        } else {
          txs.length()
        }
        let snap_xmax_u = 100UL +
          started_count.to_int64().reinterpret_as_uint64()
        let mut snap_xmin_u = snap_xmax_u
        for i in 0..<started_count {
          if txs[i].state == 0 && txs[i].xid < snap_xmin_u {
            snap_xmin_u = txs[i].xid
          }
        }
        let snapshot = @sql.PgTxSnapshot(
          xmin=@sql.PgXid8(snap_xmin_u),
          xmax=@sql.PgXid8(snap_xmax_u),
        )
        // Build visible committed events with seq_id > last_checkpoint in ascending seq_id order.
        let last_cp = match tracker.last_checkpoint() {
          Some(pos) => pos.to_int64()
          None => 0L
        }
        let visible_positions : Array[Int64] = []
        for i in 0..<started_count {
          if txs[i].state == 1 {
            for seq in txs[i].seq_ids {
              if seq > last_cp {
                visible_positions.push(seq)
              }
            }
          }
        }
        visible_positions.sort()
        let visible_events : Array[@eventing.StoredEvent[Int64]] = []
        for pos in visible_positions {
          visible_events.push(make_law_stored_event(pos))
        }
        let (next_tracker, step) = tracker.advance(
          ReadOnlyArray::from_array(visible_events),
          snapshot,
        )
        for ev in step.deliverable() {
          let p = ev.global_position().to_int64()
          if !delivered.is_empty() {
            @expect.expect(p > delivered[delivered.length() - 1]).to_be_true()
          }
          delivered.push(p)
        }
        tracker = next_tracker
      }

      // Every committed event must be delivered in exact ascending order with zero drops or duplicates.
      @expect.expect_all(s => {
        s.expect(delivered).to_equal(expected_committed)
        s.expect(tracker.pending_gap()).to_equal(None)
        if expected_committed.is_empty() {
          s.expect(tracker.last_checkpoint()).to_equal(None)
        } else {
          let last = expected_committed[expected_committed.length() - 1]
          s
          .expect(tracker.last_checkpoint())
          .to_equal(Some(@eventing.GlobalPosition(last)))
        }
      })
    },
    count=120,
    max_size=16,
    seed=20260712UL,
  )
}

///|
test "law: delayed writer exceeding stall_warning_threshold emits WaitingForActiveWriters and is never skipped while xmin < observed_xmax" {
  @expect.for_all(
    (input : (PositiveMillis, PositiveMillis)) => {
      let threshold_ms = input.0.millis % 10_000L + 1L
      let extra_ms = input.1.millis % 50_000L
      let mut now_ms = 5_000L
      let clock = @eventing.Clock(() => try! @eventing.Timestamp(now_ms))
      let policy = @sql.GapPolicy(
        stall_warning_threshold=@sql.DurationMillis(threshold_ms),
      )
      let t0 = @sql.SequenceGapTracker(clock~, policy~)
      let ev1 = make_law_stored_event(1L)
      let ev2 = make_law_stored_event(2L)

      // Writer A holds seq 1 (xid=50); writer B committed seq 2 (xid=51).
      let (t1, step1) = t0.advance(
        [ev2],
        @sql.PgTxSnapshot(xmin=@sql.PgXid8(50UL), xmax=@sql.PgXid8(52UL)),
      )
      @expect.expect(step1.deliverable().length()).to_equal(0)
      @expect.expect(step1.next_checkpoint()).to_equal(None)

      // Advance clock past threshold + extra_ms while writer A (xid=50) is still active (xmin=50 < 52).
      now_ms = 5_000L + threshold_ms + extra_ms
      let (t2, step2) = t1.advance(
        [ev2],
        @sql.PgTxSnapshot(xmin=@sql.PgXid8(50UL), xmax=@sql.PgXid8(99UL)),
      )
      @expect.expect_all(s => {
        s.expect(step2.deliverable().length()).to_equal(0)
        s.expect(step2.next_checkpoint()).to_equal(None)
        s
        .expect(step2.status())
        .to_equal(
          @sql.CatchUpStatus::WaitingForActiveWriters(
            missing_from=@eventing.GlobalPosition(1L),
            elapsed_ms=@sql.DurationMillis(threshold_ms + extra_ms),
          ),
        )
      })

      // Writer A finally commits -> both [1, 2] are delivered in strict order!
      let (t3, step3) = t2.advance(
        [ev1, ev2],
        @sql.PgTxSnapshot(xmin=@sql.PgXid8(99UL), xmax=@sql.PgXid8(99UL)),
      )
      let got : Array[Int64] = []
      for ev in step3.deliverable() {
        got.push(ev.global_position().to_int64())
      }
      @expect.expect_all(s => {
        s.expect(got).to_equal([1L, 2L])
        s
        .expect(step3.next_checkpoint())
        .to_equal(Some(@eventing.GlobalPosition(2L)))
        s.expect(step3.status()).to_equal(@sql.CatchUpStatus::Delivered)
        s.expect(t3.pending_gap()).to_equal(None)
      })
    },
    count=80,
    max_size=64,
    seed=20260713UL,
  )
}
