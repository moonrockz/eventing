package io.github.moonrockz.eventing.jsonl

import io.github.moonrockz.eventing.*
import munit.FunSuite

import java.nio.file.{Files, Path}
import scala.concurrent.{ExecutionContext, Future}

class JsonlNativeSuite extends FunSuite:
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
    val dir = Files.createTempDirectory("eventing-scala-jsonl-native-")
    f(dir).transformWith { res =>
      deleteRec(dir)
      Future.fromTry(res)
    }

  test(
    "JsonlStore persists JSON + binary events, checkpoints, and snapshots across reopen in SingleLog and PerStream"
  ) {
    val layouts = List(JsonlLayout.SingleLog, JsonlLayout.PerStream)
    layouts.foldLeft(Future.unit) { (acc, layout) =>
      acc.flatMap { _ =>
        withTempDir { dir =>
          val root = JsonlRootDir(dir.toString).toOption.get
          val cfg = JsonlConfig
            .directory(root, clock = Clock.fixed(Timestamp(5000L).toOption.get), layout = layout)
            .withSyncPolicy(SyncPolicy.NoSync)
            .withRecoveryPolicy(RecoveryPolicy.RepairTornTail)
          val sid = StreamId("order-1").toOption.get
          val st = StreamType("order").toOption.get
          val et = EventType("Created").toOption.get
          val ct = ContentType("application/octet-stream").toOption.get
          val proj = ProjectionName("p1").toOption.get
          val e1 = ProposedEvent(
            EventId("e1").toOption.get,
            et,
            Payload.Json(JsonValue.obj("n" -> JsonValue.fromInt(1)))
          )
          val e2 =
            ProposedEvent(EventId("e2").toOption.get, et, Payload.binary(Array[Byte](7, 8, 9), ct))

          for
            open1 <- JsonlStore.open(cfg)
            s1 = open1.fold(e => fail(s"open1 failed: $e"), identity)
            app <- s1.eventStore.append(sid, ExpectedVersion.NoStream, Vector(e1, e2), Some(st))
            _ = assert(app.isRight, s"append failed: $app")
            _ <- s1.checkpointStore.save(proj, GlobalPosition(2L).toOption.get)
            _ <- s1.snapshotStore.save(
              Snapshot(
                sid,
                StreamVersion(2L).toOption.get,
                Payload.binary(Array[Byte](4, 5), ct),
                Timestamp(5000L).toOption.get
              )
            )
            _ <- s1.close()
            _ = assertEquals(s1.isClosed, true)

            otherLayout =
              if layout == JsonlLayout.SingleLog then JsonlLayout.PerStream
              else JsonlLayout.SingleLog
            mismatch <- JsonlStore.open(JsonlConfig.directory(root, layout = otherLayout))
            _ = assertEquals(mismatch, Left(JsonlOpenError.LayoutMismatch(otherLayout, layout)))

            open2 <- JsonlStore.open(cfg)
            s2 = open2.fold(e => fail(s"open2 failed: $e"), identity)
            read <- s2.eventStore.readStream(sid)
            evs = read.fold(e => fail(s"read failed: $e"), identity)
            _ = assertEquals(evs.length, 2)
            _ = assertEquals(evs(1).data, Payload.binary(Array[Byte](7, 8, 9), ct))
            cp <- s2.checkpointStore.load(proj)
            _ = assertEquals(cp, Right(Some(GlobalPosition(2L).toOption.get)))
            snap <- s2.snapshotStore.load(sid)
            _ = assertEquals(
              snap.toOption.flatten.map(_.payload),
              Some(Payload.binary(Array[Byte](4, 5), ct))
            )
            _ <- s2.close()
          yield ()
        }
      }
    }
  }

  test("JsonlStore serializes concurrent Clock.custom writes and fails closed on throwing clock") {
    withTempDir { dir =>
      var tick = 7000L
      val clock = Clock.custom { () =>
        tick += 5L
        Timestamp(tick).toOption.get
      }
      val root = JsonlRootDir(dir.toString).toOption.get
      val cfg = JsonlConfig.directory(root, clock = clock).withSyncPolicy(SyncPolicy.NoSync)
      val et = EventType("Ping").toOption.get

      val throwingClock = Clock.custom(() => throw new RuntimeException("clock exploded"))
      val badCfg =
        JsonlConfig.directory(root, clock = throwingClock).withSyncPolicy(SyncPolicy.NoSync)
      for
        opened <- JsonlStore.open(cfg)
        s = opened.fold(e => fail(s"open failed: $e"), identity)
        futs = (1 to 4).map { i =>
          val sid = StreamId(s"c-$i").toOption.get
          s.eventStore.append(
            sid,
            ExpectedVersion.NoStream,
            Vector(ProposedEvent(EventId(s"e-$i").toOption.get, et, Payload.Json(JsonValue.Null)))
          )
        }
        res <- Future.sequence(futs)
        _ = assert(res.forall(_.isRight), s"append failures: $res")
        all <- s.eventStore.readAll()
        _ = assertEquals(
          all.toOption.get.map(_.recordedAt.epochMillis),
          Vector(7005L, 7010L, 7015L, 7020L)
        )
        _ <- s.close()

        badOpen <- JsonlStore.open(badCfg)
        badStore = badOpen.fold(e => fail(s"badOpen failed: $e"), identity)
        badRes <- badStore.eventStore.append(
          StreamId("bad-clk").toOption.get,
          ExpectedVersion.NoStream,
          Vector(ProposedEvent(EventId("e-bad").toOption.get, et, Payload.Json(JsonValue.Null)))
        )
        _ = assert(badRes.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
        ver <- badStore.eventStore.streamVersion(StreamId("bad-clk").toOption.get)
        _ = assertEquals(ver, Right(None))
        _ <- badStore.close()
      yield ()
    }
  }
