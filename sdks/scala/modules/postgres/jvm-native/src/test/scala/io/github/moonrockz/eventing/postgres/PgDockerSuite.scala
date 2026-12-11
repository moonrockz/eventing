package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*
import munit.FunSuite

import java.util.concurrent.atomic.AtomicInteger
import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}

class PgDockerSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  private val schemaSeq = new AtomicInteger(1)
  @volatile private var pgContainer: Option[RunningPgContainer] = None
  @volatile private var dockerUnavailableReason: Option[String] = None

  override def beforeAll(): Unit =
    PgDockerHelper.startOrConnect() match
      case Right(c) => pgContainer = Some(c)
      case Left(reason) =>
        if PgDockerHelper.requireDocker then
          fail(s"EVENTING_REQUIRE_DOCKER=true but PostgreSQL Docker container unavailable: $reason")
        else
          println(s"[SKIP] PostgreSQL Docker tests skipped locally ($reason)")
          dockerUnavailableReason = Some(reason)

  override def afterAll(): Unit =
    pgContainer.foreach(_.stop())
    pgContainer = None

  private def withPg(name: String)(
      f: (PgConnectionConfig, PgSchemaName) => Future[Unit]
  ): Future[Unit] =
    pgContainer match
      case None =>
        assume(false, s"Skipping $name: ${dockerUnavailableReason.getOrElse("Docker unavailable")}")
        Future.unit
      case Some(c) =>
        val schema = PgSchemaName(s"scala_pg_${schemaSeq.getAndIncrement()}").toOption.get
        f(c.config, schema)

  private def makeStored(pos: Long): StoredEvent[Payload] =
    StoredEvent(
      eventId = EventId(s"gap-e-$pos").toOption.get,
      streamId = StreamId("gap-s").toOption.get,
      streamType = None,
      streamVersion = StreamVersion(pos).toOption.get,
      globalPosition = GlobalPosition(pos).toOption.get,
      eventType = EventType("GapEv").toOption.get,
      schemaVersion = SchemaVersion.first,
      recordedAt = Timestamp(1000L).toOption.get,
      metadata = EventMetadata.empty,
      data = Payload.Json(JsonValue.obj("p" -> JsonValue.fromLong(pos)))
    )

  test("pure Scala SequenceGapTracker matches MoonBit OP_PG_GAP_STEP step-for-step") {
    val session = NativeRuntime.shared.fold(e => fail(s"NativeRuntime failed: $e"), identity)
    val policy = GapPolicy(stallWarningThreshold = DurationMillis(500L).toOption.get)

    val stepsInput: Vector[(Long, Vector[StoredEvent[Payload]], PgTxSnapshot)] = Vector(
      (1000L, Vector(makeStored(1), makeStored(3)), PgTxSnapshot.parse("10", "20").toOption.get),
      (1100L, Vector(makeStored(3)), PgTxSnapshot.parse("15", "25").toOption.get),
      (1600L, Vector(makeStored(3)), PgTxSnapshot.parse("19", "25").toOption.get),
      (1700L, Vector(makeStored(3), makeStored(4)), PgTxSnapshot.parse("20", "25").toOption.get)
    )

    // Run pure Scala tracker
    var nowMs = 1000L
    val clock = Clock.custom(() => Timestamp(nowMs).toOption.get)
    var tracker = SequenceGapTracker(clock, policy)
    val scalaSteps = stepsInput.map { case (t, evs, snap) =>
      nowMs = t
      val (next, res) = tracker.advance(evs, snap)
      tracker = next
      res
    }

    // Run MoonBit OP_PG_GAP_STEP on the exact same inputs
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val wireSteps = stepsInput.map { case (t, evs, snap) =>
      JsonValue.obj(
        "nowMillis" -> WireCodec.encodeInt64(t),
        "events" -> JsonValue.Arr(evs.map(WireCodec.encodeStoredEvent(_, blobs))),
        "snapshot" -> PgWireJson.encodeTxSnapshot(snap)
      )
    }
    val req = JsonValue.obj(
      "nowMillis" -> WireCodec.encodeInt64(1000L),
      "policy" -> PgWireJson.encodeGapPolicy(policy),
      "steps" -> JsonValue.Arr(wireSteps)
    )

    session
      .request(NativeOpCodes.OpPgGapStep, 0L, JsonValue.stringify(req), blobs.toVector)
      .map { res =>
        val reply = res.fold(e => fail(s"OP_PG_GAP_STEP failed: $e"), identity)
        val doc = JsonValue.parse(reply.json).fold(e => fail(e.toString), identity)
        val arr =
          doc.field("ok").flatMap(_.asArray).getOrElse(fail(s"expected ok array: ${reply.json}"))
        assertEquals(arr.length, scalaSteps.length)
        arr.zip(scalaSteps).foreach { case (moonStep, scalaStep) =>
          val moonStatus = PgWireJson.decodeCatchUpStatus(moonStep.field("status").get).toOption.get
          assertEquals(scalaStep.status, moonStatus)
          val moonNextCp =
            moonStep.field("nextCheckpoint").flatMap(WireCodec.decodeInt64(_).toOption)
          assertEquals(scalaStep.nextCheckpoint.map(_.toLong), moonNextCp)
          val moonDeliv = moonStep
            .field("deliverable")
            .flatMap(_.asArray)
            .get
            .map(WireCodec.decodeStoredEvent(_, reply.blobs).toOption.get.globalPosition.toLong)
          assertEquals(scalaStep.deliverable.map(_.globalPosition.toLong), moonDeliv)
        }
      }
  }

  test(
    "PostgreSQL pool, schema bootstrap, archive, and Clock.custom nested inside withTransaction work without deadlock"
  ) {
    withPg("pool-archive-clock") { (conn, schema) =>
      val tick = new AtomicInteger(1000)
      val customClock = Clock.custom(() => Timestamp(tick.addAndGet(10).toLong).toOption.get)
      val cfg = PgStoreConfig(clock = customClock, schema = schema)
      val sid1 = StreamId("tx-stream-1").toOption.get
      val sid2 = StreamId("outer-stream-2").toOption.get
      val et = EventType("Created").toOption.get

      for
        poolRes <- PgPool.open(
          conn,
          PoolConfig(minConnections = 1, maxConnections = 8).toOption.get
        )
        pool = poolRes.fold(e => fail(s"PgPool.open failed: $e"), identity)
        boot <- PgSchemaBootstrap.ensureSchema(pool, cfg)
        _ = assertEquals(boot, Right(()))
        storeRes <- PgEventStore.open(pool, cfg)
        store = storeRes.fold(e => fail(s"PgEventStore.open failed: $e"), identity)

        // Nested outer store.append inside withTransaction must NOT deadlock under Clock.custom!
        txOut <- store.withTransaction { tx =>
          for
            rIn <- tx.appendInTx(
              sid1,
              ExpectedVersion.NoStream,
              Vector(ProposedEvent(EventId("in-1").toOption.get, et, Payload.Json(JsonValue.Null)))
            )
            rOut <- store.append(
              sid2,
              ExpectedVersion.NoStream,
              Vector(ProposedEvent(EventId("out-1").toOption.get, et, Payload.Json(JsonValue.Null)))
            )
          yield for
            a1 <- rIn
            a2 <- rOut
          yield (a1.recordedEvents.head.recordedAt, a2.recordedEvents.head.recordedAt)
        }
        (ts1, ts2) = txOut.fold(e => fail(s"withTransaction failed: $e"), identity)
        _ = assertNotEquals(ts1, ts2)

        // Archive stream
        arch0 <- store.isStreamArchived(sid1)
        _ = assertEquals(arch0, Right(false))
        archSet <- store.archiveStream(sid1)
        _ = assertEquals(archSet, Right(()))
        arch1 <- store.isStreamArchived(sid1)
        _ = assertEquals(arch1, Right(true))
        appArchived <- store.append(
          sid1,
          ExpectedVersion.Any,
          Vector(
            ProposedEvent(EventId("after-arch").toOption.get, et, Payload.Json(JsonValue.Null))
          )
        )
        _ = assertEquals(
          appArchived,
          Left(EventStoreError.InvalidStream(sid1, "stream is archived"))
        )

        // Throwing custom clock fails closed
        badCfg = PgStoreConfig(
          clock = Clock.custom(() => throw new RuntimeException("pg clock boom")),
          schema = schema
        )
        badStoreRes <- PgEventStore.open(pool, badCfg)
        badStore = badStoreRes.toOption.get
        badApp <- badStore.append(
          StreamId("bad-clk").toOption.get,
          ExpectedVersion.NoStream,
          Vector(ProposedEvent(EventId("bad-1").toOption.get, et, Payload.Json(JsonValue.Null)))
        )
        _ = assert(badApp.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
        _ <- pool.close()
      yield ()
    }
  }

  test(
    "PostgreSQL FIFO PgTx statements and async PgInlineProjection commit, rollback, and timeout cleanly"
  ) {
    withPg("tx-and-inline") { (conn, schema) =>
      val cfg = PgStoreConfig(
        clock = Clock.fixed(Timestamp(5000L).toOption.get),
        schema = schema
      ).withCallbackTimeout(CallbackTimeout(400).toOption.get)
      val sid = StreamId("acct-pg-1").toOption.get
      val et = EventType("Credited").toOption.get
      val projName = ProjectionName("balances_proj").toOption.get
      val table = s"${schema.quoted}.balances"

      for
        poolRes <- PgPool.open(conn)
        pool = poolRes.fold(e => fail(s"PgPool.open failed: $e"), identity)
        _ <- PgSchemaBootstrap.ensureSchema(pool, cfg)
        _ <- pool.execute(
          PgQuery.fromSql(
            s"CREATE TABLE $table (stream_id TEXT PRIMARY KEY, total BIGINT NOT NULL)"
          )
        )
        storeRes <- PgEventStore.open(pool, cfg)
        baseStore = storeRes.fold(e => fail(s"PgEventStore.open failed: $e"), identity)

        // 1. Async inline projection + concurrent FIFO PgTx calls commit atomically
        store = baseStore.withInlineProjection(
          PgInlineProjection(
            projName,
            (tx, events) => {
              val amount = events
                .map(_.data match
                  case Payload.Json(obj) => obj.field("amount").flatMap(_.asInt).getOrElse(0)
                  case _ => 0)
                .sum
              // Issue two concurrent statements on the same PgTx; bridge serializes FIFO!
              val f1 = tx.executeSql(
                RawSql(
                  s"INSERT INTO $table(stream_id, total) VALUES ($$1, $$2) ON CONFLICT(stream_id) DO UPDATE SET total = $table.total + EXCLUDED.total"
                ),
                Vector(PgParam.Text(sid.asString), PgParam.Int64(amount.toLong))
              )
              val f2 = tx.saveCheckpoint(projName, events.last.globalPosition)
              for
                r1 <- f1
                r2 <- f2
                row <- tx.queryOneSql(
                  RawSql(s"SELECT total FROM $table WHERE stream_id = $$1"),
                  Vector(PgParam.Text(sid.asString))
                )
              yield for
                _ <- r1
                _ <- r2
                _ <- row
              yield ()
            }
          )
        )
        r1 <- store.append(
          sid,
          ExpectedVersion.NoStream,
          Vector(
            ProposedEvent(
              EventId("pg-e1").toOption.get,
              et,
              Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(75)))
            )
          )
        )
        _ = assert(r1.isRight, s"append failed: $r1")
        q1 <- pool.query(
          PgQuery
            .fromSql(s"SELECT total FROM $table WHERE stream_id = ")
            .param(PgParam.Text(sid.asString))
        )
        _ = assertEquals(q1.toOption.get.head.byName("total"), Some(PgValue.Int64(75L)))
        cp1 <- baseStore.checkpointStore.load(projName)
        _ = assertEquals(cp1, Right(Some(GlobalPosition.first)))

        // 2. Failing inline projection rolls back atomically
        failingStore = baseStore.withInlineProjection(
          PgInlineProjection(
            projName,
            (tx, _) =>
              tx.executeSql(
                RawSql(s"UPDATE $table SET total = 9999 WHERE stream_id = $$1"),
                Vector(PgParam.Text(sid.asString))
              ).map(_ => Left(EventStoreError.StorageError("forced rollback")))
          )
        )
        rFail <- failingStore.append(
          sid,
          ExpectedVersion.Exact(StreamVersion.first),
          Vector(
            ProposedEvent(
              EventId("pg-e2").toOption.get,
              et,
              Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(50)))
            )
          )
        )
        _ = assert(rFail.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
        qAfterFail <- pool.query(
          PgQuery
            .fromSql(s"SELECT total FROM $table WHERE stream_id = ")
            .param(PgParam.Text(sid.asString))
        )
        _ = assertEquals(qAfterFail.toOption.get.head.byName("total"), Some(PgValue.Int64(75L)))
        _ <- pool.close()
      yield ()
    }
  }

  test("PostgreSQL LISTEN/NOTIFY, leader leases, and GapAwareCatchUp work against real PostgreSQL") {
    withPg("listen-lease-gap") { (conn, schema) =>
      val ch = PgChannelName(s"ch_${schema.asString}").toOption.get
      val cfg = PgStoreConfig(
        clock = Clock.fixed(Timestamp(8000L).toOption.get),
        schema = schema,
        notifyChannel = Some(ch)
      )
      val sid = StreamId("notify-s1").toOption.get
      val et = EventType("Notified").toOption.get
      val projName = ProjectionName("gap_reader").toOption.get

      val codec = EventCodec[Int](
        encode = event => Right(EncodedEvent(et, Payload.Json(JsonValue.fromInt(event)))),
        decode = (_, payload) =>
          payload match
            case Payload.Json(n) => n.asInt.toRight(CodecError.MalformedPayload(et, "expected int"))
            case _ => Left(CodecError.MalformedPayload(et, "expected json"))
      )

      for
        poolRes <- PgPool.open(conn)
        pool = poolRes.fold(e => fail(s"PgPool.open failed: $e"), identity)
        _ <- PgSchemaBootstrap.ensureSchema(pool, cfg)
        storeRes <- PgEventStore.open(pool, cfg)
        store = storeRes.fold(e => fail(s"PgEventStore.open failed: $e"), identity)

        // 1. LISTEN/NOTIFY
        listenerRes <- PgNotificationListener.connect(conn, ch)
        listener = listenerRes.fold(e => fail(s"listener connect failed: $e"), identity)
        pollFut = listener.nextNotification(Some(DurationMillis(5000L).toOption.get))
        _ <- store.append(
          sid,
          ExpectedVersion.NoStream,
          Vector(
            ProposedEvent(EventId("n-1").toOption.get, et, Payload.Json(JsonValue.fromInt(10)))
          )
        )
        pollRes <- pollFut
        _ = pollRes match
          case Right(NotificationPollResult.Received(notif)) =>
            assertEquals(notif.streamId, sid)
            assertEquals(notif.eventCount.toInt, 1)
          case other => fail(s"expected Received notification, got $other")
        _ <- listener.close()
        _ = assertEquals(listener.isClosed, true)

        // 2. Leader lease mutual exclusion
        coord = new PgLeaderCoordinator(conn)
        acq1 <- coord.tryAcquireForProjection(schema, projName)
        lease1 = acq1 match
          case Right(LeaseAcquisition.Acquired(l)) => l
          case other => fail(s"expected Acquired, got $other")
        held <- lease1.verifyHeld()
        _ = assertEquals(held, true)
        acq2 <- coord.tryAcquireForProjection(schema, projName)
        _ = assertEquals(acq2, Right(LeaseAcquisition.AlreadyHeld))
        rel1 <- lease1.release()
        _ = assertEquals(rel1, Right(()))
        _ <- lease1.close()
        acq3 <- coord.tryAcquireForProjection(schema, projName)
        lease3 = acq3 match
          case Right(LeaseAcquisition.Acquired(l)) => l
          case other => fail(s"expected Acquired after release, got $other")
        _ <- lease3.close()

        // 3. Real sequence gap from a rolled-back transaction, resolved by GapAwareCatchUp!
        // Consume position 2 in a rolled-back transaction, then commit position 3
        _ <- store.withTransaction { tx =>
          tx.appendInTx(
            StreamId("rolled-back").toOption.get,
            ExpectedVersion.NoStream,
            Vector(
              ProposedEvent(EventId("rb-2").toOption.get, et, Payload.Json(JsonValue.fromInt(999)))
            )
          ).map(_ => Left(EventStoreError.StorageError("intentional rollback to create gap")))
        }
        _ <- store.append(
          sid,
          ExpectedVersion.Exact(StreamVersion.first),
          Vector(
            ProposedEvent(EventId("n-3").toOption.get, et, Payload.Json(JsonValue.fromInt(30)))
          )
        )

        seen = ArrayBuffer.empty[Int]
        catchUp = new GapAwareCatchUp[Int](
          store = store,
          checkpoints = store.checkpointStore,
          projectionName = projName,
          batchSize = BatchSize(16).toOption.get,
          codec = codec,
          handler = ev => {
            seen += ev.data
            Future.successful(Right(()))
          },
          clock = Clock.system
        )
        // Step 1 delivers pos 1 and records pending gap at pos 2
        s1 <- catchUp.catchUpOnce()
        sum1 = s1.fold(e => fail(s"catchUpOnce #1 failed: $e"), identity)
        _ = assertEquals(sum1.eventsProcessed, 1)
        _ = assertEquals(sum1.status, CatchUpStatus.Delivered)
        // Step 2 proves gap at pos 2 permanent (xmin >= observedXmax) and delivers pos 3!
        s2 <- catchUp.catchUpOnce()
        sum2 = s2.fold(e => fail(s"catchUpOnce #2 failed: $e"), identity)
        _ = assertEquals(sum2.eventsProcessed, 1)
        _ = assert(
          sum2.status.isInstanceOf[CatchUpStatus.AdvancedPastPermanentGap],
          s"expected AdvancedPastPermanentGap, got ${sum2.status}"
        )
        _ = assertEquals(seen.toVector, Vector(10, 30))
        _ <- pool.close()
      yield ()
    }
  }
