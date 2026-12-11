package io.github.moonrockz.eventing

import scala.collection.mutable.ArrayBuffer

final case class WireCodecError(reason: String) derives CanEqual

enum BridgeErrorCode derives CanEqual:
  case InvalidHandle
  case WrongHandleKind
  case HandleClosed
  case WireMismatch
  case SessionClosed
  case InvalidUtf8
  case Internal

final case class BridgeError(code: BridgeErrorCode, reason: String) derives CanEqual

enum WireReply[+A, +E] derives CanEqual:
  case Ok(value: A)
  case Err(error: E)
  case BridgeFailure(error: BridgeError)

object WireCodec:
  final val WireVersion: Int = 1

  val unitOk: JsonValue = JsonValue.obj("ok" -> JsonValue.Null)

  def unitVariant(tag: String): JsonValue =
    JsonValue.obj(tag -> JsonValue.obj())

  def tagged(tag: String, value: JsonValue): JsonValue =
    JsonValue.obj(tag -> value)

  def decodeSingleTag(json: JsonValue): Either[WireCodecError, (String, JsonValue)] =
    json match
      case JsonValue.Obj(fields) if fields.length == 1 => Right(fields(0))
      case _ => Left(WireCodecError("expected externally tagged single-key JSON object"))

  def expectUnitObject(json: JsonValue, tag: String): Either[WireCodecError, Unit] =
    json match
      case JsonValue.Obj(fields) if fields.isEmpty => Right(())
      case _ => Left(WireCodecError(s"expected empty object {} for unit variant '$tag'"))

  def encodeInt64(value: Long): JsonValue = JsonValue.Str(value.toString)

  /** Strict canonical decimal parser matching `bindings/js/wire/envelope.mbt` (`"-0"` and leading
    * zeros such as `"01"` are rejected).
    */
  def decodeInt64(json: JsonValue): Either[WireCodecError, Long] =
    json match
      case JsonValue.Str(raw) => parseInt64Decimal(raw)
      case _ => Left(WireCodecError("expected decimal string for Int64"))

  def parseInt64Decimal(raw: String): Either[WireCodecError, Long] =
    if raw.isEmpty then Left(WireCodecError("empty Int64 string"))
    else if raw == "-0" then Left(WireCodecError("non-canonical '-0' for Int64"))
    else
      val negative = raw.charAt(0) == '-'
      val start = if negative then 1 else 0
      if start >= raw.length then Left(WireCodecError(s"invalid Int64 string '$raw'"))
      else if raw.length - start > 1 && raw.charAt(start) == '0' then
        Left(WireCodecError(s"leading zero in Int64 string '$raw'"))
      else
        var i = start
        var digitsOk = true
        while i < raw.length && digitsOk do
          val c = raw.charAt(i)
          if c < '0' || c > '9' then digitsOk = false
          i += 1
        if !digitsOk then Left(WireCodecError(s"invalid character in Int64 string '$raw'"))
        else raw.toLongOption.toRight(WireCodecError(s"Int64 out of range: '$raw'"))

  def encodeWireDouble(value: Double): JsonValue =
    if value.isNaN then JsonValue.Str("NaN")
    else if value == Double.PositiveInfinity then JsonValue.Str("Infinity")
    else if value == Double.NegativeInfinity then JsonValue.Str("-Infinity")
    else JsonValue.Num(value, Some(JsonValue.formatFiniteDouble(value)))

  def decodeWireDouble(json: JsonValue): Either[WireCodecError, Double] =
    json match
      case JsonValue.Num(d, _) => Right(d)
      case JsonValue.Str("NaN") => Right(Double.NaN)
      case JsonValue.Str("Infinity") => Right(Double.PositiveInfinity)
      case JsonValue.Str("-Infinity") => Right(Double.NegativeInfinity)
      case _ => Left(WireCodecError("expected JSON number or NaN/Infinity/-Infinity string"))

  def encodeExpectedVersion(v: ExpectedVersion): JsonValue = v match
    case ExpectedVersion.Any => unitVariant("any")
    case ExpectedVersion.NoStream => unitVariant("noStream")
    case ExpectedVersion.StreamExists => unitVariant("streamExists")
    case ExpectedVersion.Exact(ver) => tagged("exact", encodeInt64(ver.toLong))

  def decodeExpectedVersion(json: JsonValue): Either[WireCodecError, ExpectedVersion] =
    decodeSingleTag(json).flatMap {
      case ("any", v) => expectUnitObject(v, "any").map(_ => ExpectedVersion.Any)
      case ("noStream", v) => expectUnitObject(v, "noStream").map(_ => ExpectedVersion.NoStream)
      case ("streamExists", v) =>
        expectUnitObject(v, "streamExists").map(_ => ExpectedVersion.StreamExists)
      case ("exact", v) =>
        decodeInt64(v).flatMap { n =>
          StreamVersion(n).left
            .map(e => WireCodecError(s"invalid StreamVersion: $e"))
            .map(ExpectedVersion.Exact(_))
        }
      case (tag, _) => Left(WireCodecError(s"unknown ExpectedVersion tag '$tag'"))
    }

  def encodeReadDirection(dir: ReadDirection): JsonValue = dir match
    case ReadDirection.Forward => unitVariant("forward")
    case ReadDirection.Backward => unitVariant("backward")

  def decodeReadDirection(json: JsonValue): Either[WireCodecError, ReadDirection] =
    decodeSingleTag(json).flatMap {
      case ("forward", v) => expectUnitObject(v, "forward").map(_ => ReadDirection.Forward)
      case ("backward", v) => expectUnitObject(v, "backward").map(_ => ReadDirection.Backward)
      case (tag, _) => Left(WireCodecError(s"unknown ReadDirection tag '$tag'"))
    }

  def encodeReadStreamOptions(opts: ReadStreamOptions): JsonValue =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    opts.fromVersion.foreach(v => fields += ("fromVersion" -> encodeInt64(v.toLong)))
    fields += ("direction" -> encodeReadDirection(opts.direction))
    opts.batchSize.foreach(b => fields += ("batchSize" -> JsonValue.fromInt(b.toInt)))
    JsonValue.Obj(fields.toVector)

  def decodeReadStreamOptions(json: JsonValue): Either[WireCodecError, ReadStreamOptions] =
    json match
      case _: JsonValue.Obj =>
        for
          fromVersion <- json.field("fromVersion") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              decodeInt64(v).flatMap(n =>
                StreamVersion(n).left
                  .map(e => WireCodecError(s"invalid fromVersion: $e"))
                  .map(Some(_))
              )
          direction <- json.field("direction") match
            case None => Right(ReadDirection.Forward)
            case Some(v) => decodeReadDirection(v)
          batchSize <- json.field("batchSize") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              v.asInt
                .toRight(WireCodecError("expected Int for batchSize"))
                .flatMap(n =>
                  BatchSize(n).left
                    .map(e => WireCodecError(s"invalid batchSize: $e"))
                    .map(Some(_))
                )
        yield ReadStreamOptions(fromVersion, direction, batchSize)
      case _ => Left(WireCodecError("expected JSON object for ReadStreamOptions"))

  def encodeReadAllOptions(opts: ReadAllOptions): JsonValue =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    opts.afterPosition.foreach(p => fields += ("afterPosition" -> encodeInt64(p.toLong)))
    opts.streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
    opts.batchSize.foreach(b => fields += ("batchSize" -> JsonValue.fromInt(b.toInt)))
    JsonValue.Obj(fields.toVector)

  def decodeReadAllOptions(json: JsonValue): Either[WireCodecError, ReadAllOptions] =
    json match
      case _: JsonValue.Obj =>
        for
          afterPosition <- json.field("afterPosition") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              decodeInt64(v).flatMap(n =>
                GlobalPosition(n).left
                  .map(e => WireCodecError(s"invalid afterPosition: $e"))
                  .map(Some(_))
              )
          streamType <- json.field("streamType") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              v.asString
                .toRight(WireCodecError("expected string for streamType"))
                .flatMap(s =>
                  StreamType(s).left
                    .map(e => WireCodecError(s"invalid streamType: $e"))
                    .map(Some(_))
                )
          batchSize <- json.field("batchSize") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              v.asInt
                .toRight(WireCodecError("expected Int for batchSize"))
                .flatMap(n =>
                  BatchSize(n).left
                    .map(e => WireCodecError(s"invalid batchSize: $e"))
                    .map(Some(_))
                )
        yield ReadAllOptions(afterPosition, streamType, batchSize)
      case _ => Left(WireCodecError("expected JSON object for ReadAllOptions"))

  def encodePayload(payload: Payload, blobs: ArrayBuffer[IArray[Byte]]): JsonValue =
    payload match
      case Payload.Json(value) => tagged("json", value)
      case Payload.Binary(bin) =>
        val idx = blobs.length
        blobs += bin.bytes
        tagged(
          "binary",
          JsonValue.obj(
            "blobIndex" -> JsonValue.fromInt(idx),
            "contentType" -> JsonValue.Str(bin.contentType.asString)
          )
        )

  def decodePayload(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, Payload] =
    decodeSingleTag(json).flatMap {
      case ("json", v) => Right(Payload.Json(v))
      case ("binary", obj) =>
        for
          idx <- obj
            .field("blobIndex")
            .flatMap(_.asInt)
            .toRight(WireCodecError("missing or invalid blobIndex"))
          blob <-
            if idx >= 0 && idx < blobs.length then Right(blobs(idx))
            else Left(WireCodecError(s"blobIndex $idx out of bounds (count=${blobs.length})"))
          ctStr <- obj
            .field("contentType")
            .flatMap(_.asString)
            .toRight(WireCodecError("missing or invalid contentType"))
          ct <- ContentType(ctStr).left.map(e => WireCodecError(s"invalid contentType: $e"))
        yield Payload.Binary(BinaryPayload.fromIArray(blob, ct))
      case (tag, _) => Left(WireCodecError(s"unknown Payload tag '$tag'"))
    }

  def encodePayloadKind(kind: PayloadKind): JsonValue = kind match
    case PayloadKind.Json => unitVariant("json")
    case PayloadKind.Binary => unitVariant("binary")

  def decodePayloadKind(json: JsonValue): Either[WireCodecError, PayloadKind] =
    decodeSingleTag(json).flatMap {
      case ("json", v) => expectUnitObject(v, "json").map(_ => PayloadKind.Json)
      case ("binary", v) => expectUnitObject(v, "binary").map(_ => PayloadKind.Binary)
      case (tag, _) => Left(WireCodecError(s"unknown PayloadKind tag '$tag'"))
    }

  def encodeMetadata(meta: EventMetadata): JsonValue =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    meta.correlationId.foreach(id => fields += ("correlationId" -> JsonValue.Str(id.asString)))
    meta.causationId.foreach(id => fields += ("causationId" -> JsonValue.Str(id.asString)))
    val customPairs = meta.entries.map { case (k, v) =>
      JsonValue.Arr(Vector(JsonValue.Str(k), JsonValue.Str(v)))
    }
    fields += ("custom" -> JsonValue.Arr(customPairs))
    JsonValue.Obj(fields.toVector)

  def decodeMetadata(json: JsonValue): Either[WireCodecError, EventMetadata] =
    json match
      case _: JsonValue.Obj =>
        for
          corr <- json.field("correlationId") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              v.asString
                .toRight(WireCodecError("expected string for correlationId"))
                .flatMap(s =>
                  CorrelationId(s).left
                    .map(e => WireCodecError(s"invalid correlationId: $e"))
                    .map(Some(_))
                )
          caus <- json.field("causationId") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              v.asString
                .toRight(WireCodecError("expected string for causationId"))
                .flatMap(s =>
                  CausationId(s).left
                    .map(e => WireCodecError(s"invalid causationId: $e"))
                    .map(Some(_))
                )
          custom <- json.field("custom") match
            case None | Some(JsonValue.Null) => Right(Vector.empty[(String, String)])
            case Some(JsonValue.Arr(items)) =>
              val pairs = ArrayBuffer.empty[(String, String)]
              var err: Option[WireCodecError] = None
              var i = 0
              while i < items.length && err.isEmpty do
                items(i) match
                  case JsonValue.Arr(kv) if kv.length == 2 =>
                    (kv(0).asString, kv(1).asString) match
                      case (Some(k), Some(v)) => pairs += ((k, v))
                      case _ => err = Some(WireCodecError("metadata custom pair must be strings"))
                  case _ =>
                    err = Some(WireCodecError("metadata custom entry must be [key, value]"))
                i += 1
              err.toLeft(pairs.toVector)
            case _ => Left(WireCodecError("expected array for metadata.custom"))
        yield EventMetadata(corr, caus, custom)
      case _ => Left(WireCodecError("expected JSON object for EventMetadata"))

  def encodeProposedEvent(
      event: ProposedEvent,
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    JsonValue.obj(
      "eventId" -> JsonValue.Str(event.eventId.asString),
      "eventType" -> JsonValue.Str(event.eventType.asString),
      "schemaVersion" -> JsonValue.fromInt(event.schemaVersion.toInt),
      "payload" -> encodePayload(event.payload, blobs),
      "metadata" -> encodeMetadata(event.metadata)
    )

  def decodeProposedEvent(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, ProposedEvent] =
    for
      eidStr <- requiredString(json, "eventId")
      eid <- EventId(eidStr).left.map(e => WireCodecError(s"invalid eventId: $e"))
      etStr <- requiredString(json, "eventType")
      et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
      svInt <- json
        .field("schemaVersion")
        .flatMap(_.asInt)
        .toRight(WireCodecError("missing or invalid schemaVersion"))
      sv <- SchemaVersion(svInt).left.map(e => WireCodecError(s"invalid schemaVersion: $e"))
      payloadJson <- json.field("payload").toRight(WireCodecError("missing payload"))
      payload <- decodePayload(payloadJson, blobs)
      meta <- json.field("metadata") match
        case None | Some(JsonValue.Null) => Right(EventMetadata.empty)
        case Some(m) => decodeMetadata(m)
    yield ProposedEvent(eid, et, payload, sv, meta)

  def encodeStoredEvent(
      event: StoredEvent[Payload],
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    fields += ("eventId" -> JsonValue.Str(event.eventId.asString))
    fields += ("streamId" -> JsonValue.Str(event.streamId.asString))
    event.streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
    fields += ("streamVersion" -> encodeInt64(event.streamVersion.toLong))
    fields += ("globalPosition" -> encodeInt64(event.globalPosition.toLong))
    fields += ("eventType" -> JsonValue.Str(event.eventType.asString))
    fields += ("schemaVersion" -> JsonValue.fromInt(event.schemaVersion.toInt))
    fields += ("recordedAt" -> encodeInt64(event.recordedAt.epochMillis))
    fields += ("metadata" -> encodeMetadata(event.metadata))
    fields += ("data" -> encodePayload(event.data, blobs))
    JsonValue.Obj(fields.toVector)

  def decodeStoredEvent(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, StoredEvent[Payload]] =
    for
      eidStr <- requiredString(json, "eventId")
      eid <- EventId(eidStr).left.map(e => WireCodecError(s"invalid eventId: $e"))
      sidStr <- requiredString(json, "streamId")
      sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
      st <- json.field("streamType") match
        case None | Some(JsonValue.Null) => Right(None)
        case Some(v) =>
          v.asString
            .toRight(WireCodecError("expected string for streamType"))
            .flatMap(s =>
              StreamType(s).left.map(e => WireCodecError(s"invalid streamType: $e")).map(Some(_))
            )
      verJson <- json.field("streamVersion").toRight(WireCodecError("missing streamVersion"))
      verRaw <- decodeInt64(verJson)
      ver <- StreamVersion(verRaw).left.map(e => WireCodecError(s"invalid streamVersion: $e"))
      posJson <- json.field("globalPosition").toRight(WireCodecError("missing globalPosition"))
      posRaw <- decodeInt64(posJson)
      pos <- GlobalPosition(posRaw).left.map(e => WireCodecError(s"invalid globalPosition: $e"))
      etStr <- requiredString(json, "eventType")
      et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
      svInt <- json
        .field("schemaVersion")
        .flatMap(_.asInt)
        .toRight(WireCodecError("missing or invalid schemaVersion"))
      sv <- SchemaVersion(svInt).left.map(e => WireCodecError(s"invalid schemaVersion: $e"))
      recJson <- json.field("recordedAt").toRight(WireCodecError("missing recordedAt"))
      recRaw <- decodeInt64(recJson)
      rec <- Timestamp(recRaw).left.map(e => WireCodecError(s"invalid recordedAt: $e"))
      metaJson <- json.field("metadata").toRight(WireCodecError("missing metadata"))
      meta <- decodeMetadata(metaJson)
      dataJson <- json.field("data").toRight(WireCodecError("missing data"))
      data <- decodePayload(dataJson, blobs)
    yield StoredEvent(eid, sid, st, ver, pos, et, sv, rec, meta, data)

  def encodeAppendResult(
      res: AppendResult,
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    fields += ("streamId" -> JsonValue.Str(res.streamId.asString))
    res.nextExpectedVersion.foreach(v => fields += ("nextExpectedVersion" -> encodeInt64(v.toLong)))
    res.lastGlobalPosition.foreach(p => fields += ("lastGlobalPosition" -> encodeInt64(p.toLong)))
    fields += (
      "recordedEvents" -> JsonValue.Arr(res.recordedEvents.map(encodeStoredEvent(_, blobs)))
    )
    JsonValue.Obj(fields.toVector)

  def decodeAppendResult(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, AppendResult] =
    for
      sidStr <- requiredString(json, "streamId")
      sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
      nextVer <- json.field("nextExpectedVersion") match
        case None | Some(JsonValue.Null) => Right(None)
        case Some(v) =>
          decodeInt64(v).flatMap(n =>
            StreamVersion(n).left
              .map(e => WireCodecError(s"invalid nextExpectedVersion: $e"))
              .map(Some(_))
          )
      lastPos <- json.field("lastGlobalPosition") match
        case None | Some(JsonValue.Null) => Right(None)
        case Some(v) =>
          decodeInt64(v).flatMap(n =>
            GlobalPosition(n).left
              .map(e => WireCodecError(s"invalid lastGlobalPosition: $e"))
              .map(Some(_))
          )
      eventsArr <- json
        .field("recordedEvents")
        .flatMap(_.asArray)
        .toRight(WireCodecError("missing recordedEvents"))
      events <- sequenceEither(eventsArr.map(decodeStoredEvent(_, blobs)))
    yield AppendResult(sid, nextVer, lastPos, events)

  def encodeSnapshot(
      snap: Snapshot,
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue =
    JsonValue.obj(
      "streamId" -> JsonValue.Str(snap.streamId.asString),
      "streamVersion" -> encodeInt64(snap.streamVersion.toLong),
      "schemaVersion" -> JsonValue.fromInt(snap.schemaVersion.toInt),
      "payload" -> encodePayload(snap.payload, blobs),
      "recordedAt" -> encodeInt64(snap.recordedAt.epochMillis)
    )

  def decodeSnapshot(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, Snapshot] =
    for
      sidStr <- requiredString(json, "streamId")
      sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
      verJson <- json.field("streamVersion").toRight(WireCodecError("missing streamVersion"))
      verRaw <- decodeInt64(verJson)
      ver <- StreamVersion(verRaw).left.map(e => WireCodecError(s"invalid streamVersion: $e"))
      svInt <- json
        .field("schemaVersion")
        .flatMap(_.asInt)
        .toRight(WireCodecError("missing schemaVersion"))
      sv <- SchemaVersion(svInt).left.map(e => WireCodecError(s"invalid schemaVersion: $e"))
      payloadJson <- json.field("payload").toRight(WireCodecError("missing payload"))
      payload <- decodePayload(payloadJson, blobs)
      recJson <- json.field("recordedAt").toRight(WireCodecError("missing recordedAt"))
      recRaw <- decodeInt64(recJson)
      rec <- Timestamp(recRaw).left.map(e => WireCodecError(s"invalid recordedAt: $e"))
    yield Snapshot(sid, ver, payload, rec, sv)

  def encodeSnapshotPolicy(policy: SnapshotPolicy): JsonValue =
    policy.interval match
      case None => unitVariant("never")
      case Some(1) => unitVariant("always")
      case Some(n) => tagged("every", JsonValue.obj("interval" -> JsonValue.fromInt(n)))

  def decodeSnapshotPolicy(json: JsonValue): Either[WireCodecError, SnapshotPolicy] =
    decodeSingleTag(json).flatMap {
      case ("never", v) => expectUnitObject(v, "never").map(_ => SnapshotPolicy.never)
      case ("always", v) => expectUnitObject(v, "always").map(_ => SnapshotPolicy.always)
      case ("every", obj) =>
        obj
          .field("interval")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing interval for SnapshotPolicy.every"))
          .flatMap(n =>
            SnapshotPolicy.every(n).left.map(e => WireCodecError(s"invalid interval: $e"))
          )
      case (tag, _) => Left(WireCodecError(s"unknown SnapshotPolicy tag '$tag'"))
    }

  def encodeCodecError(err: CodecError): JsonValue = err match
    case CodecError.UnknownEventType(et) =>
      tagged("unknownEventType", JsonValue.obj("eventType" -> JsonValue.Str(et.asString)))
    case CodecError.PayloadMismatch(et, exp, act) =>
      tagged(
        "payloadMismatch",
        JsonValue.obj(
          "eventType" -> JsonValue.Str(et.asString),
          "expected" -> encodePayloadKind(exp),
          "actual" -> encodePayloadKind(act)
        )
      )
    case CodecError.MalformedPayload(et, reason) =>
      tagged(
        "malformedPayload",
        JsonValue.obj(
          "eventType" -> JsonValue.Str(et.asString),
          "reason" -> JsonValue.Str(reason)
        )
      )
    case CodecError.EncodeFailed(reason) =>
      tagged("encodeFailed", JsonValue.obj("reason" -> JsonValue.Str(reason)))
    case CodecError.UpcastFailed(et, reason) =>
      tagged(
        "upcastFailed",
        JsonValue.obj(
          "eventType" -> JsonValue.Str(et.asString),
          "reason" -> JsonValue.Str(reason)
        )
      )

  def decodeCodecError(json: JsonValue): Either[WireCodecError, CodecError] =
    decodeSingleTag(json).flatMap {
      case ("unknownEventType", obj) =>
        for
          etStr <- requiredString(obj, "eventType")
          et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
        yield CodecError.UnknownEventType(et)
      case ("payloadMismatch", obj) =>
        for
          etStr <- requiredString(obj, "eventType")
          et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
          expJson <- obj.field("expected").toRight(WireCodecError("missing expected"))
          exp <- decodePayloadKind(expJson)
          actJson <- obj.field("actual").toRight(WireCodecError("missing actual"))
          act <- decodePayloadKind(actJson)
        yield CodecError.PayloadMismatch(et, exp, act)
      case ("malformedPayload", obj) =>
        for
          etStr <- requiredString(obj, "eventType")
          et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
          reason <- requiredString(obj, "reason")
        yield CodecError.MalformedPayload(et, reason)
      case ("encodeFailed", obj) =>
        requiredString(obj, "reason").map(CodecError.EncodeFailed(_))
      case ("upcastFailed", obj) =>
        for
          etStr <- requiredString(obj, "eventType")
          et <- EventType(etStr).left.map(e => WireCodecError(s"invalid eventType: $e"))
          reason <- requiredString(obj, "reason")
        yield CodecError.UpcastFailed(et, reason)
      case (tag, _) => Left(WireCodecError(s"unknown CodecError tag '$tag'"))
    }

  def encodeEventStoreError(err: EventStoreError): JsonValue = err match
    case EventStoreError.ConcurrencyConflict(sid, expected, actual) =>
      val fields = ArrayBuffer.empty[(String, JsonValue)]
      fields += ("streamId" -> JsonValue.Str(sid.asString))
      fields += ("expected" -> encodeExpectedVersion(expected))
      actual.foreach(v => fields += ("actual" -> encodeInt64(v.toLong)))
      tagged("concurrencyConflict", JsonValue.Obj(fields.toVector))
    case EventStoreError.DuplicateEventId(sid, eid) =>
      tagged(
        "duplicateEventId",
        JsonValue.obj(
          "streamId" -> JsonValue.Str(sid.asString),
          "eventId" -> JsonValue.Str(eid.asString)
        )
      )
    case EventStoreError.CodecError(ce) =>
      tagged("codecError", encodeCodecError(ce))
    case EventStoreError.InvalidStream(sid, reason) =>
      tagged(
        "invalidStream",
        JsonValue.obj(
          "streamId" -> JsonValue.Str(sid.asString),
          "reason" -> JsonValue.Str(reason)
        )
      )
    case EventStoreError.StorageError(reason) =>
      tagged("storageError", JsonValue.obj("reason" -> JsonValue.Str(reason)))

  def decodeEventStoreError(json: JsonValue): Either[WireCodecError, EventStoreError] =
    decodeSingleTag(json).flatMap {
      case ("concurrencyConflict", obj) =>
        for
          sidStr <- requiredString(obj, "streamId")
          sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
          expJson <- obj.field("expected").toRight(WireCodecError("missing expected"))
          exp <- decodeExpectedVersion(expJson)
          act <- obj.field("actual") match
            case None | Some(JsonValue.Null) => Right(None)
            case Some(v) =>
              decodeInt64(v).flatMap(n =>
                StreamVersion(n).left
                  .map(e => WireCodecError(s"invalid actual version: $e"))
                  .map(Some(_))
              )
        yield EventStoreError.ConcurrencyConflict(sid, exp, act)
      case ("duplicateEventId", obj) =>
        for
          sidStr <- requiredString(obj, "streamId")
          sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
          eidStr <- requiredString(obj, "eventId")
          eid <- EventId(eidStr).left.map(e => WireCodecError(s"invalid eventId: $e"))
        yield EventStoreError.DuplicateEventId(sid, eid)
      case ("codecError", v) =>
        decodeCodecError(v).map(EventStoreError.CodecError(_))
      case ("invalidStream", obj) =>
        for
          sidStr <- requiredString(obj, "streamId")
          sid <- StreamId(sidStr).left.map(e => WireCodecError(s"invalid streamId: $e"))
          reason <- requiredString(obj, "reason")
        yield EventStoreError.InvalidStream(sid, reason)
      case ("storageError", obj) =>
        requiredString(obj, "reason").map(EventStoreError.StorageError(_))
      case (tag, _) => Left(WireCodecError(s"unknown EventStoreError tag '$tag'"))
    }

  def decodeBridgeError(json: JsonValue): Either[WireCodecError, BridgeError] =
    for
      codeStr <- requiredString(json, "code")
      code <- codeStr match
        case "invalidHandle" => Right(BridgeErrorCode.InvalidHandle)
        case "wrongHandleKind" => Right(BridgeErrorCode.WrongHandleKind)
        case "handleClosed" => Right(BridgeErrorCode.HandleClosed)
        case "wireMismatch" => Right(BridgeErrorCode.WireMismatch)
        case "sessionClosed" => Right(BridgeErrorCode.SessionClosed)
        case "invalidUtf8" => Right(BridgeErrorCode.InvalidUtf8)
        case "internal" => Right(BridgeErrorCode.Internal)
        case other => Left(WireCodecError(s"unknown BridgeError code '$other'"))
      reason <- requiredString(json, "reason")
    yield BridgeError(code, reason)

  def decodeEnvelope[A, E](
      json: JsonValue,
      decodeOk: JsonValue => Either[WireCodecError, A],
      decodeErr: JsonValue => Either[WireCodecError, E]
  ): Either[WireCodecError, WireReply[A, E]] =
    decodeSingleTag(json).flatMap {
      case ("ok", v) => decodeOk(v).map(WireReply.Ok(_))
      case ("err", v) => decodeErr(v).map(WireReply.Err(_))
      case ("bridgeErr", v) => decodeBridgeError(v).map(WireReply.BridgeFailure(_))
      case (tag, _) => Left(WireCodecError(s"unknown envelope tag '$tag'"))
    }

  def decodeUnitOk(json: JsonValue): Either[WireCodecError, Unit] =
    json match
      case JsonValue.Null => Right(())
      case _ => Left(WireCodecError("expected null for unit ok"))

  def encodeStreamIdError(err: StreamIdError): JsonValue = err match
    case StreamIdError.Empty(input) =>
      tagged("empty", JsonValue.obj("input" -> JsonValue.Str(input)))
    case StreamIdError.SurroundingWhitespace(input) =>
      tagged("surroundingWhitespace", JsonValue.obj("input" -> JsonValue.Str(input)))
    case StreamIdError.ControlCharacter(input) =>
      tagged("controlCharacter", JsonValue.obj("input" -> JsonValue.Str(input)))
    case StreamIdError.TooLong(input, maxLen, actualLen) =>
      tagged(
        "tooLong",
        JsonValue.obj(
          "input" -> JsonValue.Str(input),
          "maxLength" -> JsonValue.fromInt(maxLen),
          "actualLength" -> JsonValue.fromInt(actualLen)
        )
      )

  def decodeStreamIdError(json: JsonValue): Either[WireCodecError, StreamIdError] =
    decodeSingleTag(json).flatMap {
      case ("empty", obj) => requiredString(obj, "input").map(StreamIdError.Empty(_))
      case ("surroundingWhitespace", obj) =>
        requiredString(obj, "input").map(StreamIdError.SurroundingWhitespace(_))
      case ("controlCharacter", obj) =>
        requiredString(obj, "input").map(StreamIdError.ControlCharacter(_))
      case ("tooLong", obj) =>
        for
          input <- requiredString(obj, "input")
          maxLen <- obj
            .field("maxLength")
            .flatMap(_.asInt)
            .toRight(WireCodecError("missing maxLength"))
          actualLen <- obj
            .field("actualLength")
            .flatMap(_.asInt)
            .toRight(WireCodecError("missing actualLength"))
        yield StreamIdError.TooLong(input, maxLen, actualLen)
      case (tag, _) => Left(WireCodecError(s"unknown StreamIdError tag '$tag'"))
    }

  def encodeStreamVersionError(err: StreamVersionError): JsonValue = err match
    case StreamVersionError.NonPositive(v) =>
      tagged("nonPositive", JsonValue.obj("value" -> encodeInt64(v)))

  def decodeStreamVersionError(json: JsonValue): Either[WireCodecError, StreamVersionError] =
    decodeSingleTag(json).flatMap {
      case ("nonPositive", obj) =>
        obj
          .field("value")
          .toRight(WireCodecError("missing value"))
          .flatMap(decodeInt64)
          .map(StreamVersionError.NonPositive(_))
      case (tag, _) => Left(WireCodecError(s"unknown StreamVersionError tag '$tag'"))
    }

  def encodeTimestampError(err: TimestampError): JsonValue = err match
    case TimestampError.Negative(ms) =>
      tagged("negative", JsonValue.obj("epochMillis" -> encodeInt64(ms)))
    case TimestampError.Overflow(base, delta) =>
      tagged(
        "overflow",
        JsonValue.obj("baseMillis" -> encodeInt64(base), "deltaMillis" -> encodeInt64(delta))
      )

  def decodeTimestampError(json: JsonValue): Either[WireCodecError, TimestampError] =
    decodeSingleTag(json).flatMap {
      case ("negative", obj) =>
        obj
          .field("epochMillis")
          .toRight(WireCodecError("missing epochMillis"))
          .flatMap(decodeInt64)
          .map(TimestampError.Negative(_))
      case ("overflow", obj) =>
        for
          base <- obj
            .field("baseMillis")
            .toRight(WireCodecError("missing baseMillis"))
            .flatMap(decodeInt64)
          delta <- obj
            .field("deltaMillis")
            .toRight(WireCodecError("missing deltaMillis"))
            .flatMap(decodeInt64)
        yield TimestampError.Overflow(base, delta)
      case (tag, _) => Left(WireCodecError(s"unknown TimestampError tag '$tag'"))
    }

  def encodeBatchSizeError(err: BatchSizeError): JsonValue = err match
    case BatchSizeError.NonPositive(v) =>
      tagged("nonPositive", JsonValue.obj("value" -> JsonValue.fromInt(v)))

  def decodeBatchSizeError(json: JsonValue): Either[WireCodecError, BatchSizeError] =
    decodeSingleTag(json).flatMap {
      case ("nonPositive", obj) =>
        obj
          .field("value")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing Int value"))
          .map(BatchSizeError.NonPositive(_))
      case (tag, _) => Left(WireCodecError(s"unknown BatchSizeError tag '$tag'"))
    }

  def requiredString(json: JsonValue, field: String): Either[WireCodecError, String] =
    json
      .field(field)
      .flatMap(_.asString)
      .toRight(WireCodecError(s"missing or non-string field '$field'"))

  def sequenceEither[A](
      items: Vector[Either[WireCodecError, A]]
  ): Either[WireCodecError, Vector[A]] =
    val out = ArrayBuffer.empty[A]
    var i = 0
    while i < items.length do
      items(i) match
        case Left(err) => return Left(err)
        case Right(a) => out += a
      i += 1
    Right(out.toVector)
