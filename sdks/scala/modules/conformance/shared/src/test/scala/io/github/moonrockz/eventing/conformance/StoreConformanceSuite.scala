package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*
import munit.FunSuite

import scala.concurrent.{ExecutionContext, Future}

final case class StoreContext(
    events: EventStore,
    checkpoints: CheckpointStore,
    snapshots: SnapshotStore,
    close: () => Future[Unit]
)

trait StoreHarness:
  def name: String
  def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext]

trait StoreConformanceSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  protected val fixedTs: Timestamp = Timestamp(1700000000000L).toOption.get

  private def unwrap[E, A](res: Either[E, A], label: String = ""): A =
    res.fold(e => fail(s"expected Right($label), got Left($e)"), identity)

  private def makeEvent(id: String, eventType: String, n: Int): ProposedEvent =
    ProposedEvent(
      unwrap(EventId(id), id),
      unwrap(EventType(eventType), eventType),
      Payload.Json(JsonValue.obj("n" -> JsonValue.fromInt(n)))
    )

  private def withStore[A](harness: StoreHarness)(f: StoreContext => Future[A]): Future[A] =
    harness.create(fixedTs).flatMap { ctx =>
      f(ctx).transformWith { res =>
        ctx.close().transform(_ => res)
      }
    }

  protected def registerStoreHarness(harness: StoreHarness): Unit =
    test(
      s"[conformance:${harness.name}] optimistic concurrency (Any, NoStream, StreamExists, Exact), empty batch, and idempotent duplicate IDs"
    ) {
      withStore(harness) { ctx =>
        val s1 = unwrap(StreamId("order-1"))
        val st = unwrap(StreamType("order"))
        for
          v0 <- ctx.events.streamVersion(s1)
          _ = assertEquals(unwrap(v0), None)
          r0 <- ctx.events.readStream(s1)
          _ = assertEquals(unwrap(r0), Vector.empty)

          emptyRes <- ctx.events.append(s1, ExpectedVersion.Any, Vector.empty, Some(st))
          _ = assertEquals(unwrap(emptyRes).recordedEvents, Vector.empty)

          missingErr <- ctx.events.append(
            s1,
            ExpectedVersion.StreamExists,
            Vector(makeEvent("e-0", "order.created.v1", 0)),
            Some(st)
          )
          _ = assert(
            missingErr.left.exists(_.isInstanceOf[EventStoreError.ConcurrencyConflict]),
            s"expected ConcurrencyConflict, got $missingErr"
          )

          r1 <- ctx.events.append(
            s1,
            ExpectedVersion.NoStream,
            Vector(
              makeEvent("e-1", "order.created.v1", 1),
              makeEvent("e-2", "order.updated.v1", 2)
            ),
            Some(st)
          )
          a1 = unwrap(r1, "append NoStream")
          _ = assertEquals(a1.nextExpectedVersion.map(_.toLong), Some(2L))
          _ = assertEquals(a1.recordedEvents.length, 2)
          _ = assertEquals(a1.recordedEvents.head.recordedAt, fixedTs)
          v1 <- ctx.events.streamVersion(s1)
          _ = assertEquals(unwrap(v1).map(_.toLong), Some(2L))

          existsErr <- ctx.events.append(
            s1,
            ExpectedVersion.NoStream,
            Vector(makeEvent("e-3", "order.updated.v1", 3))
          )
          _ = assert(existsErr.left.exists(_.isInstanceOf[EventStoreError.ConcurrencyConflict]))

          wrongExact <- ctx.events.append(
            s1,
            ExpectedVersion.Exact(StreamVersion.first),
            Vector(makeEvent("e-3", "order.updated.v1", 3))
          )
          _ = assert(wrongExact.left.exists(_.isInstanceOf[EventStoreError.ConcurrencyConflict]))

          r2 <- ctx.events.append(
            s1,
            ExpectedVersion.Exact(unwrap(StreamVersion(2L))),
            Vector(makeEvent("e-3", "order.updated.v1", 3))
          )
          _ = assertEquals(unwrap(r2).nextExpectedVersion.map(_.toLong), Some(3L))

          r3 <- ctx.events.append(
            s1,
            ExpectedVersion.StreamExists,
            Vector(makeEvent("e-4", "order.updated.v1", 4))
          )
          _ = assertEquals(unwrap(r3).nextExpectedVersion.map(_.toLong), Some(4L))

          r4 <- ctx.events.append(
            s1,
            ExpectedVersion.Any,
            Vector(makeEvent("e-5", "order.updated.v1", 5))
          )
          _ = assertEquals(unwrap(r4).nextExpectedVersion.map(_.toLong), Some(5L))

          dup <- ctx.events.append(
            s1,
            ExpectedVersion.NoStream,
            Vector(
              makeEvent("e-1", "order.created.v1", 1),
              makeEvent("e-2", "order.updated.v1", 2)
            ),
            Some(st)
          )
          d = unwrap(dup, "idempotent duplicate")
          _ = assertEquals(d.recordedEvents.length, 2)
          _ = assertEquals(d.recordedEvents(0).eventId.asString, "e-1")
          _ = assertEquals(d.recordedEvents(0).streamVersion.toLong, 1L)
          vFinal <- ctx.events.streamVersion(s1)
          _ = assertEquals(unwrap(vFinal).map(_.toLong), Some(5L))
        yield ()
      }
    }

    test(
      s"[conformance:${harness.name}] forward/backward stream reads, global readAll pagination, and streamType filtering"
    ) {
      withStore(harness) { ctx =>
        val sA = unwrap(StreamId("acct-1"))
        val sB = unwrap(StreamId("order-1"))
        val tAcct = unwrap(StreamType("account"))
        val tOrder = unwrap(StreamType("order"))
        for
          _ <- ctx.events.append(
            sA,
            ExpectedVersion.NoStream,
            Vector(
              makeEvent("a-1", "acct.v1", 1),
              makeEvent("a-2", "acct.v1", 2),
              makeEvent("a-3", "acct.v1", 3)
            ),
            Some(tAcct)
          )
          _ <- ctx.events.append(
            sB,
            ExpectedVersion.NoStream,
            Vector(makeEvent("o-1", "order.v1", 10), makeEvent("o-2", "order.v1", 20)),
            Some(tOrder)
          )
          fwd <- ctx.events.readStream(
            sA,
            ReadStreamOptions(
              fromVersion = Some(unwrap(StreamVersion(2L))),
              batchSize = Some(unwrap(BatchSize(2))),
              direction = ReadDirection.Forward
            )
          )
          _ = assertEquals(unwrap(fwd).map(_.eventId.asString), Vector("a-2", "a-3"))

          bwd <- ctx.events.readStream(
            sA,
            ReadStreamOptions(
              batchSize = Some(unwrap(BatchSize(2))),
              direction = ReadDirection.Backward
            )
          )
          _ = assertEquals(unwrap(bwd).map(_.eventId.asString), Vector("a-3", "a-2"))

          p1 <- ctx.events.readAll(ReadAllOptions(batchSize = Some(unwrap(BatchSize(2)))))
          page1 = unwrap(p1)
          _ = assertEquals(page1.length, 2)
          p2 <- ctx.events.readAll(
            ReadAllOptions(
              afterPosition = Some(page1(1).globalPosition),
              batchSize = Some(unwrap(BatchSize(10)))
            )
          )
          page2 = unwrap(p2)
          _ = assertEquals(page2.length, 3)
          _ = assertEquals(
            (page1 ++ page2).map(_.eventId.asString),
            Vector("a-1", "a-2", "a-3", "o-1", "o-2")
          )

          pastMax <- ctx.events.readAll(
            ReadAllOptions(
              afterPosition = Some(unwrap(GlobalPosition(Long.MaxValue))),
              streamType = Some(tOrder)
            )
          )
          _ = assertEquals(unwrap(pastMax), Vector.empty)

          ordersOnly <- ctx.events.readAll(ReadAllOptions(streamType = Some(tOrder)))
          _ = assertEquals(unwrap(ordersOnly).map(_.eventId.asString), Vector("o-1", "o-2"))
        yield ()
      }
    }

    test(
      s"[conformance:${harness.name}] binary/JSON immutability, __proto__ metadata, checkpoints, and snapshots"
    ) {
      withStore(harness) { ctx =>
        val s1 = unwrap(StreamId("imm-1"))
        val ct = unwrap(ContentType("application/octet-stream"))
        val inputBytes = Array[Byte](1, 2, 3, 4)
        val meta = EventMetadata.empty
          .withCustom("__proto__", "safe-value")
          .withCustom("tenant", "alpha")
          .withCorrelationId(Some(unwrap(CorrelationId("corr-1"))))
          .withCausationId(Some(unwrap(CausationId("cause-1"))))

        val binPayload = Payload.binary(inputBytes, ct)
        inputBytes(0) = 99

        val proj = unwrap(ProjectionName("proj-alpha"))
        for
          _ <- ctx.events.append(
            s1,
            ExpectedVersion.NoStream,
            Vector(
              ProposedEvent(
                unwrap(EventId("imm-json")),
                unwrap(EventType("imm.json.v1")),
                Payload.Json(JsonValue.obj("nested" -> JsonValue.obj("x" -> JsonValue.fromInt(1)))),
                metadata = meta
              ),
              ProposedEvent(
                unwrap(EventId("imm-bin")),
                unwrap(EventType("imm.bin.v1")),
                binPayload
              )
            )
          )
          read <- ctx.events.readStream(s1)
          evs = unwrap(read)
          _ = assertEquals(evs.length, 2)
          _ = assertEquals(evs(0).metadata.get("__proto__"), Some("safe-value"))
          _ = assertEquals(evs(0).metadata.get("tenant"), Some("alpha"))
          _ = assertEquals(evs(0).metadata.correlationId.map(_.asString), Some("corr-1"))
          _ = assertEquals(evs(0).metadata.causationId.map(_.asString), Some("cause-1"))
          _ = evs(1).data match
            case Payload.Binary(b) =>
              val copy = b.toByteArray
              assertEquals(copy.toSeq, Seq[Byte](1, 2, 3, 4))
              copy(0) = 42
              assertEquals(b.toByteArray.toSeq, Seq[Byte](1, 2, 3, 4))
            case other => fail(s"expected binary payload, got $other")

          cp0 <- ctx.checkpoints.load(proj)
          _ = assertEquals(unwrap(cp0), None)
          _ <- ctx.checkpoints.save(proj, unwrap(GlobalPosition(2L)))
          cp1 <- ctx.checkpoints.load(proj)
          _ = assertEquals(unwrap(cp1).map(_.toLong), Some(2L))
          _ <- ctx.checkpoints.save(proj, unwrap(GlobalPosition(5L)))
          cp2 <- ctx.checkpoints.load(proj)
          _ = assertEquals(unwrap(cp2).map(_.toLong), Some(5L))

          sn0 <- ctx.snapshots.load(s1)
          _ = assertEquals(unwrap(sn0), None)
          _ <- ctx.snapshots.save(
            Snapshot(
              s1,
              StreamVersion.first,
              Payload.Json(JsonValue.obj("balance" -> JsonValue.fromInt(100))),
              fixedTs,
              SchemaVersion.first
            )
          )
          sn1 <- ctx.snapshots.load(s1)
          s1Loaded = unwrap(sn1).getOrElse(fail("missing snapshot 1"))
          _ = assertEquals(s1Loaded.streamVersion.toLong, 1L)
          _ = assertEquals(
            s1Loaded.payload,
            Payload.Json(JsonValue.obj("balance" -> JsonValue.fromInt(100)))
          )

          _ <- ctx.snapshots.save(
            Snapshot(
              s1,
              unwrap(StreamVersion(2L)),
              Payload.binary(Array[Byte](7, 8), ct),
              fixedTs,
              unwrap(SchemaVersion(2))
            )
          )
          sn2 <- ctx.snapshots.load(s1)
          s2Loaded = unwrap(sn2).getOrElse(fail("missing snapshot 2"))
          _ = assertEquals(s2Loaded.streamVersion.toLong, 2L)
          _ = assertEquals(s2Loaded.schemaVersion.toInt, 2)
          _ = assertEquals(s2Loaded.payload, Payload.binary(Array[Byte](7, 8), ct))
        yield ()
      }
    }
