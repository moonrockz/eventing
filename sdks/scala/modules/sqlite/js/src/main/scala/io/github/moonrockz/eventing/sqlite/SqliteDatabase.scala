package io.github.moonrockz.eventing.sqlite

import io.github.moonrockz.eventing.*

import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}
import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport
import scala.scalajs.js.typedarray.Uint8Array

@js.native
private trait RawSqliteReply extends js.Object:
  val wireVersion: Int = js.native
  val json: String = js.native
  val blobs: js.Array[Uint8Array] = js.native
  val handle: js.UndefOr[js.Any] = js.native

@js.native
@JSImport("@moonrockz/eventing-sqlite/bridge", "sqliteBridge")
private object RawSqliteBridge extends js.Object:
  val wireVersion: Int = js.native
  def open(configJson: String): js.Promise[RawSqliteReply] = js.native
  def setClock(handle: js.Any, millisStr: String): RawSqliteReply = js.native
  def eventStore(handle: js.Any): RawSqliteReply = js.native
  def withInlineProjection(
      handle: js.Any,
      projectionCb: js.Function3[js.Any, String, js.Array[Uint8Array], js.Any]
  ): RawSqliteReply = js.native
  def txExecute(
      txHandle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): RawSqliteReply = js.native
  def txQuery(
      txHandle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): RawSqliteReply = js.native
  def txQueryOne(
      txHandle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): RawSqliteReply = js.native
  def append(
      handle: js.Any,
      requestJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawSqliteReply] = js.native
  def readStream(handle: js.Any, requestJson: String): js.Promise[RawSqliteReply] = js.native
  def readAll(handle: js.Any, requestJson: String): js.Promise[RawSqliteReply] = js.native
  def streamVersion(handle: js.Any, streamId: String): js.Promise[RawSqliteReply] = js.native
  def checkpointLoad(handle: js.Any, projectionName: String): js.Promise[RawSqliteReply] = js.native
  def checkpointSave(
      handle: js.Any,
      projectionName: String,
      positionStr: String
  ): js.Promise[RawSqliteReply] = js.native
  def snapshotLoad(handle: js.Any, streamId: String): js.Promise[RawSqliteReply] = js.native
  def snapshotSave(
      handle: js.Any,
      snapshotJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawSqliteReply] = js.native
  def execute(
      handle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawSqliteReply] = js.native
  def query(
      handle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawSqliteReply] = js.native
  def queryOne(
      handle: js.Any,
      sql: String,
      paramsJson: String,
      blobs: js.Array[Uint8Array]
  ): js.Promise[RawSqliteReply] = js.native
  def close(handle: js.Any): js.Promise[RawSqliteReply] = js.native
  def isClosed(handle: js.Any): RawSqliteReply = js.native

@js.native
@JSImport("node:module", "createRequire")
private object NodeCreateRequire extends js.Object:
  def apply(filename: String): js.Dynamic = js.native

@js.native
@JSImport("node:fs", JSImport.Namespace)
private object NodeFs extends js.Object:
  def existsSync(path: String): Boolean = js.native

@js.native
@JSImport("node:path", JSImport.Namespace)
private object NodePath extends js.Object:
  def dirname(p: String): String = js.native
  def join(paths: String*): String = js.native

private final class JsRuntimeState(var inInlineProjection: Boolean = false)

private object SqliteJsCodec:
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
      reply: RawSqliteReply,
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A]
  ): Either[EventStoreError, A] =
    val blobs = blobsFromJs(reply.blobs)
    JsonValue.parse(reply.json) match
      case Left(err) => Left(EventStoreError.StorageError(s"invalid SQLite bridge JSON: $err"))
      case Right(doc) =>
        WireCodec.decodeEnvelope(doc, decodeOk(_, blobs), WireCodec.decodeEventStoreError) match
          case Left(werr) => Left(EventStoreError.StorageError(werr.reason))
          case Right(WireReply.Ok(a)) => Right(a)
          case Right(WireReply.Err(e)) => Left(e)
          case Right(WireReply.BridgeFailure(b)) => Left(EventStoreError.StorageError(b.reason))

  def resolveSqliteWasmDistDir(): Option[String] =
    def tryFrom(basePath: String): Option[String] =
      try
        val req = NodeCreateRequire(basePath)
        val pkgJsonPath = req.resolve("@sqlite.org/sqlite-wasm/package.json").asInstanceOf[String]
        val pkgDir = NodePath.dirname(pkgJsonPath)
        val distDir = NodePath.join(pkgDir, "dist")
        if NodeFs.existsSync(NodePath.join(distDir, "node.mjs")) then Some(distDir)
        else if NodeFs.existsSync(NodePath.join(pkgDir, "node.mjs")) then Some(pkgDir)
        else None
      catch case _: Throwable => None

    val proc = js.Dynamic.global.process
    val cwd = proc.cwd().asInstanceOf[String]
    val fromMeta =
      try
        val url = js.eval("import.meta.url").asInstanceOf[String]
        tryFrom(url)
      catch case _: Throwable => None
    fromMeta.orElse(tryFrom(NodePath.join(cwd, "package.json")))

private final class JsSqliteTransaction(
    private val txHandle: js.Any,
    private val isActive: () => Boolean
) extends SqliteTransaction:
  override def execute(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Long] =
    if !isActive() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      val reply =
        RawSqliteBridge.txExecute(txHandle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
      SqliteJsCodec.parseReply(reply, (j, _) => WireCodec.decodeInt64(j))

  override def query(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Vector[SqliteRow]] =
    if !isActive() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      val reply = RawSqliteBridge.txQuery(txHandle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
      SqliteJsCodec.parseReply(
        reply,
        (j, outBlobs) =>
          j.asArray
            .toRight(WireCodecError("expected row array"))
            .flatMap(arr => WireCodec.sequenceEither(arr.map(SqliteWire.decodeRow(_, outBlobs))))
      )

  override def queryOne(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Option[SqliteRow]] =
    if !isActive() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      val reply =
        RawSqliteBridge.txQueryOne(txHandle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
      SqliteJsCodec.parseReply(
        reply,
        (j, outBlobs) =>
          j match
            case JsonValue.Null => Right(None)
            case other => SqliteWire.decodeRow(other, outBlobs).map(Some(_))
      )

final class SqliteEventStore private[sqlite] (
    private val dbHandle: js.Any,
    private val storeHandle: js.Any,
    private val clockCoordinator: ClockWriteCoordinator,
    private val runtimeState: JsRuntimeState
) extends EventStore:
  def withInlineProjection(projection: SqliteInlineProjection): SqliteEventStore =
    val cb: js.Function3[js.Any, String, js.Array[Uint8Array], js.Any] = {
      (txHandle, eventsJson, jsBlobs) =>
        var active = true
        val tx = new JsSqliteTransaction(txHandle, () => active)
        val blobs = SqliteJsCodec.blobsFromJs(jsBlobs)
        val events = JsonValue
          .parse(eventsJson)
          .toOption
          .flatMap(_.asArray)
          .flatMap(arr =>
            WireCodec.sequenceEither(arr.map(WireCodec.decodeStoredEvent(_, blobs))).toOption
          )
          .getOrElse(Vector.empty)
        val prev = runtimeState.inInlineProjection
        runtimeState.inInlineProjection = true
        try
          val res =
            try projection(tx, events)
            catch
              case err: Throwable =>
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                Left(EventStoreError.StorageError(s"SQLite inline projection threw: $msg"))
          res match
            case Right(()) =>
              js.Dynamic.literal(json = JsonValue.stringify(WireCodec.unitOk))
            case Left(err) =>
              js.Dynamic.literal(
                json =
                  JsonValue.stringify(JsonValue.obj("err" -> WireCodec.encodeEventStoreError(err)))
              )
        finally
          active = false
          runtimeState.inInlineProjection = prev
    }
    val reply = RawSqliteBridge.withInlineProjection(storeHandle, cb)
    val nextStore = reply.handle.getOrElse(
      throw new IllegalStateException(s"Failed to register SQLite inline projection: ${reply.json}")
    )
    new SqliteEventStore(dbHandle, nextStore, clockCoordinator, runtimeState)

  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      clockCoordinator.runSerialized { tsOpt =>
        val setClockErr = tsOpt.flatMap { ts =>
          val r = RawSqliteBridge.setClock(dbHandle, ts.epochMillis.toString)
          SqliteJsCodec.parseReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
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
            RawSqliteBridge
              .append(
                storeHandle,
                JsonValue.stringify(JsonValue.Obj(fields.toVector)),
                SqliteJsCodec.blobsToJs(blobs)
              )
              .toFuture
              .map(SqliteJsCodec.parseReply(_, WireCodec.decodeAppendResult))
      }

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val req = JsonValue.obj(
        "streamId" -> JsonValue.Str(streamId.asString),
        "options" -> WireCodec.encodeReadStreamOptions(options)
      )
      RawSqliteBridge
        .readStream(storeHandle, JsonValue.stringify(req))
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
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
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      RawSqliteBridge
        .readAll(storeHandle, JsonValue.stringify(WireCodec.encodeReadAllOptions(options)))
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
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
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      RawSqliteBridge
        .streamVersion(storeHandle, streamId.asString)
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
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

final class SqliteCheckpointStore private[sqlite] (
    private val dbHandle: js.Any,
    private val clockCoordinator: ClockWriteCoordinator,
    private val runtimeState: JsRuntimeState
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      RawSqliteBridge
        .checkpointLoad(dbHandle, projectionName.asString)
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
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
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      clockCoordinator.runSerialized { tsOpt =>
        val setClockErr = tsOpt.flatMap { ts =>
          val r = RawSqliteBridge.setClock(dbHandle, ts.epochMillis.toString)
          SqliteJsCodec.parseReply(r, (j, _) => WireCodec.decodeUnitOk(j)).left.toOption
        }
        setClockErr match
          case Some(err) => Future.successful(Left(err))
          case None =>
            RawSqliteBridge
              .checkpointSave(dbHandle, projectionName.asString, position.toLong.toString)
              .toFuture
              .map(SqliteJsCodec.parseReply(_, (j, _) => WireCodec.decodeUnitOk(j)))
      }

final class SqliteSnapshotStore private[sqlite] (
    private val dbHandle: js.Any,
    private val runtimeState: JsRuntimeState
) extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      RawSqliteBridge
        .snapshotLoad(dbHandle, streamId.asString)
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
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
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val encoded = WireCodec.encodeSnapshot(snapshot, blobs)
      RawSqliteBridge
        .snapshotSave(dbHandle, JsonValue.stringify(encoded), SqliteJsCodec.blobsToJs(blobs))
        .toFuture
        .map(SqliteJsCodec.parseReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class SqliteDatabase private (
    private val handle: js.Any,
    val config: SqliteConfig,
    private val clockCoordinator: ClockWriteCoordinator,
    private val runtimeState: JsRuntimeState
):
  def eventStore: SqliteEventStore =
    val reply = RawSqliteBridge.eventStore(handle)
    val storeHandle = reply.handle.getOrElse(
      throw new IllegalStateException(s"Failed to obtain SqliteEventStore handle: ${reply.json}")
    )
    new SqliteEventStore(handle, storeHandle, clockCoordinator, runtimeState)

  def checkpointStore: SqliteCheckpointStore =
    new SqliteCheckpointStore(handle, clockCoordinator, runtimeState)

  def snapshotStore: SqliteSnapshotStore =
    new SqliteSnapshotStore(handle, runtimeState)

  def execute(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  )(using ExecutionContext): Future[Either[EventStoreError, Long]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      RawSqliteBridge
        .execute(handle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
        .toFuture
        .map(SqliteJsCodec.parseReply(_, (j, _) => WireCodec.decodeInt64(j)))

  def query(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[SqliteRow]]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      RawSqliteBridge
        .query(handle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
            _,
            (j, outBlobs) =>
              j.asArray
                .toRight(WireCodecError("expected row array"))
                .flatMap(arr =>
                  WireCodec.sequenceEither(arr.map(SqliteWire.decodeRow(_, outBlobs)))
                )
          )
        }

  def queryOne(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  )(using ExecutionContext): Future[Either[EventStoreError, Option[SqliteRow]]] =
    if runtimeState.inInlineProjection then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val paramsJson =
        JsonValue.stringify(JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
      RawSqliteBridge
        .queryOne(handle, sql, paramsJson, SqliteJsCodec.blobsToJs(blobs))
        .toFuture
        .map {
          SqliteJsCodec.parseReply(
            _,
            (j, outBlobs) =>
              j match
                case JsonValue.Null => Right(None)
                case other => SqliteWire.decodeRow(other, outBlobs).map(Some(_))
          )
        }

  def isClosed: Boolean =
    val reply = RawSqliteBridge.isClosed(handle)
    JsonValue
      .parse(reply.json)
      .toOption
      .flatMap(_.field("ok"))
      .flatMap(_.asBoolean)
      .getOrElse(false)

  def close()(using ExecutionContext): Future[Unit] =
    RawSqliteBridge.close(handle).toFuture.map(_ => ())

object SqliteDatabase:
  def open(config: SqliteConfig)(using
      ExecutionContext
  ): Future[Either[SqliteOpenError, SqliteDatabase]] =
    openWithResolver(config, () => SqliteJsCodec.resolveSqliteWasmDistDir())

  private[sqlite] def openWithResolver(
      config: SqliteConfig,
      resolveDistDir: () => Option[String]
  )(using ExecutionContext): Future[Either[SqliteOpenError, SqliteDatabase]] =
    if RawSqliteBridge.wireVersion != WireCodec.WireVersion then
      Future.successful(
        Left(
          SqliteOpenError.DriverError(
            s"SQLite bridge wireVersion mismatch: expected ${WireCodec.WireVersion}, got ${RawSqliteBridge.wireVersion}"
          )
        )
      )
    else
      val env = js.Dynamic.global.process.env.asInstanceOf[js.Dictionary[String]]
      val envErr: Option[SqliteOpenError] = config.storage match
        case SqliteStorage.Memory =>
          val cur = env.get("MOONSQLITE_ENGINE").filter(_.nonEmpty)
          if cur.isDefined then None
          else
            resolveDistDir() match
              case Some(distDir) =>
                env("MOONSQLITE_ENGINE") = distDir
                None
              case None =>
                Some(
                  SqliteOpenError.DriverError(
                    "Could not resolve peer dependency @sqlite.org/sqlite-wasm. Install @sqlite.org/sqlite-wasm@3.54.1-build1 or set MOONSQLITE_ENGINE."
                  )
                )
        case _: SqliteStorage.File => None

      envErr match
        case Some(err) => Future.successful(Left(err))
        case None =>
          RawSqliteBridge
            .open(JsonValue.stringify(SqliteWire.encodeOpenConfig(config)))
            .toFuture
            .map { reply =>
              JsonValue.parse(reply.json) match
                case Left(err) =>
                  Left(SqliteOpenError.DriverError(s"invalid SQLite open JSON: $err"))
                case Right(doc) =>
                  (doc.field("ok"), reply.handle.toOption) match
                    case (Some(_), Some(h)) =>
                      Right(
                        new SqliteDatabase(
                          h,
                          config,
                          new ClockWriteCoordinator(config.clock),
                          new JsRuntimeState()
                        )
                      )
                    case _ =>
                      Left(
                        doc
                          .field("err")
                          .map(SqliteWire.decodeOpenError)
                          .getOrElse(SqliteOpenError.DriverError(reply.json))
                      )
            }
