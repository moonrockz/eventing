package io.github.moonrockz.eventing.sqlite

import io.github.moonrockz.eventing.*
import munit.FunSuite

import java.nio.file.{Files, Path}
import java.util.concurrent.{CountDownLatch, TimeUnit}
import scala.concurrent.{ExecutionContext, Future}

class SqliteNativeSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  private def deleteRec(path: Path): Unit =
    if Files.exists(path) then
      if Files.isDirectory(path) then
        val s = Files.list(path)
        try
          val it = s.iterator()
          while it.hasNext do deleteRec(it.next())
        finally s.close()
      val _ = Files.deleteIfExists(path)

  private def withTempDir[A](f: Path => Future[A]): Future[A] =
    val dir = Files.createTempDirectory("eventing-scala-sqlite-native-")
    f(dir).transformWith { res =>
      deleteRec(dir)
      Future.fromTry(res)
    }

  test("file-backed SQLite persists across reopen in both Wal and Delete journal modes") {
    val modes = List(FileJournalMode.Wal, FileJournalMode.Delete)
    modes.foldLeft(Future.unit) { (acc, mode) =>
      acc.flatMap { _ =>
        withTempDir { dir =>
          val dbPath = SqliteFilePath(dir.resolve(s"test-$mode.db").toString).toOption.get
          val cfg = SqliteConfig
            .file(
              dbPath,
              clock = Clock.fixed(Timestamp(4000L).toOption.get),
              journalMode = Some(mode)
            )
            .withBusyTimeout(BusyTimeout(2000).toOption.get)
          val sid = StreamId("file-stream").toOption.get
          val et = EventType("Saved").toOption.get
          val ct = ContentType("application/octet-stream").toOption.get
          val proj = ProjectionName("p-file").toOption.get

          for
            open1 <- SqliteDatabase.open(cfg)
            db1 = open1.fold(e => fail(s"open1 failed: $e"), identity)
            _ <- db1.eventStore.append(
              sid,
              ExpectedVersion.NoStream,
              Vector(
                ProposedEvent(
                  EventId("fe1").toOption.get,
                  et,
                  Payload.binary(Array[Byte](5, 6, 7), ct)
                )
              )
            )
            _ <- db1.checkpointStore.save(proj, GlobalPosition(1L).toOption.get)
            _ <- db1.close()
            _ = assertEquals(db1.isClosed, true)

            open2 <- SqliteDatabase.open(cfg)
            db2 = open2.fold(e => fail(s"open2 failed: $e"), identity)
            evs <- db2.eventStore.readStream(sid)
            _ = assertEquals(evs.toOption.get.head.data, Payload.binary(Array[Byte](5, 6, 7), ct))
            cp <- db2.checkpointStore.load(proj)
            _ = assertEquals(cp, Right(Some(GlobalPosition(1L).toOption.get)))
            _ <- db2.close()
          yield ()
        }
      }
    }
  }

  test(
    "SQLite inline projections support unrelated-thread concurrency without false re-entrancy, same-thread re-entrancy rejection, throw/stale-tx/timeout rollback"
  ) {
    val sid = StreamId("acct-1").toOption.get
    val otherSid = StreamId("acct-2").toOption.get
    val et = EventType("Deposited").toOption.get
    var stashedTx: Option[SqliteTransaction] = None

    assertEquals(CallbackTimeout(0), Left(SqliteConfigError.NonPositiveCallbackTimeout(0)))
    assertEquals(CallbackTimeout(-1), Left(SqliteConfigError.NonPositiveCallbackTimeout(-1)))
    assert(CallbackTimeout(1).isRight)
    assert(CallbackTimeout(Int.MaxValue).isRight)

    for
      opened <- SqliteDatabase.open(
        SqliteConfig
          .inMemory(Clock.fixed(Timestamp(2000L).toOption.get))
          .withCallbackTimeout(CallbackTimeout(250).toOption.get)
      )
      db = opened.fold(e => fail(s"open failed: $e"), identity)
      _ <- db.execute("CREATE TABLE balances (stream_id TEXT PRIMARY KEY, total INTEGER NOT NULL)")

      // 1. Concurrent unrelated-thread append while projection is paused mid-flight
      inProj = new CountDownLatch(1)
      resumeProj = new CountDownLatch(1)
      store = db.eventStore.withInlineProjection { (tx, events) =>
        stashedTx = Some(tx)
        inProj.countDown()
        val ok = resumeProj.await(5, TimeUnit.SECONDS)
        if !ok then Left(EventStoreError.StorageError("resume latch timed out"))
        else
          val delta = events
            .map(_.data match
              case Payload.Json(obj) => obj.field("amount").flatMap(_.asInt).getOrElse(0)
              case _ => 0)
            .sum
          tx.execute(
            "INSERT INTO balances(stream_id, total) VALUES (?1, ?2) ON CONFLICT(stream_id) DO UPDATE SET total = total + excluded.total",
            Vector(SqliteValue.Text(sid.asString), SqliteValue.Int64(delta.toLong))
          ).map(_ => ())
      }

      f1 = store.append(
        sid,
        ExpectedVersion.NoStream,
        Vector(
          ProposedEvent(
            EventId("e1").toOption.get,
            et,
            Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(40)))
          )
        )
      )
      _ = assert(inProj.await(5, TimeUnit.SECONDS), "projection never entered")
      // Unrelated thread appends to the SAME database while projection is active: must wait and succeed!
      fConcurrent = db.eventStore.append(
        otherSid,
        ExpectedVersion.NoStream,
        Vector(
          ProposedEvent(
            EventId("e-other").toOption.get,
            et,
            Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(7)))
          )
        )
      )
      _ = resumeProj.countDown()
      r1 <- f1
      rConcurrent <- fConcurrent
      _ = assert(r1.isRight, s"r1 failed: $r1")
      _ = assert(rConcurrent.isRight, s"concurrent append failed: $rConcurrent")

      row1 <- db.queryOne(
        "SELECT total FROM balances WHERE stream_id = ?1",
        Vector(SqliteValue.Text(sid.asString))
      )
      _ = assertEquals(
        row1.toOption.flatten.flatMap(_.byName("total")),
        Some(SqliteValue.Int64(40L))
      )

      // 2. Stashed tx reuse after callback returns is rejected
      _ = assert(
        stashedTx.get.execute("SELECT 1").left.exists(_.isInstanceOf[EventStoreError.StorageError])
      )

      // 3. Throwing inline projection rolls back atomically
      badStore = db.eventStore.withInlineProjection { (tx, _) =>
        val _ = tx.execute(
          "UPDATE balances SET total = 9999 WHERE stream_id = ?1",
          Vector(SqliteValue.Text(sid.asString))
        )
        throw new RuntimeException("boom")
      }
      rBad <- badStore.append(
        sid,
        ExpectedVersion.Exact(StreamVersion.first),
        Vector(
          ProposedEvent(
            EventId("e2").toOption.get,
            et,
            Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(99)))
          )
        )
      )
      _ = assert(rBad.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      rowAfterBad <- db.queryOne(
        "SELECT total FROM balances WHERE stream_id = ?1",
        Vector(SqliteValue.Text(sid.asString))
      )
      _ = assertEquals(
        rowAfterBad.toOption.flatten.flatMap(_.byName("total")),
        Some(SqliteValue.Int64(40L))
      )

      // 4. Same-thread re-entrancy rejected immediately
      reentrantStore = db.eventStore.withInlineProjection { (_, _) =>
        val fut = db.execute("SELECT 1")
        if fut.value.exists(_.toOption.exists(_.isLeft)) then
          Left(EventStoreError.StorageError("re-entrancy rejected"))
        else Right(())
      }
      rReent <- reentrantStore.append(
        sid,
        ExpectedVersion.Exact(StreamVersion.first),
        Vector(
          ProposedEvent(
            EventId("e3").toOption.get,
            et,
            Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(1)))
          )
        )
      )
      _ = assert(rReent.left.exists(_.isInstanceOf[EventStoreError.StorageError]))

      // 5. Callback timeout (250ms) rolls back atomically
      slowStore = db.eventStore.withInlineProjection { (tx, _) =>
        val _ = tx.execute(
          "UPDATE balances SET total = 7777 WHERE stream_id = ?1",
          Vector(SqliteValue.Text(sid.asString))
        )
        Thread.sleep(600L)
        Right(())
      }
      rTimeout <- slowStore.append(
        sid,
        ExpectedVersion.Exact(StreamVersion.first),
        Vector(
          ProposedEvent(
            EventId("e4").toOption.get,
            et,
            Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(1)))
          )
        )
      )
      _ = assert(rTimeout.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      rowAfterTimeout <- db.queryOne(
        "SELECT total FROM balances WHERE stream_id = ?1",
        Vector(SqliteValue.Text(sid.asString))
      )
      _ = assertEquals(
        rowAfterTimeout.toOption.flatten.flatMap(_.byName("total")),
        Some(SqliteValue.Int64(40L))
      )
      verAfter <- db.eventStore.streamVersion(sid)
      _ = assertEquals(verAfter, Right(Some(StreamVersion.first)))
      _ <- db.close()
    yield ()
  }

  test("SQLite Clock.custom serializes concurrent writes and fails closed on throwing clock") {
    var tick = 9000L
    val clock = Clock.custom { () =>
      tick += 10L
      Timestamp(tick).toOption.get
    }
    val throwing = Clock.custom(() => throw new RuntimeException("bad clock"))
    val et = EventType("Tick").toOption.get
    for
      opened <- SqliteDatabase.open(SqliteConfig.inMemory(clock = clock))
      db = opened.fold(e => fail(s"open failed: $e"), identity)
      futs = (1 to 4).map { i =>
        db.eventStore.append(
          StreamId(s"clk-$i").toOption.get,
          ExpectedVersion.NoStream,
          Vector(ProposedEvent(EventId(s"ev-$i").toOption.get, et, Payload.Json(JsonValue.Null)))
        )
      }
      rs <- Future.sequence(futs)
      _ = assert(rs.forall(_.isRight))
      all <- db.eventStore.readAll()
      _ = assertEquals(
        all.toOption.get.map(_.recordedAt.epochMillis),
        Vector(9010L, 9020L, 9030L, 9040L)
      )
      _ <- db.close()

      badOpen <- SqliteDatabase.open(SqliteConfig.inMemory(clock = throwing))
      badDb = badOpen.fold(e => fail(s"badOpen failed: $e"), identity)
      badRes <- badDb.eventStore.append(
        StreamId("bad-clk").toOption.get,
        ExpectedVersion.NoStream,
        Vector(ProposedEvent(EventId("eb").toOption.get, et, Payload.Json(JsonValue.Null)))
      )
      _ = assert(badRes.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      _ <- badDb.close()
    yield ()
  }
