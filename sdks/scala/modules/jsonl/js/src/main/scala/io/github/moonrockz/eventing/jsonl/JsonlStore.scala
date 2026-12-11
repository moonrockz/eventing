package io.github.moonrockz.eventing.jsonl

import io.github.moonrockz.eventing.*

import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}
import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport
import scala.scalajs.js.typedarray.Uint8Array

@js.native
private trait RawJsonlReply extends js.Object:
  val wireVersion: Int = js.native
  val json: String = js.native
  val blobs: js.Array[Uint8Array] = js.native
  val handle: js.UndefOr[js.Any] = js.native

@js.native
@JSImport("@moonrockz/eventing-jsonl/bridge", "jsonlBridge")
private object RawJsonlBridge extends js.Object:
  val wireVersion: Int = js.native
  def open(configJson: String): js.Promise[RawJsonlReply] = js.native
  def setClock(handle: js.Any, millisStr: String): RawJsonlReply = js.native
  def append(
      handle: js.Any,
      requestJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawJsonlReply] = js.native
  def readStream(handle: js.Any, requestJson: String): js.Promise[RawJsonlReply] = js.native
  def readAll(handle: js.Any, requestJson: String): js.Promise[RawJsonlReply] = js.native
  def streamVersion(handle: js.Any, streamId: String): js.Promise[RawJsonlReply] = js.native
  def checkpointLoad(handle: js.Any, projectionName: String): js.Promise[RawJsonlReply] = js.native
  def checkpointSave(
      handle: js.Any,
      projectionName: String,
      positionStr: String
  ): js.Promise[RawJsonlReply] = js.native
  def snapshotLoad(handle: js.Any, streamId: String): js.Promise[RawJsonlReply] = js.native
  def snapshotSave(
      handle: js.Any,
      snapshotJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawJsonlReply] = js.native
  def close(handle: js.Any): js.Promise[RawJsonlReply] = js.native
  def isClosed(handle: js.Any): RawJsonlReply = js.native

private object JsonlJsCodec:
  def blobsToJs(blobs: ArrayBuffer[IArray[Byte]]): js.Array[Uint8Array] =
    val out = new js.Array[Uint8Array](blobs.length)
    var i = 0
    while i < blobs.length do
      val src = blobs(i)
      val arr = new Uint8Array(src.length)
      var j = 0
      while j < src.length do
        arr(j) = (src(j) & 0xff).toShort
        j += 1
      out(i) = arr
      i += 1
    out

  def blobsFromJs(arr: js.Array[Uint8Array]): Vector[IArray[Byte]] =
    val out = Vector.newBuilder[IArray[Byte]]
    var i = 0
    while i < arr.length do
      val src = arr(i)
      val bytes = new Array[Byte](src.length)
      var j = 0
      while j < src.length do
        bytes(j) = src(j).toByte
        j += 1
      out += IArray.unsafeFromArray(bytes)
      i += 1
    out.result()

  def parseReply[A](
      reply: RawJsonlReply,
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A]
  ): Either[EventStoreError, A] =
    val blobs = blobsFromJs(reply.blobs)
    JsonValue.parse(reply.json) match
      case Left(err) => Left(EventStoreError.StorageError(s"invalid JSONL bridge JSON: $err"))
      case Right(doc) =>
        WireCodec.decodeEnvelope(doc, decodeOk(_, blobs), WireCodec.decodeEventStoreError) match
          case Left(werr) => Left(EventStoreError.StorageError(werr.reason))
          case Right(WireReply.Ok(a)) => Right(a)
          case Right(WireReply.Err(e)) => Left(e)
          case Right(WireReply.BridgeFailure(b)) => Left(EventStoreError.StorageError(b.reason))

final class JsonlEventStore private[jsonl] (
    private val handle: js.Any,
    private val clockCoordinator: ClockWriteCoordinator
) extends EventStore:
  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    clockCoordinator.runSerialized { tsOpt =>
      val setClockErr = tsOpt.flatMap { ts =>
        val r = RawJsonlBridge.setClock(handle, ts.epochMillis.toString)
        JsonlJsCodec.parseReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
      }
      setClockErr match
        case Some(err) => Future.successful(Left(err))
        case None =>
          val blobs = ArrayBuffer.empty[IArray[Byte]]
          val fields = ArrayBuffer[(String, JsonValue)](
            "streamId" -> JsonValue.Str(streamId.asString),
            "expectedVersion" -> WireCodec.encodeExpectedVersion(expectedVersion),
            "events" -> JsonValue.Arr(events.map(WireCodec.encodeProposedEvent(_, blobs)))
          )
          streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
          RawJsonlBridge
            .append(
              handle,
              JsonValue.stringify(JsonValue.Obj(fields.toVector)),
              JsonlJsCodec.blobsToJs(blobs)
            )
            .toFuture
            .map(JsonlJsCodec.parseReply(_, WireCodec.decodeAppendResult))
    }

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    val req = JsonValue.obj(
      "streamId" -> JsonValue.Str(streamId.asString),
      "options" -> WireCodec.encodeReadStreamOptions(options)
    )
    RawJsonlBridge
      .readStream(handle, JsonValue.stringify(req))
      .toFuture
      .map {
        JsonlJsCodec.parseReply(
          _,
          (j, blobs) =>
            j.asArray
              .toRight(WireCodecError("expected array for readStream"))
              .flatMap(arr =>
                WireCodec.sequenceEither(arr.map(WireCodec.decodeStoredEvent(_, blobs)))
              )
        )
      }

  override def readAll(
      options: ReadAllOptions = ReadAllOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    RawJsonlBridge
      .readAll(handle, JsonValue.stringify(WireCodec.encodeReadAllOptions(options)))
      .toFuture
      .map {
        JsonlJsCodec.parseReply(
          _,
          (j, blobs) =>
            j.asArray
              .toRight(WireCodecError("expected array for readAll"))
              .flatMap(arr =>
                WireCodec.sequenceEither(arr.map(WireCodec.decodeStoredEvent(_, blobs)))
              )
        )
      }

  override def streamVersion(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[StreamVersion]]] =
    RawJsonlBridge
      .streamVersion(handle, streamId.asString)
      .toFuture
      .map {
        JsonlJsCodec.parseReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    StreamVersion(n).left
                      .map(e => WireCodecError(s"invalid streamVersion: $e"))
                      .map(Some(_))
                  )
        )
      }

final class JsonlCheckpointStore private[jsonl] (
    private val handle: js.Any,
    private val clockCoordinator: ClockWriteCoordinator
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    RawJsonlBridge
      .checkpointLoad(handle, projectionName.asString)
      .toFuture
      .map {
        JsonlJsCodec.parseReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    GlobalPosition(n).left
                      .map(e => WireCodecError(s"invalid position: $e"))
                      .map(Some(_))
                  )
        )
      }

  override def save(
      projectionName: ProjectionName,
      position: GlobalPosition
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    clockCoordinator.runSerialized { tsOpt =>
      val setClockErr = tsOpt.flatMap { ts =>
        val r = RawJsonlBridge.setClock(handle, ts.epochMillis.toString)
        JsonlJsCodec.parseReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
      }
      setClockErr match
        case Some(err) => Future.successful(Left(err))
        case None =>
          RawJsonlBridge
            .checkpointSave(handle, projectionName.asString, position.toLong.toString)
            .toFuture
            .map(JsonlJsCodec.parseReply(_, (j, _) => WireCodec.decodeUnitOk(j)))
    }

final class JsonlSnapshotStore private[jsonl] (private val handle: js.Any) extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    RawJsonlBridge
      .snapshotLoad(handle, streamId.asString)
      .toFuture
      .map {
        JsonlJsCodec.parseReply(
          _,
          (j, blobs) =>
            j match
              case JsonValue.Null => Right(None)
              case other => WireCodec.decodeSnapshot(other, blobs).map(Some(_))
        )
      }

  override def save(
      snapshot: Snapshot
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val encoded = WireCodec.encodeSnapshot(snapshot, blobs)
    RawJsonlBridge
      .snapshotSave(handle, JsonValue.stringify(encoded), JsonlJsCodec.blobsToJs(blobs))
      .toFuture
      .map(JsonlJsCodec.parseReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class JsonlStore private (
    private val handle: js.Any,
    val config: JsonlConfig,
    private val clockCoordinator: ClockWriteCoordinator
):
  def eventStore: JsonlEventStore = new JsonlEventStore(handle, clockCoordinator)
  def checkpointStore: JsonlCheckpointStore = new JsonlCheckpointStore(handle, clockCoordinator)
  def snapshotStore: JsonlSnapshotStore = new JsonlSnapshotStore(handle)

  def isClosed: Boolean =
    val reply = RawJsonlBridge.isClosed(handle)
    JsonValue
      .parse(reply.json)
      .toOption
      .flatMap(_.field("ok"))
      .flatMap(_.asBoolean)
      .getOrElse(false)

  def close()(using ExecutionContext): Future[Unit] =
    RawJsonlBridge.close(handle).toFuture.map(_ => ())

object JsonlStore:
  def open(config: JsonlConfig)(using
      ExecutionContext
  ): Future[Either[JsonlOpenError, JsonlStore]] =
    if RawJsonlBridge.wireVersion != WireCodec.WireVersion then
      Future.successful(
        Left(
          JsonlOpenError.IoError(
            s"JSONL bridge wireVersion mismatch: expected ${WireCodec.WireVersion}, got ${RawJsonlBridge.wireVersion}"
          )
        )
      )
    else
      RawJsonlBridge
        .open(JsonValue.stringify(JsonlWire.encodeOpenConfig(config)))
        .toFuture
        .map { reply =>
          JsonValue.parse(reply.json) match
            case Left(err) => Left(JsonlOpenError.IoError(s"invalid JSONL open JSON: $err"))
            case Right(doc) =>
              (doc.field("ok"), reply.handle.toOption) match
                case (Some(_), Some(h)) =>
                  Right(new JsonlStore(h, config, new ClockWriteCoordinator(config.clock)))
                case _ =>
                  Left(
                    doc
                      .field("err")
                      .map(JsonlWire.decodeOpenError)
                      .getOrElse(JsonlOpenError.IoError(reply.json))
                  )
        }
