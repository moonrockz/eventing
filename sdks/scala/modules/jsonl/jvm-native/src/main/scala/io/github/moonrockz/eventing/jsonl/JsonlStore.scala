package io.github.moonrockz.eventing.jsonl

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*

import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{Await, ExecutionContext, Future}
import scala.concurrent.duration.*

private object JsonlNativeCodec:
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

final class JsonlEventStore private[jsonl] (
    private val owner: NativeHandleOwner,
    private val clockCoordinator: ClockWriteCoordinator
) extends EventStore:
  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    clockCoordinator.runSerialized { tsOpt =>
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val fields = ArrayBuffer[(String, JsonValue)](
        "streamId" -> JsonValue.Str(streamId.asString),
        "expectedVersion" -> WireCodec.encodeExpectedVersion(expectedVersion),
        "events" -> JsonValue.Arr(events.map(WireCodec.encodeProposedEvent(_, blobs)))
      )
      streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
      tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
      owner.session
        .request(
          NativeOpCodes.OpJsonlAppend,
          owner.handleId,
          JsonValue.stringify(JsonValue.Obj(fields.toVector)),
          blobs.toVector
        )
        .map(JsonlNativeCodec.parseStoreReply(_, WireCodec.decodeAppendResult))
    }

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    val req = JsonValue.obj(
      "streamId" -> JsonValue.Str(streamId.asString),
      "options" -> WireCodec.encodeReadStreamOptions(options)
    )
    owner.session
      .request(NativeOpCodes.OpJsonlReadStream, owner.handleId, JsonValue.stringify(req))
      .map {
        JsonlNativeCodec.parseStoreReply(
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
    owner.session
      .request(
        NativeOpCodes.OpJsonlReadAll,
        owner.handleId,
        JsonValue.stringify(WireCodec.encodeReadAllOptions(options))
      )
      .map {
        JsonlNativeCodec.parseStoreReply(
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
    val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
    owner.session
      .request(NativeOpCodes.OpJsonlStreamVersion, owner.handleId, JsonValue.stringify(req))
      .map {
        JsonlNativeCodec.parseStoreReply(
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
    private val owner: NativeHandleOwner,
    private val clockCoordinator: ClockWriteCoordinator
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    val req = JsonValue.obj("projectionName" -> JsonValue.Str(projectionName.asString))
    owner.session
      .request(NativeOpCodes.OpJsonlCheckpointLoad, owner.handleId, JsonValue.stringify(req))
      .map {
        JsonlNativeCodec.parseStoreReply(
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
      val fields = ArrayBuffer[(String, JsonValue)](
        "projectionName" -> JsonValue.Str(projectionName.asString),
        "globalPosition" -> WireCodec.encodeInt64(position.toLong)
      )
      tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
      owner.session
        .request(
          NativeOpCodes.OpJsonlCheckpointSave,
          owner.handleId,
          JsonValue.stringify(JsonValue.Obj(fields.toVector))
        )
        .map(JsonlNativeCodec.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))
    }

final class JsonlSnapshotStore private[jsonl] (
    private val owner: NativeHandleOwner
) extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
    owner.session
      .request(NativeOpCodes.OpJsonlSnapshotLoad, owner.handleId, JsonValue.stringify(req))
      .map {
        JsonlNativeCodec.parseStoreReply(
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
    owner.session
      .request(
        NativeOpCodes.OpJsonlSnapshotSave,
        owner.handleId,
        JsonValue.stringify(encoded),
        blobs.toVector
      )
      .map(JsonlNativeCodec.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class JsonlStore private (
    private val owner: NativeHandleOwner,
    val config: JsonlConfig,
    private val clockCoordinator: ClockWriteCoordinator
):
  val eventStore: JsonlEventStore = new JsonlEventStore(owner, clockCoordinator)
  val checkpointStore: JsonlCheckpointStore = new JsonlCheckpointStore(owner, clockCoordinator)
  val snapshotStore: JsonlSnapshotStore = new JsonlSnapshotStore(owner)

  def isClosed: Boolean =
    if owner.isMarkedClosed then true
    else
      try
        val res =
          Await.result(
            owner.session.request(NativeOpCodes.OpJsonlIsClosed, owner.handleId, "{}"),
            5.seconds
          )
        res.toOption
          .flatMap(r => JsonValue.parse(r.json).toOption)
          .flatMap(_.field("ok"))
          .flatMap(_.asBoolean)
          .getOrElse(true)
      catch case _: Throwable => true

  def close()(using ExecutionContext): Future[Unit] =
    if owner.markClosed() then
      owner.session
        .request(NativeOpCodes.OpJsonlClose, owner.handleId, "{}")
        .map(_ => ())
    else Future.unit

object JsonlStore:
  def open(config: JsonlConfig)(using
      ExecutionContext
  ): Future[Either[JsonlOpenError, JsonlStore]] =
    NativeRuntime.shared match
      case Left(err) => Future.successful(Left(JsonlOpenError.IoError(err.message)))
      case Right(session) => openWithSession(session, config)

  private[jsonl] def openWithSession(session: NativeBridgeSession, config: JsonlConfig)(using
      ExecutionContext
  ): Future[Either[JsonlOpenError, JsonlStore]] =
    session
      .request(
        NativeOpCodes.OpJsonlOpen,
        0L,
        JsonValue.stringify(JsonlWire.encodeOpenConfig(config))
      )
      .map {
        case Left(err) => Left(JsonlOpenError.IoError(err.message))
        case Right(reply) =>
          JsonValue.parse(reply.json) match
            case Left(e) => Left(JsonlOpenError.IoError(s"invalid JSONL open JSON: $e"))
            case Right(doc) =>
              doc
                .field("ok")
                .flatMap(_.field("handleId"))
                .flatMap(_.asString)
                .flatMap(_.toLongOption) match
                case Some(hid) =>
                  Right(
                    new JsonlStore(
                      session.ownHandle(hid),
                      config,
                      new ClockWriteCoordinator(config.clock)
                    )
                  )
                case None =>
                  doc.field("err") match
                    case Some(errJson) => Left(JsonlWire.decodeOpenError(errJson))
                    case None => Left(JsonlOpenError.IoError(reply.json))
      }
