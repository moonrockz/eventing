package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*
import munit.FunSuite

class PgModelsSuite extends FunSuite:
  private def ev(pos: Long): StoredEvent[Payload] =
    StoredEvent(
      eventId = EventId(s"e-$pos").toOption.get,
      streamId = StreamId("s-1").toOption.get,
      streamType = None,
      streamVersion = StreamVersion(pos).toOption.get,
      globalPosition = GlobalPosition(pos).toOption.get,
      eventType = EventType("Ev").toOption.get,
      schemaVersion = SchemaVersion.first,
      data = Payload.Json(JsonValue.Null),
      metadata = EventMetadata.empty,
      recordedAt = Timestamp(1000L).toOption.get
    )

  test(
    "PgSchemaName, TablePrefix, PgChannelName, PgConnectionConfig, and PoolConfig validate bounds"
  ) {
    assert(PgSchemaName("public").isRight)
    assert(PgSchemaName("").isLeft)
    assert(PgSchemaName("1bad").isLeft)
    assert(PgSchemaName("a" * 64).isLeft)
    assert(TablePrefix("a" * 45).isRight)
    assert(TablePrefix("a" * 46).isLeft)
    assertEquals(TablePrefix.none.asString, "")
    assert(PgChannelName("events_ch").isRight)
    assert(PgChannelName("bad-ch").isLeft)
    assert(
      PgConnectionConfig(
        host = "localhost",
        port = 5432,
        user = "postgres",
        database = "app"
      ).isRight
    )
    assert(
      PgConnectionConfig(
        host = " localhost",
        port = 5432,
        user = "postgres",
        database = "app"
      ).isLeft
    )
    assert(
      PgConnectionConfig(host = "localhost", port = 0, user = "postgres", database = "app").isLeft
    )
    assert(PoolConfig(minConnections = 2, maxConnections = 1).isLeft)
    assert(PoolConfig(minConnections = 0, maxConnections = 8).isRight)
    assertEquals(CallbackTimeout(0), Left(PgConfigError.NonPositiveCallbackTimeout(0)))
    assertEquals(CallbackTimeout(-10), Left(PgConfigError.NonPositiveCallbackTimeout(-10)))
    assert(CallbackTimeout(1).isRight)
    assert(CallbackTimeout(Int.MaxValue).isRight)
  }

  test("PgXid8 handles full unsigned 64-bit range and PgTxSnapshot enforces xmin <= xmax") {
    val big = PgXid8.parse("18446744073709551615").toOption.get
    val small = PgXid8.parse("42").toOption.get
    assert(small < big)
    assert(PgXid8.parse("0").isLeft)
    assert(PgTxSnapshot(big, small).isLeft)
    val snap = PgTxSnapshot(small, big).toOption.get
    assert(snap.provesCompleted(small))
    assert(!snap.provesCompleted(big))
  }

  test(
    "SequenceGapTracker holds gaps while writers are active, warns on stall, and skips only when xmin >= observedXmax"
  ) {
    var nowMs = 1000L
    val clock = Clock.custom(() => Timestamp(nowMs).toOption.get)
    val policy = GapPolicy(stallWarningThreshold = DurationMillis(500L).toOption.get)
    val t0 = SequenceGapTracker(clock, policy)

    // Gap at pos 2 (events 1 and 3 visible)
    val s1 = PgTxSnapshot.parse("10", "20").toOption.get
    val (t1, r1) = t0.advance(Vector(ev(1), ev(3)), s1)
    assertEquals(r1.deliverable.map(_.globalPosition.toLong), Vector(1L))
    assertEquals(r1.nextCheckpoint.map(_.toLong), Some(1L))
    assertEquals(r1.status, CatchUpStatus.Delivered)
    assertEquals(r1.pendingGap.map(_.missingFrom.toLong), Some(2L))

    // Still holding at pos 2 after 100ms (below stall threshold)
    nowMs = 1100L
    val s2 = PgTxSnapshot.parse("15", "25").toOption.get
    val (t2, r2) = t1.advance(Vector(ev(3)), s2)
    assertEquals(r2.deliverable, Vector.empty)
    assertEquals(
      r2.status,
      CatchUpStatus.HoldingGap(GlobalPosition(2L).toOption.get, PgXid8.parse("20").toOption.get)
    )

    // Elapsed >= 500ms still does NOT skip because xmin (19) < observedXmax (20)
    nowMs = 1600L
    val s3 = PgTxSnapshot.parse("19", "25").toOption.get
    val (t3, r3) = t2.advance(Vector(ev(3)), s3)
    assertEquals(r3.deliverable, Vector.empty)
    assertEquals(
      r3.status,
      CatchUpStatus.WaitingForActiveWriters(
        GlobalPosition(2L).toOption.get,
        DurationMillis(600L).toOption.get
      )
    )

    // Now xmin (20) >= observedXmax (20): gap at 2 is proven permanent -> advance past it!
    nowMs = 1700L
    val s4 = PgTxSnapshot.parse("20", "25").toOption.get
    val (t4, r4) = t3.advance(Vector(ev(3), ev(4)), s4)
    assertEquals(r4.deliverable.map(_.globalPosition.toLong), Vector(3L, 4L))
    assertEquals(r4.nextCheckpoint.map(_.toLong), Some(4L))
    assertEquals(
      r4.status,
      CatchUpStatus.AdvancedPastPermanentGap(
        SkippedGap(GlobalPosition(2L).toOption.get, GlobalPosition(2L).toOption.get)
      )
    )
    assertEquals(t4.pendingGap, None)
  }
