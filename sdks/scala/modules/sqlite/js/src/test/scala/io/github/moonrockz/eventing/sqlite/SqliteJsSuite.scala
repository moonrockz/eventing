package io.github.moonrockz.eventing.sqlite

import io.github.moonrockz.eventing.*
import munit.FunSuite

import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}
import scala.scalajs.js

class SqliteJsSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  test("file-backed SQLite config is rejected on js with UnsupportedTargetStorage") {
    val path = SqliteFilePath("/tmp/should-not-open.db").toOption.get
    val cfg = SqliteConfig.file(path, journalMode = Some(FileJournalMode.Wal))
    SqliteDatabase.open(cfg).map { res =>
      assert(
        res.left.exists {
          case SqliteOpenError.UnsupportedTargetStorage("js", _) => true
          case _ => false
        },
        s"expected UnsupportedTargetStorage(js), got $res"
      )
    }
  }

  test(
    "missing @sqlite.org/sqlite-wasm peer returns typed DriverError when MOONSQLITE_ENGINE unset"
  ) {
    val env = js.Dynamic.global.process.env.asInstanceOf[js.Dictionary[String]]
    val saved = env.get("MOONSQLITE_ENGINE")
    env.remove("MOONSQLITE_ENGINE")
    SqliteDatabase
      .openWithResolver(SqliteConfig.inMemory(), () => None)
      .map { res =>
        assert(
          res.left.exists {
            case SqliteOpenError.DriverError(msg) => msg.contains("@sqlite.org/sqlite-wasm")
            case _ => false
          },
          s"expected DriverError mentioning peer dependency, got $res"
        )
      }
      .andThen { case _ =>
        saved.foreach(v => env("MOONSQLITE_ENGINE") = v)
      }
  }

  test(
    "all 12 SqliteValue variants round-trip through SqliteWire including special doubles and blobs"
  ) {
    val values: Vector[SqliteValue] = Vector(
      SqliteValue.Null,
      SqliteValue.Bool(true),
      SqliteValue.IntVal(-42),
      SqliteValue.Int64(Long.MaxValue),
      SqliteValue.DoubleVal(3.25),
      SqliteValue.DoubleVal(Double.NaN),
      SqliteValue.DoubleVal(Double.PositiveInfinity),
      SqliteValue.DoubleVal(Double.NegativeInfinity),
      SqliteValue.Text("hello"),
      SqliteValue.blob(Array[Byte](1, 2, 3, -1)),
      SqliteValue.Time("2026-12-10T12:00:00Z"),
      SqliteValue.Numeric("12345.6789"),
      SqliteValue.uuid(Array.tabulate[Byte](16)(_.toByte)),
      SqliteValue.Json("""{"ok":true}"""),
      SqliteValue.ArrayVal(Vector(SqliteValue.IntVal(1), SqliteValue.Null, SqliteValue.Text("x")))
    )
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val encoded = values.map(SqliteWire.encodeValue(_, blobs))
    val decoded = encoded.map(SqliteWire.decodeValue(_, blobs.toVector))
    decoded.zip(values).foreach { case (res, expected) =>
      assertEquals(res, Right(expected))
    }
    val row = SqliteRow(
      Vector("a", "b", "a"),
      Vector(SqliteValue.IntVal(1), SqliteValue.Null, SqliteValue.IntVal(2))
    )
    assertEquals(row.get(0), Right(SqliteValue.IntVal(1)))
    assertEquals(row.get(1), Right(SqliteValue.Null))
    assert(row.get(9).isLeft)
    assertEquals(row.byName("a"), Some(SqliteValue.IntVal(1)))
    assertEquals(row.byName("missing"), None)
  }

  test(
    "zero-config open works when MOONSQLITE_ENGINE is deleted and supports concurrent Clock.custom"
  ) {
    val env = js.Dynamic.global.process.env.asInstanceOf[js.Dictionary[String]]
    val saved = env.get("MOONSQLITE_ENGINE")
    env.remove("MOONSQLITE_ENGINE")
    var tick = 10000L
    val customClock = Clock.custom { () =>
      tick += 10L
      Timestamp(tick).toOption.get
    }
    val et = EventType("Tick").toOption.get
    (for
      opened <- SqliteDatabase.open(SqliteConfig.inMemory(clock = customClock))
      db = opened.fold(e => fail(s"open failed: $e"), identity)
      store = db.eventStore
      futs = (1 to 4).map { i =>
        val sid = StreamId(s"clk-$i").toOption.get
        store.append(
          sid,
          ExpectedVersion.NoStream,
          Vector(ProposedEvent(EventId(s"ev-$i").toOption.get, et, Payload.Json(JsonValue.Null)))
        )
      }
      results <- Future.sequence(futs)
      _ = assert(results.forall(_.isRight), s"append failures: $results")
      all <- store.readAll()
      tsList = all.toOption.get.map(_.recordedAt.epochMillis)
      _ = assertEquals(tsList, Vector(10010L, 10020L, 10030L, 10040L))
      _ <- db.close()
    yield ()).andThen { case _ =>
      saved.foreach(v => env("MOONSQLITE_ENGINE") = v)
    }
  }

  test(
    "in-memory SQLite runs atomic inline projections, rollback on error/throw, re-entrancy and stale-tx guards"
  ) {
    val sid = StreamId("acct-1").toOption.get
    val et = EventType("Deposited").toOption.get
    var stashedTx: Option[SqliteTransaction] = None

    for
      opened <- SqliteDatabase.open(
        SqliteConfig.inMemory(Clock.fixed(Timestamp(2000L).toOption.get))
      )
      db = opened.fold(e => fail(s"open failed: $e"), identity)
      _ <- db.execute("CREATE TABLE balances (stream_id TEXT PRIMARY KEY, total INTEGER NOT NULL)")

      // 1. Atomic inline projection commits
      store = db.eventStore.withInlineProjection { (tx, events) =>
        stashedTx = Some(tx)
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
      r1 <- store.append(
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
      _ = assert(r1.isRight, s"append failed: $r1")
      row <- db.queryOne(
        "SELECT total FROM balances WHERE stream_id = ?1",
        Vector(SqliteValue.Text(sid.asString))
      )
      _ = assertEquals(
        row.toOption.flatten.flatMap(_.byName("total")),
        Some(SqliteValue.Int64(40L))
      )

      // 2. Stashed tx reuse is rejected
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
      r2 <- badStore.append(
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
      _ = assert(r2.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      rowAfter <- db.queryOne(
        "SELECT total FROM balances WHERE stream_id = ?1",
        Vector(SqliteValue.Text(sid.asString))
      )
      _ = assertEquals(
        rowAfter.toOption.flatten.flatMap(_.byName("total")),
        Some(SqliteValue.Int64(40L))
      )
      verAfter <- db.eventStore.streamVersion(sid)
      _ = assertEquals(verAfter, Right(Some(StreamVersion.first)))

      // 4. Re-entrant outer db call inside inline projection is rejected synchronously
      reentrantStore = db.eventStore.withInlineProjection { (_, _) =>
        // Calling outer db.execute while inside inline projection returns immediately-failed StorageError Future
        val fut = db.execute("SELECT 1")
        if fut.value.exists(_.toOption.exists(_.isLeft)) then
          Left(EventStoreError.StorageError("re-entrancy detected"))
        else Right(())
      }
      r3 <- reentrantStore.append(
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
      _ = assert(r3.left.exists(_.isInstanceOf[EventStoreError.StorageError]))
      _ <- db.close()
      _ = assertEquals(db.isClosed, true)
    yield ()
  }
