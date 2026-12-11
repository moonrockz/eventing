package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*
import munit.FunSuite

import scala.collection.mutable.ArrayBuffer

class PgGoldenVectorsSuite extends FunSuite:
  private lazy val root: JsonValue =
    JsonValue.parse(GoldenVectorsData.vectorsJson) match
      case Right(v) => v
      case Left(err) => fail(s"failed to parse vectors.json: $err")

  private lazy val pg: JsonValue =
    root.field("postgres").getOrElse(fail("missing 'postgres' in vectors.json"))

  private def req(obj: JsonValue, key: String): JsonValue =
    obj.field(key).getOrElse(fail(s"missing key '$key'"))

  private val sampleBlob: IArray[Byte] = IArray[Byte](1, 2, 3, 4)

  test(
    "postgres connectionConfig, poolConfig, clockModes, storeConfig, and gapPolicy encode to golden vectors"
  ) {
    val conn = PgConnectionConfig(
      host = "127.0.0.1",
      port = 5432,
      user = "eventing",
      password = "secret",
      database = "eventing_test"
    ).toOption.get
    assertEquals(PgWireJson.encodeConnectionConfig(conn), req(pg, "connectionConfig"))

    val pool = PoolConfig(
      minConnections = 1,
      maxConnections = 16,
      acquireTimeout = DurationMillis(30000L).toOption.get
    ).toOption.get
    assertEquals(PgWireJson.encodePoolConfig(pool), req(pg, "poolConfig"))

    val clockModes = req(pg, "clockModes")
    assertEquals(PgWireJson.encodeClockMode(Clock.system), req(clockModes, "system"))
    assertEquals(
      PgWireJson.encodeClockMode(Clock.fixed(Timestamp(1733700000123L).toOption.get)),
      req(clockModes, "fixed")
    )

    val storeCfg = PgStoreConfig(
      clock = Clock.fixed(Timestamp(1733700000123L).toOption.get),
      schema = PgSchemaName("eventing_app").toOption.get,
      tablePrefix = TablePrefix("mt_").toOption.get,
      notifyChannel = Some(PgChannelName("eventing_events").toOption.get),
      pool = pool
    )
    assertEquals(PgWireJson.encodeStoreConfig(storeCfg), req(pg, "storeConfig"))

    val gapPolicy = GapPolicy(
      stallWarningThreshold = DurationMillis(5000L).toOption.get,
      maxGapSpan = BatchSize(500).toOption.get
    )
    assertEquals(PgWireJson.encodeGapPolicy(gapPolicy), req(pg, "gapPolicy"))
  }

  test("postgres params, queries, statements, dbValues, and dbRow match golden vectors") {
    val params = req(pg, "params")
    def encParam(p: PgParam): JsonValue =
      val b = ArrayBuffer.empty[IArray[Byte]]
      PgWireJson.encodeParam(p, b)

    assertEquals(encParam(PgParam.Null), req(params, "null"))
    assertEquals(encParam(PgParam.Bool(true)), req(params, "bool"))
    assertEquals(encParam(PgParam.IntVal(42)), req(params, "int"))
    assertEquals(encParam(PgParam.Int64(9007199254740993L)), req(params, "int64"))
    assertEquals(encParam(PgParam.DoubleVal(3.5)), req(params, "doubleFinite"))
    assertEquals(encParam(PgParam.DoubleVal(Double.NaN)), req(params, "doubleNaN"))
    assertEquals(
      encParam(PgParam.DoubleVal(Double.PositiveInfinity)),
      req(params, "doubleInfinity")
    )
    assertEquals(
      encParam(PgParam.DoubleVal(Double.NegativeInfinity)),
      req(params, "doubleNegInfinity")
    )
    assertEquals(encParam(PgParam.Text("hello")), req(params, "text"))
    assertEquals(encParam(PgParam.BytesVal(sampleBlob)), req(params, "bytes"))
    assertEquals(
      encParam(
        PgParam.JsonVal(
          JsonValue.obj(
            "amount" -> JsonValue.fromInt(42),
            "nested" -> JsonValue.Arr(Vector(JsonValue.Bool(true), JsonValue.Null))
          )
        )
      ),
      req(params, "json")
    )
    assertEquals(
      encParam(PgParam.ArrayVal(Vector(PgParam.Text("a"), PgParam.IntVal(7)))),
      req(params, "array")
    )

    val q = PgQuery
      .fromSql("SELECT * FROM docs WHERE id = ")
      .param(PgParam.Text("doc-1"))
      .sql(" AND payload ? ")
      .param(PgParam.Text("amount"))
    assertEquals(PgWireJson.encodePgQuery(q, ArrayBuffer.empty), req(pg, "pgQuery"))

    val stmts = req(pg, "statements")
    assertEquals(PgWireJson.encodeStatementQuery(q, ArrayBuffer.empty), req(stmts, "query"))
    assertEquals(
      PgWireJson.encodeStatementRawSql(
        RawSql("SELECT * FROM docs WHERE payload ? $1"),
        Vector(PgParam.Text("amount")),
        ArrayBuffer.empty
      ),
      req(stmts, "rawSql")
    )
    assertEquals(
      PgWireJson.encodeStatementPrepared(
        PgSql.fromRawSql(RawSql("SELECT * FROM docs WHERE payload ? $1")),
        Vector(PgParam.Text("amount")),
        ArrayBuffer.empty
      ),
      req(stmts, "prepared")
    )

    val rawSqlText = req(pg, "rawSql").asString.get
    val pgSqlText = req(pg, "pgSql").asString.get
    assertEquals(RawSql(rawSqlText).prepare.asString, pgSqlText)

    val dbVals = req(pg, "dbValues").asObject.getOrElse(fail("dbValues not object"))
    assert(dbVals.nonEmpty)
    dbVals.foreach { case (name, json) =>
      val decoded =
        PgWireCodec.decodeValue(json, Vector(sampleBlob)).fold(e => fail(s"$name: $e"), identity)
      assert(decoded != null, name)
    }

    val row =
      PgWireCodec
        .decodeRow(req(pg, "dbRow"), Vector(sampleBlob))
        .fold(e => fail(e.toString), identity)
    assertEquals(row.columns, Vector("id", "payload"))
    assertEquals(row.byName("id"), Option[PgValue](PgValue.Int64(9007199254740993L)))
    assertEquals(row.byName("payload"), Option[PgValue](PgValue.Blob(sampleBlob)))
  }

  test(
    "postgres snapshot, notifications, catchUpStatuses, errors, and bridgeErrors decode cleanly"
  ) {
    val snap =
      PgWireJson.decodeTxSnapshot(req(pg, "txSnapshot")).fold(e => fail(e.toString), identity)
    assertEquals(PgWireJson.encodeTxSnapshot(snap), req(pg, "txSnapshot"))

    val notif = PgWireJson
      .decodeEventNotification(req(pg, "eventNotification"))
      .fold(e => fail(e.toString), identity)
    assertEquals(notif.streamId.asString, "account-1")
    assertEquals(notif.streamType.map(_.asString), Some("account"))
    assertEquals(notif.lastGlobalPosition.toLong, 9007199254740993L)
    assertEquals(notif.eventCount.toInt, 3)

    val pgGap =
      PgWireJson.decodePendingGap(req(pg, "pendingGap")).fold(e => fail(e.toString), identity)
    assertEquals(pgGap.missingFrom.toLong, 42L)
    val skipped =
      PgWireJson.decodeSkippedGap(req(pg, "skippedGap")).fold(e => fail(e.toString), identity)
    assertEquals(skipped.from.toLong, 42L)
    assertEquals(skipped.through.toLong, 45L)

    val statuses = req(pg, "catchUpStatuses").asObject.getOrElse(fail("catchUpStatuses not object"))
    statuses.foreach { case (name, json) =>
      assert(PgWireJson.decodeCatchUpStatus(json).isRight, s"catchUpStatuses.$name failed")
    }

    val polls = req(pg, "notificationPollResults").asObject.getOrElse(fail("polls not object"))
    polls.foreach { case (name, json) =>
      assert(PgWireJson.decodeNotificationPollResult(json).isRight, s"poll.$name failed")
    }

    val exec =
      PgWireJson.decodeExecResult(req(pg, "execResult")).fold(e => fail(e.toString), identity)
    assertEquals(exec.rowsAffected, 3L)

    val coordErrs =
      req(pg, "coordinatorErrors").asObject.getOrElse(fail("coordinatorErrors not object"))
    coordErrs.foreach { case (name, json) =>
      assert(PgWireJson.decodeCoordinatorError(json).isRight, s"coordinatorErrors.$name failed")
    }

    val listErrs = req(pg, "listenerErrors").asObject.getOrElse(fail("listenerErrors not object"))
    listErrs.foreach { case (name, json) =>
      assert(PgWireJson.decodeListenerError(json).isRight, s"listenerErrors.$name failed")
    }

    val bridgeErrs = req(pg, "bridgeErrors").asObject.getOrElse(fail("bridgeErrors not object"))
    assert(bridgeErrs.nonEmpty)
    bridgeErrs.foreach { case (name, json) =>
      val reply = NativeReply(JsonValue.stringify(json), Vector.empty)
      val parsed = NativeBridgeSession.parseReply(
        reply,
        (_, _) => Right(()),
        WireCodec.decodeEventStoreError
      )
      assert(
        parsed.left.exists(_.isLeft),
        s"bridgeErrors.$name did not decode as NativeRuntimeError: $parsed"
      )
    }
  }
