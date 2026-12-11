package io.github.moonrockz.eventing.indexeddb

import io.github.moonrockz.eventing.*

import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}
import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport
import scala.scalajs.js.typedarray.Uint8Array

enum IndexedDbConfigError derives CanEqual:
  case EmptyName(field: String)
  case ControlCharacter(field: String, input: String)
  case ReservedStoreName(name: String)
  case InvalidSchemaVersion(value: Long)
  case DuplicateStoreName(name: String)

enum IndexedDbOpenError derives CanEqual:
  case Unavailable(reason: String)
  case UnsupportedSchemaVersion(found: Int, maxSupported: Int)
  case VersionTooLow(requested: Long, existing: Long)
  case Blocked(reason: String)
  case UpgradeAborted(reason: String)
  case MissingProjectionStore(name: ObjectStoreName)
  case MissingEventingStores(reason: String)
  case StorageError(reason: String)

enum IdbDurability derives CanEqual:
  case Strict
  case Relaxed
  case Default

enum IndexedDbCloseReason derives CanEqual:
  case Explicit
  case VersionChange
  case Abnormal

opaque type IndexedDbName = String
object IndexedDbName:
  def apply(raw: String): Either[IndexedDbConfigError, IndexedDbName] =
    validateNonEmptyNoControl("database", raw)

  private[indexeddb] def unsafe(raw: String): IndexedDbName = raw

  given CanEqual[IndexedDbName, IndexedDbName] = CanEqual.derived
  given Ordering[IndexedDbName] = Ordering.String

  extension (self: IndexedDbName) def asString: String = self

opaque type ObjectStoreName = String
object ObjectStoreName:
  private val Reserved: Set[String] =
    Set("eventing_meta", "eventing_events", "eventing_checkpoints", "eventing_snapshots")

  def apply(raw: String): Either[IndexedDbConfigError, ObjectStoreName] =
    validateNonEmptyNoControl("object_store", raw).flatMap { name =>
      if Reserved.contains(name) then Left(IndexedDbConfigError.ReservedStoreName(name))
      else Right(name)
    }

  private[indexeddb] def unsafe(raw: String): ObjectStoreName = raw

  given CanEqual[ObjectStoreName, ObjectStoreName] = CanEqual.derived
  given Ordering[ObjectStoreName] = Ordering.String

  extension (self: ObjectStoreName) def asString: String = self

opaque type IndexedDbSchemaVersion = Long
object IndexedDbSchemaVersion:
  final val MaxValue: Long = 9007199254740991L
  val first: IndexedDbSchemaVersion = 1L

  def apply(value: Long): Either[IndexedDbConfigError, IndexedDbSchemaVersion] =
    if value < 1L || value > MaxValue then Left(IndexedDbConfigError.InvalidSchemaVersion(value))
    else Right(value)

  given CanEqual[IndexedDbSchemaVersion, IndexedDbSchemaVersion] = CanEqual.derived
  given Ordering[IndexedDbSchemaVersion] = Ordering.Long

  extension (self: IndexedDbSchemaVersion) def toLong: Long = self

opaque type BroadcastChannelName = String
object BroadcastChannelName:
  def apply(raw: String): Either[IndexedDbConfigError, BroadcastChannelName] =
    validateNonEmptyNoControl("broadcast_channel", raw)

  given CanEqual[BroadcastChannelName, BroadcastChannelName] = CanEqual.derived
  given Ordering[BroadcastChannelName] = Ordering.String

  extension (self: BroadcastChannelName) def asString: String = self

private def validateNonEmptyNoControl(
    field: String,
    raw: String
): Either[IndexedDbConfigError, String] =
  if raw.isEmpty then Left(IndexedDbConfigError.EmptyName(field))
  else
    var i = 0
    while i < raw.length do
      val c = raw.charAt(i).toInt
      if c < 0x20 || c == 0x7f then return Left(IndexedDbConfigError.ControlCharacter(field, raw))
      i += 1
    Right(raw)

final case class ProjectionStoreSpec(name: ObjectStoreName) derives CanEqual

final class IndexedDbConfig private (
    val database: IndexedDbName,
    val clock: Clock,
    val schemaVersion: IndexedDbSchemaVersion,
    val durability: IdbDurability,
    val projectionStores: Vector[ProjectionStoreSpec],
    val broadcastChannel: Option[BroadcastChannelName]
)

object IndexedDbConfig:
  def apply(
      database: IndexedDbName,
      clock: Clock = Clock.system,
      schemaVersion: IndexedDbSchemaVersion = IndexedDbSchemaVersion.first,
      durability: IdbDurability = IdbDurability.Default,
      projectionStores: Seq[ProjectionStoreSpec] = Seq.empty,
      broadcastChannel: Option[BroadcastChannelName] = None
  ): Either[IndexedDbConfigError, IndexedDbConfig] =
    val seen = scala.collection.mutable.HashSet.empty[String]
    val vec = projectionStores.toVector
    var i = 0
    while i < vec.length do
      val name = vec(i).name.asString
      if !seen.add(name) then return Left(IndexedDbConfigError.DuplicateStoreName(name))
      i += 1
    Right(
      new IndexedDbConfig(database, clock, schemaVersion, durability, vec, broadcastChannel)
    )

final class IdbEnvironment private (private[indexeddb] val rawSpec: js.Dynamic)

object IdbEnvironment:
  val global: IdbEnvironment = new IdbEnvironment(js.Dynamic.literal(kind = "global"))
  val unavailable: IdbEnvironment = new IdbEnvironment(js.Dynamic.literal(kind = "unavailable"))
  def custom(indexedDB: js.Any, idbKeyRange: js.Any): IdbEnvironment =
    new IdbEnvironment(
      js.Dynamic.literal(kind = "custom", indexedDB = indexedDB, IDBKeyRange = idbKeyRange)
    )

enum IdbProjectionValue derives CanEqual:
  case Json(value: JsonValue)
  case Binary(bytes: IArray[Byte])

  def toByteArrayOption: Option[Array[Byte]] = this match
    case IdbProjectionValue.Binary(arr) => Some(IArray.genericWrapArray(arr).toArray)
    case IdbProjectionValue.Json(_) => None

object IdbProjectionValue:
  def binary(bytes: Array[Byte]): IdbProjectionValue =
    IdbProjectionValue.Binary(IArray.unsafeFromArray(bytes.clone()))

final case class IdbProjectionKey(store: ObjectStoreName, key: String) derives CanEqual

enum IdbProjectionOp derives CanEqual:
  case Put(store: ObjectStoreName, key: String, value: IdbProjectionValue)
  case Delete(store: ObjectStoreName, key: String)

final class IdbProjectionSnapshot private[indexeddb] (
    private val entries: Map[(String, String), Option[IdbProjectionValue]]
):
  def get(key: IdbProjectionKey): Option[IdbProjectionValue] =
    entries.get((key.store.asString, key.key)).flatten

  def length: Int = entries.size

final case class IndexedDbInlineProjection(
    keysToRead: Vector[StoredEvent[Payload]] => Vector[IdbProjectionKey] = _ => Vector.empty,
    project: (
        Vector[StoredEvent[Payload]],
        IdbProjectionSnapshot
    ) => Either[EventStoreError, Vector[IdbProjectionOp]]
)

final case class CommitNotification(
    database: IndexedDbName,
    streamId: StreamId,
    streamType: Option[StreamType],
    firstPosition: GlobalPosition,
    lastPosition: GlobalPosition,
    streamVersion: StreamVersion
) derives CanEqual

final class IdbSubscription private[indexeddb] (private val handle: js.Any):
  def unsubscribe(): Unit =
    val _ = RawIndexedDbBridge.unsubscribe(handle)

@js.native
private trait RawBridgeReply extends js.Object:
  val wireVersion: Int = js.native
  val json: String = js.native
  val blobs: js.Array[Uint8Array] = js.native
  val handle: js.UndefOr[js.Any] = js.native

@js.native
@JSImport("@moonrockz/eventing-indexeddb/bridge", "indexedDbBridge")
private object RawIndexedDbBridge extends js.Object:
  val wireVersion: Int = js.native
  def open(configJson: String, envSpec: js.Any): js.Promise[RawBridgeReply] = js.native
  def setClock(handle: js.Any, millisStr: String): RawBridgeReply = js.native
  def append(
      handle: js.Any,
      requestJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawBridgeReply] = js.native
  def readStream(handle: js.Any, requestJson: String): js.Promise[RawBridgeReply] = js.native
  def readAll(handle: js.Any, requestJson: String): js.Promise[RawBridgeReply] = js.native
  def streamVersion(handle: js.Any, streamId: String): js.Promise[RawBridgeReply] = js.native
  def checkpointLoad(handle: js.Any, projectionName: String): js.Promise[RawBridgeReply] = js.native
  def checkpointSave(
      handle: js.Any,
      projectionName: String,
      positionStr: String
  ): js.Promise[RawBridgeReply] = js.native
  def snapshotLoad(handle: js.Any, streamId: String): js.Promise[RawBridgeReply] = js.native
  def snapshotSave(
      handle: js.Any,
      snapshotJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawBridgeReply] = js.native
  def withInlineProjection(
      handle: js.Any,
      keysToReadCb: js.Function2[String, js.Array[Uint8Array], js.Any],
      projectCb: js.Function2[String, js.Array[Uint8Array], js.Any]
  ): RawBridgeReply = js.native
  def readProjection(
      handle: js.Any,
      storeName: String,
      key: String
  ): js.Promise[RawBridgeReply] = js.native
  def subscribe(handle: js.Any, listener: js.Function1[String, Unit]): RawBridgeReply = js.native
  def unsubscribe(handle: js.Any): RawBridgeReply = js.native
  def close(handle: js.Any): RawBridgeReply = js.native
  def isClosed(handle: js.Any): RawBridgeReply = js.native
  def closeReason(handle: js.Any): RawBridgeReply = js.native
  def isBroadcastAvailable(handle: js.Any): RawBridgeReply = js.native

private[indexeddb] object IdbWire:
  def toUint8Array(bytes: IArray[Byte]): Uint8Array =
    val arr = new Uint8Array(bytes.length)
    var i = 0
    while i < bytes.length do
      arr(i) = (bytes(i) & 0xff).toShort
      i += 1
    arr

  def fromUint8Array(arr: Uint8Array): IArray[Byte] =
    val out = new Array[Byte](arr.length)
    var i = 0
    while i < arr.length do
      out(i) = arr(i).toByte
      i += 1
    IArray.unsafeFromArray(out)

  def blobsToJs(blobs: ArrayBuffer[IArray[Byte]]): js.Array[Uint8Array] =
    val out = new js.Array[Uint8Array](blobs.length)
    var i = 0
    while i < blobs.length do
      out(i) = toUint8Array(blobs(i))
      i += 1
    out

  def blobsFromJs(arr: js.Array[Uint8Array]): Vector[IArray[Byte]] =
    val out = Vector.newBuilder[IArray[Byte]]
    var i = 0
    while i < arr.length do
      out += fromUint8Array(arr(i))
      i += 1
    out.result()

  def encodeDurability(d: IdbDurability): JsonValue = d match
    case IdbDurability.Strict => WireCodec.unitVariant("strict")
    case IdbDurability.Relaxed => WireCodec.unitVariant("relaxed")
    case IdbDurability.Default => WireCodec.unitVariant("default")

  def decodeCloseReason(json: JsonValue): Option[IndexedDbCloseReason] =
    WireCodec.decodeSingleTag(json).toOption.flatMap {
      case ("explicit", _) => Some(IndexedDbCloseReason.Explicit)
      case ("versionChange", _) => Some(IndexedDbCloseReason.VersionChange)
      case ("abnormal", _) => Some(IndexedDbCloseReason.Abnormal)
      case _ => None
    }

  def decodeOpenError(json: JsonValue): IndexedDbOpenError =
    WireCodec.decodeSingleTag(json) match
      case Right(("unavailable", obj)) =>
        IndexedDbOpenError.Unavailable(
          obj.field("reason").flatMap(_.asString).getOrElse("unavailable")
        )
      case Right(("unsupportedSchemaVersion", obj)) =>
        IndexedDbOpenError.UnsupportedSchemaVersion(
          obj.field("found").flatMap(_.asInt).getOrElse(0),
          obj.field("maxSupported").flatMap(_.asInt).getOrElse(0)
        )
      case Right(("versionTooLow", obj)) =>
        IndexedDbOpenError.VersionTooLow(
          obj.field("requested").flatMap(WireCodec.decodeInt64(_).toOption).getOrElse(0L),
          obj.field("existing").flatMap(WireCodec.decodeInt64(_).toOption).getOrElse(0L)
        )
      case Right(("blocked", obj)) =>
        IndexedDbOpenError.Blocked(obj.field("reason").flatMap(_.asString).getOrElse("blocked"))
      case Right(("upgradeAborted", obj)) =>
        IndexedDbOpenError.UpgradeAborted(
          obj.field("reason").flatMap(_.asString).getOrElse("upgrade aborted")
        )
      case Right(("missingProjectionStore", obj)) =>
        IndexedDbOpenError.MissingProjectionStore(
          ObjectStoreName.unsafe(obj.field("name").flatMap(_.asString).getOrElse(""))
        )
      case Right(("missingEventingStores", obj)) =>
        IndexedDbOpenError.MissingEventingStores(
          obj.field("reason").flatMap(_.asString).getOrElse("missing eventing stores")
        )
      case Right(("storageError", obj)) =>
        IndexedDbOpenError.StorageError(
          obj.field("reason").flatMap(_.asString).getOrElse("storage error")
        )
      case _ =>
        IndexedDbOpenError.StorageError(JsonValue.stringify(json))

  def decodeProjectionValue(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, IdbProjectionValue] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("json", v) => Right(IdbProjectionValue.Json(v))
      case ("binary", obj) =>
        obj
          .field("blobIndex")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing blobIndex"))
          .flatMap { idx =>
            if idx >= 0 && idx < blobs.length then Right(IdbProjectionValue.Binary(blobs(idx)))
            else Left(WireCodecError(s"blobIndex $idx out of bounds"))
          }
      case (tag, _) => Left(WireCodecError(s"unknown IdbProjectionValue tag '$tag'"))
    }

  def encodeProjectionValue(
      value: IdbProjectionValue,
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue = value match
    case IdbProjectionValue.Json(v) => WireCodec.tagged("json", v)
    case IdbProjectionValue.Binary(bytes) =>
      val idx = blobs.length
      blobs += bytes
      WireCodec.tagged("binary", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))

  def encodeProjectionOp(
      op: IdbProjectionOp,
      blobs: ArrayBuffer[IArray[Byte]]
  ): JsonValue = op match
    case IdbProjectionOp.Put(store, key, value) =>
      WireCodec.tagged(
        "put",
        JsonValue.obj(
          "store" -> JsonValue.Str(store.asString),
          "key" -> JsonValue.Str(key),
          "value" -> encodeProjectionValue(value, blobs)
        )
      )
    case IdbProjectionOp.Delete(store, key) =>
      WireCodec.tagged(
        "delete",
        JsonValue.obj(
          "store" -> JsonValue.Str(store.asString),
          "key" -> JsonValue.Str(key)
        )
      )

  def decodeCommitNotification(rawJson: String): Option[CommitNotification] =
    for
      doc <- JsonValue.parse(rawJson).toOption
      db <- doc.field("database").flatMap(_.asString).flatMap(IndexedDbName(_).toOption)
      sid <- doc.field("streamId").flatMap(_.asString).flatMap(StreamId(_).toOption)
      st = doc.field("streamType").flatMap(_.asString).flatMap(StreamType(_).toOption)
      first <- doc
        .field("firstPosition")
        .flatMap(WireCodec.decodeInt64(_).toOption)
        .flatMap(GlobalPosition(_).toOption)
      last <- doc
        .field("lastPosition")
        .flatMap(WireCodec.decodeInt64(_).toOption)
        .flatMap(GlobalPosition(_).toOption)
      ver <- doc
        .field("streamVersion")
        .flatMap(WireCodec.decodeInt64(_).toOption)
        .flatMap(StreamVersion(_).toOption)
    yield CommitNotification(db, sid, st, first, last, ver)

  def parseEventStoreReply[A](
      reply: RawBridgeReply,
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A]
  ): Either[EventStoreError, A] =
    val blobs = blobsFromJs(reply.blobs)
    JsonValue.parse(reply.json) match
      case Left(err) => Left(EventStoreError.StorageError(s"invalid bridge JSON: $err"))
      case Right(doc) =>
        WireCodec.decodeEnvelope(doc, decodeOk(_, blobs), WireCodec.decodeEventStoreError) match
          case Left(werr) => Left(EventStoreError.StorageError(werr.reason))
          case Right(WireReply.Ok(a)) => Right(a)
          case Right(WireReply.Err(e)) => Left(e)
          case Right(WireReply.BridgeFailure(b)) => Left(EventStoreError.StorageError(b.reason))

final class IndexedDbEventStore private[indexeddb] (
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
      val setClockErr: Option[EventStoreError] = tsOpt.flatMap { ts =>
        val r = RawIndexedDbBridge.setClock(handle, ts.epochMillis.toString)
        IdbWire.parseEventStoreReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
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
          val reqJson = JsonValue.stringify(JsonValue.Obj(fields.toVector))
          RawIndexedDbBridge
            .append(handle, reqJson, IdbWire.blobsToJs(blobs))
            .toFuture
            .map(IdbWire.parseEventStoreReply(_, WireCodec.decodeAppendResult))
    }

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    val req = JsonValue.obj(
      "streamId" -> JsonValue.Str(streamId.asString),
      "options" -> WireCodec.encodeReadStreamOptions(options)
    )
    RawIndexedDbBridge
      .readStream(handle, JsonValue.stringify(req))
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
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
    val req = WireCodec.encodeReadAllOptions(options)
    RawIndexedDbBridge
      .readAll(handle, JsonValue.stringify(req))
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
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
    RawIndexedDbBridge
      .streamVersion(handle, streamId.asString)
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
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

final class IndexedDbCheckpointStore private[indexeddb] (
    private val handle: js.Any,
    private val clockCoordinator: ClockWriteCoordinator
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    RawIndexedDbBridge
      .checkpointLoad(handle, projectionName.asString)
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    GlobalPosition(n).left
                      .map(e => WireCodecError(s"invalid checkpoint position: $e"))
                      .map(Some(_))
                  )
        )
      }

  override def save(
      projectionName: ProjectionName,
      position: GlobalPosition
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    clockCoordinator.runSerialized { tsOpt =>
      val setClockErr: Option[EventStoreError] = tsOpt.flatMap { ts =>
        val r = RawIndexedDbBridge.setClock(handle, ts.epochMillis.toString)
        IdbWire.parseEventStoreReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
      }
      setClockErr match
        case Some(err) => Future.successful(Left(err))
        case None =>
          RawIndexedDbBridge
            .checkpointSave(handle, projectionName.asString, position.toLong.toString)
            .toFuture
            .map(IdbWire.parseEventStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))
    }

final class IndexedDbSnapshotStore private[indexeddb] (private val handle: js.Any)
    extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    RawIndexedDbBridge
      .snapshotLoad(handle, streamId.asString)
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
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
    RawIndexedDbBridge
      .snapshotSave(handle, JsonValue.stringify(encoded), IdbWire.blobsToJs(blobs))
      .toFuture
      .map(IdbWire.parseEventStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class IndexedDbStore private (
    private val handle: js.Any,
    val config: IndexedDbConfig,
    private val clockCoordinator: ClockWriteCoordinator
):
  def eventStore: IndexedDbEventStore = new IndexedDbEventStore(handle, clockCoordinator)
  def checkpointStore: IndexedDbCheckpointStore =
    new IndexedDbCheckpointStore(handle, clockCoordinator)
  def snapshotStore: IndexedDbSnapshotStore = new IndexedDbSnapshotStore(handle)

  def withInlineProjection(projection: IndexedDbInlineProjection): IndexedDbStore =
    val keysCb: js.Function2[String, js.Array[Uint8Array], js.Any] = { (argJson, argBlobs) =>
      val blobs = IdbWire.blobsFromJs(argBlobs)
      val events = JsonValue
        .parse(argJson)
        .toOption
        .flatMap(_.asArray)
        .flatMap(arr =>
          WireCodec.sequenceEither(arr.map(WireCodec.decodeStoredEvent(_, blobs))).toOption
        )
        .getOrElse(Vector.empty)
      val keys = projection.keysToRead(events)
      val encoded = JsonValue.Arr(
        keys.map(k =>
          JsonValue.obj("store" -> JsonValue.Str(k.store.asString), "key" -> JsonValue.Str(k.key))
        )
      )
      js.Dynamic.literal(json = JsonValue.stringify(encoded))
    }

    val projectCb: js.Function2[String, js.Array[Uint8Array], js.Any] = { (argJson, argBlobs) =>
      val blobs = IdbWire.blobsFromJs(argBlobs)
      val doc = JsonValue.parse(argJson).toOption.getOrElse(JsonValue.obj())
      val events = doc
        .field("events")
        .flatMap(_.asArray)
        .flatMap(arr =>
          WireCodec.sequenceEither(arr.map(WireCodec.decodeStoredEvent(_, blobs))).toOption
        )
        .getOrElse(Vector.empty)
      val snapEntries = doc
        .field("snapshot")
        .flatMap(_.asArray)
        .getOrElse(Vector.empty)
        .flatMap { entry =>
          for
            store <- entry.field("store").flatMap(_.asString)
            key <- entry.field("key").flatMap(_.asString)
          yield
            val vOpt = entry.field("value") match
              case None | Some(JsonValue.Null) => None
              case Some(v) => IdbWire.decodeProjectionValue(v, blobs).toOption
            ((store, key), vOpt)
        }
        .toMap
      val result =
        try projection.project(events, new IdbProjectionSnapshot(snapEntries))
        catch
          case err: Throwable =>
            val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
            Left(EventStoreError.StorageError(s"IndexedDB inline projection threw: $msg"))
      result match
        case Left(err) =>
          js.Dynamic.literal(
            json = JsonValue.stringify(JsonValue.obj("err" -> WireCodec.encodeEventStoreError(err)))
          )
        case Right(ops) =>
          val outBlobs = ArrayBuffer.empty[IArray[Byte]]
          val encodedOps = JsonValue.Arr(ops.map(IdbWire.encodeProjectionOp(_, outBlobs)))
          js.Dynamic.literal(
            json = JsonValue.stringify(JsonValue.obj("ok" -> encodedOps)),
            blobs = IdbWire.blobsToJs(outBlobs)
          )
    }

    val reply = RawIndexedDbBridge.withInlineProjection(handle, keysCb, projectCb)
    val nextHandle = reply.handle.getOrElse(
      throw new IllegalStateException(
        s"Failed to register IndexedDB inline projection: ${reply.json}"
      )
    )
    new IndexedDbStore(nextHandle, config, clockCoordinator)

  def readProjection(
      store: ObjectStoreName,
      key: String
  )(using ExecutionContext): Future[Either[EventStoreError, Option[IdbProjectionValue]]] =
    RawIndexedDbBridge
      .readProjection(handle, store.asString, key)
      .toFuture
      .map {
        IdbWire.parseEventStoreReply(
          _,
          (j, blobs) =>
            j match
              case JsonValue.Null => Right(None)
              case other => IdbWire.decodeProjectionValue(other, blobs).map(Some(_))
        )
      }

  def subscribe(listener: CommitNotification => Unit): IdbSubscription =
    val cb: js.Function1[String, Unit] = { noteJson =>
      IdbWire.decodeCommitNotification(noteJson).foreach(listener)
    }
    val reply = RawIndexedDbBridge.subscribe(handle, cb)
    val subHandle = reply.handle.getOrElse(
      throw new IllegalStateException(s"Failed to subscribe to IndexedDB store: ${reply.json}")
    )
    new IdbSubscription(subHandle)

  def close(): Unit =
    val _ = RawIndexedDbBridge.close(handle)

  def isClosed: Boolean =
    val reply = RawIndexedDbBridge.isClosed(handle)
    JsonValue
      .parse(reply.json)
      .toOption
      .flatMap(_.field("ok"))
      .flatMap(_.asBoolean)
      .getOrElse(false)

  def closeReason: Option[IndexedDbCloseReason] =
    val reply = RawIndexedDbBridge.closeReason(handle)
    JsonValue.parse(reply.json).toOption.flatMap(_.field("ok")).flatMap {
      case JsonValue.Null => None
      case other => IdbWire.decodeCloseReason(other)
    }

  def isBroadcastAvailable: Boolean =
    val reply = RawIndexedDbBridge.isBroadcastAvailable(handle)
    JsonValue
      .parse(reply.json)
      .toOption
      .flatMap(_.field("ok"))
      .flatMap(_.asBoolean)
      .getOrElse(false)

object IndexedDbStore:
  def open(
      config: IndexedDbConfig,
      env: IdbEnvironment = IdbEnvironment.global
  )(using ExecutionContext): Future[Either[IndexedDbOpenError, IndexedDbStore]] =
    if RawIndexedDbBridge.wireVersion != WireCodec.WireVersion then
      Future.successful(
        Left(
          IndexedDbOpenError.StorageError(
            s"IndexedDB bridge wireVersion mismatch: expected ${WireCodec.WireVersion}, got ${RawIndexedDbBridge.wireVersion}"
          )
        )
      )
    else
      val (clockMode, initialMillis) = config.clock match
        case Clock.SystemClock => ("system", "0")
        case Clock.FixedClock(ts) => ("fixed", ts.epochMillis.toString)
        case _: Clock.CustomClock => ("custom", "0")
      val fields = ArrayBuffer[(String, JsonValue)](
        "database" -> JsonValue.Str(config.database.asString),
        "clockMode" -> JsonValue.Str(clockMode),
        "initialMillis" -> JsonValue.Str(initialMillis),
        "schemaVersion" -> WireCodec.encodeInt64(config.schemaVersion.toLong),
        "durability" -> IdbWire.encodeDurability(config.durability),
        "projectionStores" -> JsonValue.Arr(
          config.projectionStores.map(s => JsonValue.Str(s.name.asString))
        )
      )
      config.broadcastChannel.foreach(bc =>
        fields += ("broadcastChannel" -> JsonValue.Str(bc.asString))
      )
      RawIndexedDbBridge
        .open(JsonValue.stringify(JsonValue.Obj(fields.toVector)), env.rawSpec)
        .toFuture
        .map { reply =>
          JsonValue.parse(reply.json) match
            case Left(err) =>
              Left(IndexedDbOpenError.StorageError(s"invalid IndexedDB open JSON: $err"))
            case Right(doc) =>
              (doc.field("ok"), reply.handle.toOption) match
                case (Some(_), Some(h)) =>
                  Right(new IndexedDbStore(h, config, new ClockWriteCoordinator(config.clock)))
                case _ =>
                  Left(
                    doc
                      .field("err")
                      .map(IdbWire.decodeOpenError)
                      .getOrElse(IndexedDbOpenError.StorageError(reply.json))
                  )
        }
