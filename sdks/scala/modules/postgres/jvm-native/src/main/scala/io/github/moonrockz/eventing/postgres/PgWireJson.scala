package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*

import scala.collection.mutable.ArrayBuffer

private[postgres] object PgWireJson:
  def encodeConnectionConfig(cfg: PgConnectionConfig): JsonValue =
    JsonValue.obj(
      "host" -> JsonValue.Str(cfg.host),
      "port" -> JsonValue.fromInt(cfg.port),
      "user" -> JsonValue.Str(cfg.user),
      "password" -> JsonValue.Str(cfg.password),
      "database" -> JsonValue.Str(cfg.database)
    )

  def encodePoolConfig(cfg: PoolConfig): JsonValue =
    JsonValue.obj(
      "minConnections" -> JsonValue.fromInt(cfg.minConnections),
      "maxConnections" -> JsonValue.fromInt(cfg.maxConnections),
      "acquireTimeoutMillis" -> WireCodec.encodeInt64(cfg.acquireTimeout.millis)
    )

  def encodeClockMode(clock: Clock): JsonValue = clock match
    case Clock.SystemClock => WireCodec.unitVariant("system")
    case Clock.FixedClock(ts) =>
      WireCodec.tagged(
        "fixed",
        JsonValue.obj("epochMillis" -> WireCodec.encodeInt64(ts.epochMillis))
      )
    case _: Clock.CustomClock =>
      WireCodec.tagged("custom", JsonValue.obj("initialMillis" -> JsonValue.Str("0")))

  def encodeStoreConfig(cfg: PgStoreConfig): JsonValue =
    val fields = ArrayBuffer[(String, JsonValue)](
      "clockMode" -> encodeClockMode(cfg.clock),
      "schema" -> JsonValue.Str(cfg.schema.asString),
      "tablePrefix" -> JsonValue.Str(cfg.tablePrefix.asString)
    )
    cfg.notifyChannel.foreach(ch => fields += ("notifyChannel" -> JsonValue.Str(ch.asString)))
    fields += ("pool" -> encodePoolConfig(cfg.pool))
    JsonValue.Obj(fields.toVector)

  def encodeParam(param: PgParam, blobs: ArrayBuffer[IArray[Byte]]): JsonValue =
    if param eq PgParam.Null then WireCodec.unitVariant("null")
    else
      param match
        case PgParam.Bool(b) => WireCodec.tagged("bool", JsonValue.Bool(b))
        case PgParam.IntVal(i) => WireCodec.tagged("int", JsonValue.fromInt(i))
        case PgParam.Int64(l) => WireCodec.tagged("int64", WireCodec.encodeInt64(l))
        case PgParam.DoubleVal(d) => WireCodec.tagged("double", WireCodec.encodeWireDouble(d))
        case PgParam.Text(s) => WireCodec.tagged("text", JsonValue.Str(s))
        case PgParam.BytesVal(bytes) =>
          val idx = blobs.length
          blobs += bytes
          WireCodec.tagged("bytes", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))
        case PgParam.JsonVal(j) => WireCodec.tagged("json", j)
        case PgParam.ArrayVal(items) =>
          WireCodec.tagged("array", JsonValue.Arr(items.map(encodeParam(_, blobs))))
        case _ => WireCodec.unitVariant("null")

  def encodePgQuery(query: PgQuery, blobs: ArrayBuffer[IArray[Byte]]): JsonValue =
    JsonValue.obj(
      "sql" -> JsonValue.Str(query.toPgSql.asString),
      "params" -> JsonValue.Arr(query.params.map(encodeParam(_, blobs)))
    )

  def encodeStatementQuery(query: PgQuery, blobs: ArrayBuffer[IArray[Byte]]): JsonValue =
    WireCodec.tagged("query", encodePgQuery(query, blobs))

  def encodeStatementRawSql(
      sql: RawSql,
      params: Vector[PgParam],
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    WireCodec.tagged(
      "rawSql",
      JsonValue.obj(
        "sql" -> JsonValue.Str(sql.asString),
        "params" -> JsonValue.Arr(params.map(encodeParam(_, blobs)))
      )
    )

  def encodeStatementPrepared(
      sql: PgSql,
      params: Vector[PgParam],
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    WireCodec.tagged(
      "prepared",
      JsonValue.obj(
        "sql" -> JsonValue.Str(sql.asString),
        "params" -> JsonValue.Arr(params.map(encodeParam(_, blobs)))
      )
    )

  def decodeExecResult(json: JsonValue): Either[WireCodecError, PgExecResult] =
    for
      rows <- json
        .field("rowsAffected")
        .toRight(WireCodecError("missing rowsAffected"))
        .flatMap(WireCodec.decodeInt64)
      lastId <- json.field("lastInsertId") match
        case None | Some(JsonValue.Null) => Right(None)
        case Some(v) => WireCodec.decodeInt64(v).map(Some(_))
    yield PgExecResult(rows, lastId)

  def encodeTxSnapshot(snap: PgTxSnapshot): JsonValue =
    JsonValue.obj(
      "xmin" -> JsonValue.Str(snap.xmin.asUnsignedString),
      "xmax" -> JsonValue.Str(snap.xmax.asUnsignedString)
    )

  def decodeTxSnapshot(json: JsonValue): Either[WireCodecError, PgTxSnapshot] =
    for
      xminStr <- json.field("xmin").flatMap(_.asString).toRight(WireCodecError("missing xmin"))
      xmaxStr <- json.field("xmax").flatMap(_.asString).toRight(WireCodecError("missing xmax"))
      snap <- PgTxSnapshot
        .parse(xminStr, xmaxStr)
        .left
        .map(e => WireCodecError(s"invalid PgTxSnapshot: $e"))
    yield snap

  def encodeGapPolicy(policy: GapPolicy): JsonValue =
    JsonValue.obj(
      "stallWarningThresholdMillis" -> WireCodec.encodeInt64(policy.stallWarningThreshold.millis),
      "maxGapSpan" -> JsonValue.fromInt(policy.maxGapSpan.toInt)
    )

  def decodePendingGap(json: JsonValue): Either[WireCodecError, PendingGap] =
    for
      mf <- json
        .field("missingFrom")
        .toRight(WireCodecError("missing missingFrom"))
        .flatMap(WireCodec.decodeInt64)
        .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
      oa <- json
        .field("observedAt")
        .toRight(WireCodecError("missing observedAt"))
        .flatMap(WireCodec.decodeInt64)
        .flatMap(n => Timestamp(n).left.map(e => WireCodecError(e.toString)))
      ox <- json
        .field("observedXmax")
        .flatMap(_.asString)
        .toRight(WireCodecError("missing observedXmax"))
        .flatMap(s => PgXid8.parse(s).left.map(e => WireCodecError(e.toString)))
    yield PendingGap(mf, oa, ox)

  def decodeSkippedGap(json: JsonValue): Either[WireCodecError, SkippedGap] =
    for
      from <- json
        .field("from")
        .toRight(WireCodecError("missing from"))
        .flatMap(WireCodec.decodeInt64)
        .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
      through <- json
        .field("through")
        .toRight(WireCodecError("missing through"))
        .flatMap(WireCodec.decodeInt64)
        .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
    yield SkippedGap(from, through)

  def decodeCatchUpStatus(json: JsonValue): Either[WireCodecError, CatchUpStatus] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("caughtUp", v) =>
        WireCodec.expectUnitObject(v, "caughtUp").map(_ => CatchUpStatus.CaughtUp)
      case ("delivered", v) =>
        WireCodec.expectUnitObject(v, "delivered").map(_ => CatchUpStatus.Delivered)
      case ("advancedPastPermanentGap", obj) =>
        obj
          .field("skipped")
          .toRight(WireCodecError("missing skipped"))
          .flatMap(decodeSkippedGap)
          .map(CatchUpStatus.AdvancedPastPermanentGap(_))
      case ("holdingGap", obj) =>
        for
          mf <- obj
            .field("missingFrom")
            .toRight(WireCodecError("missing missingFrom"))
            .flatMap(WireCodec.decodeInt64)
            .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
          ox <- obj
            .field("observedXmax")
            .flatMap(_.asString)
            .toRight(WireCodecError("missing observedXmax"))
            .flatMap(s => PgXid8.parse(s).left.map(e => WireCodecError(e.toString)))
        yield CatchUpStatus.HoldingGap(mf, ox)
      case ("waitingForActiveWriters", obj) =>
        for
          mf <- obj
            .field("missingFrom")
            .toRight(WireCodecError("missing missingFrom"))
            .flatMap(WireCodec.decodeInt64)
            .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
          em <- obj
            .field("elapsedMs")
            .toRight(WireCodecError("missing elapsedMs"))
            .flatMap(WireCodec.decodeInt64)
            .flatMap(n => DurationMillis(n).left.map(e => WireCodecError(e.toString)))
        yield CatchUpStatus.WaitingForActiveWriters(mf, em)
      case (tag, _) => Left(WireCodecError(s"unknown CatchUpStatus tag '$tag'"))
    }

  def decodeEventNotification(json: JsonValue): Either[WireCodecError, EventNotification] =
    for
      sidStr <- json
        .field("streamId")
        .flatMap(_.asString)
        .toRight(WireCodecError("missing streamId"))
      sid <- StreamId(sidStr).left.map(e => WireCodecError(e.toString))
      st <- json.field("streamType") match
        case None | Some(JsonValue.Null) => Right(None)
        case Some(v) =>
          v.asString
            .toRight(WireCodecError("invalid streamType"))
            .flatMap(s => StreamType(s).left.map(e => WireCodecError(e.toString)))
            .map(Some(_))
      pos <- json
        .field("lastGlobalPosition")
        .toRight(WireCodecError("missing lastGlobalPosition"))
        .flatMap(WireCodec.decodeInt64)
        .flatMap(n => GlobalPosition(n).left.map(e => WireCodecError(e.toString)))
      cnt <- json
        .field("eventCount")
        .flatMap(_.asInt)
        .toRight(WireCodecError("missing eventCount"))
        .flatMap(n => BatchSize(n).left.map(e => WireCodecError(e.toString)))
    yield EventNotification(sid, st, pos, cnt)

  def decodeNotificationPollResult(
      json: JsonValue
  ): Either[WireCodecError, NotificationPollResult] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("received", obj) => decodeEventNotification(obj).map(NotificationPollResult.Received(_))
      case ("timedOut", v) =>
        WireCodec.expectUnitObject(v, "timedOut").map(_ => NotificationPollResult.TimedOut)
      case ("closed", v) =>
        WireCodec.expectUnitObject(v, "closed").map(_ => NotificationPollResult.Closed)
      case (tag, _) => Left(WireCodecError(s"unknown NotificationPollResult tag '$tag'"))
    }

  def decodeCoordinatorError(json: JsonValue): Either[WireCodecError, PgCoordinatorError] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("connectionError", obj) =>
        Right(
          PgCoordinatorError.ConnectionError(
            obj.field("reason").flatMap(_.asString).getOrElse("connection error")
          )
        )
      case ("serverError", obj) =>
        val st = SqlState.parseOptional(obj.field("sqlstate").flatMap(_.asString))
        val r = obj.field("reason").flatMap(_.asString).getOrElse("server error")
        Right(PgCoordinatorError.ServerError(st, r))
      case ("protocolError", obj) =>
        Right(
          PgCoordinatorError.ProtocolError(
            obj.field("reason").flatMap(_.asString).getOrElse("protocol error")
          )
        )
      case ("leaseAlreadyReleased", obj) =>
        obj
          .field("lockKey")
          .toRight(WireCodecError("missing lockKey"))
          .flatMap(WireCodec.decodeInt64)
          .map(k => PgCoordinatorError.LeaseAlreadyReleased(AdvisoryLockKey(k)))
      case (tag, _) => Left(WireCodecError(s"unknown PgCoordinatorError tag '$tag'"))
    }

  def decodeListenerError(json: JsonValue): Either[WireCodecError, PgListenerError] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("connectionError", obj) =>
        Right(
          PgListenerError.ConnectionError(
            obj.field("reason").flatMap(_.asString).getOrElse("connection error")
          )
        )
      case ("serverError", obj) =>
        val st = SqlState.parseOptional(obj.field("sqlstate").flatMap(_.asString))
        val r = obj.field("reason").flatMap(_.asString).getOrElse("server error")
        Right(PgListenerError.ServerError(st, r))
      case ("protocolError", obj) =>
        Right(
          PgListenerError.ProtocolError(
            obj.field("reason").flatMap(_.asString).getOrElse("protocol error")
          )
        )
      case ("concurrentWait", v) =>
        WireCodec.expectUnitObject(v, "concurrentWait").map(_ => PgListenerError.ConcurrentWait)
      case ("invalidPayload", obj) =>
        val ch = obj
          .field("channel")
          .flatMap(_.asString)
          .flatMap(PgChannelName(_).toOption)
          .getOrElse(PgChannelName.unsafe("unknown"))
        val payload = obj.field("payload").flatMap(_.asString).getOrElse("")
        val err = EventNotificationError.InvalidJson(
          payload,
          obj.field("error").map(JsonValue.stringify).getOrElse("invalid payload")
        )
        Right(PgListenerError.InvalidPayload(ch, payload, err))
      case (tag, _) => Left(WireCodecError(s"unknown PgListenerError tag '$tag'"))
    }

  def parseStoreReply[A](
      res: Either[NativeRuntimeError, NativeReply],
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A]
  ): Either[EventStoreError, A] =
    res match
      case Left(rtErr) => Left(EventStoreError.StorageError(rtErr.message))
      case Right(reply) =>
        NativeBridgeSession.parseReply(reply, decodeOk, WireCodec.decodeEventStoreError) match
          case Right(a) => Right(a)
          case Left(Right(storeErr)) => Left(storeErr)
          case Left(Left(rtErr)) => Left(EventStoreError.StorageError(rtErr.message))

  def sampleClockForRequest(clock: Clock): Either[EventStoreError, Option[Timestamp]] =
    clock match
      case Clock.SystemClock | _: Clock.FixedClock => Right(None)
      case c: Clock.CustomClock =>
        try Right(Some(c.now()))
        catch
          case err: Throwable =>
            val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
            Left(EventStoreError.StorageError(s"custom clock threw: $msg"))
