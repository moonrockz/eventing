package io.github.moonrockz.eventing.indexeddb

import io.github.moonrockz.eventing.*
import munit.FunSuite

import scala.concurrent.ExecutionContext
import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport

@js.native
@JSImport("fake-indexeddb", "IDBFactory")
private class FakeIDBFactory extends js.Object

@js.native
@JSImport("fake-indexeddb", "IDBKeyRange")
private object FakeIDBKeyRange extends js.Object

class IndexedDbSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  private def freshEnv(): IdbEnvironment =
    IdbEnvironment.custom(new FakeIDBFactory(), FakeIDBKeyRange)

  test("config smart constructors enforce naming, reserved stores, and version bounds") {
    assert(IndexedDbName("").isLeft)
    assert(IndexedDbName("bad\u0000name").isLeft)
    assertEquals(
      ObjectStoreName("eventing_events"),
      Left(IndexedDbConfigError.ReservedStoreName("eventing_events"))
    )
    assert(IndexedDbSchemaVersion(0L).isLeft)
    assert(IndexedDbSchemaVersion(IndexedDbSchemaVersion.MaxValue).isRight)
    assert(IndexedDbSchemaVersion(IndexedDbSchemaVersion.MaxValue + 1L).isLeft)

    val db = IndexedDbName("test-db").toOption.get
    val store = ObjectStoreName("balances").toOption.get
    assertEquals(
      IndexedDbConfig(
        db,
        projectionStores = Seq(ProjectionStoreSpec(store), ProjectionStoreSpec(store))
      ).left.toOption,
      Some(IndexedDbConfigError.DuplicateStoreName("balances"))
    )
  }

  test("IdbEnvironment.unavailable resolves to Left(IndexedDbOpenError.Unavailable)") {
    val cfg = IndexedDbConfig(IndexedDbName("unavail-db").toOption.get).toOption.get
    IndexedDbStore.open(cfg, IdbEnvironment.unavailable).map { res =>
      assert(res.left.exists(_.isInstanceOf[IndexedDbOpenError.Unavailable]))
    }
  }

  test(
    "sequential inline projections observe prior writes, readProjection works, and throwing projection rolls back"
  ) {
    val dbName = IndexedDbName("proj-db").toOption.get
    val balances = ObjectStoreName("balances").toOption.get
    val cfg = IndexedDbConfig(
      database = dbName,
      clock = Clock.fixed(Timestamp(1000L).toOption.get),
      projectionStores = Seq(ProjectionStoreSpec(balances))
    ).toOption.get
    val env = freshEnv()

    val sid = StreamId("acct-1").toOption.get
    val et = EventType("Deposited").toOption.get

    val p1 = IndexedDbInlineProjection(
      keysToRead = _ => Vector(IdbProjectionKey(balances, "acct-1")),
      project = (events, snap) =>
        val prev = snap
          .get(IdbProjectionKey(balances, "acct-1"))
          .collect { case IdbProjectionValue.Json(j) => j.asInt.getOrElse(0) }
          .getOrElse(0)
        val delta = events
          .map(_.data match
            case Payload.Json(obj) => obj.field("amount").flatMap(_.asInt).getOrElse(0)
            case _ => 0)
          .sum
        Right(
          Vector(
            IdbProjectionOp.Put(
              balances,
              "acct-1",
              IdbProjectionValue.Json(JsonValue.fromInt(prev + delta))
            )
          )
        )
    )
    val p2 = IndexedDbInlineProjection(
      keysToRead = _ => Vector(IdbProjectionKey(balances, "acct-1")),
      project = (_, snap) =>
        val cur = snap
          .get(IdbProjectionKey(balances, "acct-1"))
          .collect { case IdbProjectionValue.Json(j) => j.asInt.getOrElse(0) }
          .getOrElse(0)
        Right(
          Vector(
            IdbProjectionOp.Put(
              balances,
              "acct-1-doubled",
              IdbProjectionValue.Json(JsonValue.fromInt(cur * 2))
            )
          )
        )
    )
    val throwingProj = IndexedDbInlineProjection(
      project = (_, _) => throw new RuntimeException("boom")
    )

    for
      opened <- IndexedDbStore.open(cfg, env)
      baseStore = opened.fold(e => fail(s"open failed: $e"), identity)
      store = baseStore.withInlineProjection(p1).withInlineProjection(p2)
      ev1 = ProposedEvent(
        EventId("e1").toOption.get,
        et,
        Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(30)))
      )
      r1 <- store.eventStore.append(sid, ExpectedVersion.NoStream, Vector(ev1))
      _ = assert(r1.isRight, s"append failed: $r1")
      bal <- store.readProjection(balances, "acct-1")
      _ = assertEquals(bal, Right(Some(IdbProjectionValue.Json(JsonValue.fromInt(30)))))
      doubled <- store.readProjection(balances, "acct-1-doubled")
      _ = assertEquals(doubled, Right(Some(IdbProjectionValue.Json(JsonValue.fromInt(60)))))
      // Throwing projection rolls back and leaves store usable
      badStore = store.withInlineProjection(throwingProj)
      ev2 = ProposedEvent(
        EventId("e2").toOption.get,
        et,
        Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(99)))
      )
      r2 <- badStore.eventStore.append(sid, ExpectedVersion.Exact(StreamVersion.first), Vector(ev2))
      _ = assert(r2.isLeft)
      verAfter <- store.eventStore.streamVersion(sid)
      _ = assertEquals(verAfter, Right(Some(StreamVersion.first)))
      _ = store.close()
      _ = assertEquals(store.isClosed, true)
      _ = assertEquals(store.closeReason, Some(IndexedDbCloseReason.Explicit))
    yield ()
  }

  test("Clock.custom serializes concurrent writes and throwing clock fails closed") {
    var ticks = 100L
    val clock = Clock.custom { () =>
      ticks += 10L
      Timestamp(ticks).toOption.get
    }
    val cfg = IndexedDbConfig(IndexedDbName("clock-db").toOption.get, clock = clock).toOption.get
    val et = EventType("Tick").toOption.get

    for
      opened <- IndexedDbStore.open(cfg, freshEnv())
      store = opened.fold(e => fail(s"open failed: $e"), identity)
      f1 = store.eventStore.append(
        StreamId("s1").toOption.get,
        ExpectedVersion.NoStream,
        Vector(ProposedEvent(EventId("c1").toOption.get, et, Payload.Json(JsonValue.Null)))
      )
      f2 = store.eventStore.append(
        StreamId("s2").toOption.get,
        ExpectedVersion.NoStream,
        Vector(ProposedEvent(EventId("c2").toOption.get, et, Payload.Json(JsonValue.Null)))
      )
      r1 <- f1
      r2 <- f2
      ts1 = r1.toOption.get.recordedEvents.head.recordedAt.epochMillis
      ts2 = r2.toOption.get.recordedEvents.head.recordedAt.epochMillis
      _ = assert(ts1 != ts2, s"expected distinct timestamps, got $ts1 and $ts2")
      _ = store.close()
      badCfg = IndexedDbConfig(
        IndexedDbName("bad-clock-db").toOption.get,
        clock = Clock.custom(() => throw new RuntimeException("clock exploded"))
      ).toOption.get
      badOpened <- IndexedDbStore.open(badCfg, freshEnv())
      badStore = badOpened.fold(e => fail(s"open failed: $e"), identity)
      badRes <- badStore.eventStore.append(
        StreamId("s3").toOption.get,
        ExpectedVersion.NoStream,
        Vector(ProposedEvent(EventId("c3").toOption.get, et, Payload.Json(JsonValue.Null)))
      )
      _ = assert(badRes.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      _ = badStore.close()
    yield ()
  }
