package io.github.moonrockz.eventing.sqlite

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*

import java.util.concurrent.atomic.AtomicBoolean
import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{Await, ExecutionContext, Future}
import scala.concurrent.duration.*

private object ActiveSqliteInlineHandles:
  private val tl: ThreadLocal[Set[Long]] =
    ThreadLocal.withInitial(() => Set.empty[Long])

  def isActiveOnCurrentThread(dbHandleId: Long): Boolean =
    tl.get().contains(dbHandleId)

  def withActive[A](dbHandleId: Long)(body: => A): A =
    val prev = tl.get()
    tl.set(prev + dbHandleId)
    try body
    finally tl.set(prev)

private object SqliteNativeCodec:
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

  def encodeSqlRequest(sql: String, params: Vector[SqliteValue]): (String, Vector[IArray[Byte]]) =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val fields = ArrayBuffer[(String, JsonValue)]("sql" -> JsonValue.Str(sql))
    if params.nonEmpty then
      fields += ("params" -> JsonValue.Arr(params.map(SqliteWire.encodeValue(_, blobs))))
    (JsonValue.stringify(JsonValue.Obj(fields.toVector)), blobs.toVector)

private final class NativeSqliteTransaction(
    private val session: NativeBridgeSession,
    private val txId: Long,
    private val active: AtomicBoolean,
    private val opTimeout: FiniteDuration
) extends SqliteTransaction:
  override def execute(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Long] =
    if !active.get() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      try
        val res = Await.result(
          session.request(NativeOpCodes.OpSqliteTxExecute, txId, reqJson, blobs),
          opTimeout
        )
        SqliteNativeCodec.parseStoreReply(res, (j, _) => WireCodec.decodeInt64(j))
      catch
        case err: Throwable =>
          val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
          Left(EventStoreError.StorageError(s"SQLite tx.execute failed: $msg"))

  override def query(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Vector[SqliteRow]] =
    if !active.get() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      try
        val res = Await.result(
          session.request(NativeOpCodes.OpSqliteTxQuery, txId, reqJson, blobs),
          opTimeout
        )
        SqliteNativeCodec.parseStoreReply(
          res,
          (j, outBlobs) =>
            j.asArray
              .toRight(WireCodecError("expected row array"))
              .flatMap(arr => WireCodec.sequenceEither(arr.map(SqliteWire.decodeRow(_, outBlobs))))
        )
      catch
        case err: Throwable =>
          val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
          Left(EventStoreError.StorageError(s"SQLite tx.query failed: $msg"))

  override def queryOne(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Option[SqliteRow]] =
    if !active.get() then Left(EventStoreError.StorageError(SqliteWire.InactiveTxReason))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      try
        val res = Await.result(
          session.request(NativeOpCodes.OpSqliteTxQueryOne, txId, reqJson, blobs),
          opTimeout
        )
        SqliteNativeCodec.parseStoreReply(
          res,
          (j, outBlobs) =>
            j match
              case JsonValue.Null => Right(None)
              case other => SqliteWire.decodeRow(other, outBlobs).map(Some(_))
        )
      catch
        case err: Throwable =>
          val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
          Left(EventStoreError.StorageError(s"SQLite tx.queryOne failed: $msg"))

final class SqliteEventStore private[sqlite] (
    private val owner: NativeHandleOwner,
    private val clockCoordinator: ClockWriteCoordinator,
    private val callbackTimeoutMillis: Option[Int],
    private val projections: Vector[SqliteInlineProjection]
) extends EventStore:
  def withInlineProjection(projection: SqliteInlineProjection): SqliteEventStore =
    new SqliteEventStore(owner, clockCoordinator, callbackTimeoutMillis, projections :+ projection)

  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      clockCoordinator.runSerialized { tsOpt =>
        val blobs = ArrayBuffer.empty[IArray[Byte]]
        val fields = ArrayBuffer[(String, JsonValue)](
          "streamId" -> JsonValue.Str(streamId.asString),
          "expectedVersion" -> WireCodec.encodeExpectedVersion(expectedVersion),
          "events" -> JsonValue.Arr(events.map(WireCodec.encodeProposedEvent(_, blobs)))
        )
        streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        if projections.nonEmpty then
          fields += ("inlineProjectionCount" -> JsonValue.fromInt(projections.length))
        callbackTimeoutMillis.foreach(ms =>
          fields += ("callbackTimeoutMs" -> JsonValue.fromInt(ms))
        )

        val reqJson = JsonValue.stringify(JsonValue.Obj(fields.toVector))
        val opTimeout =
          callbackTimeoutMillis.map(ms => (ms.toLong + 5000L).millis).getOrElse(35.seconds)

        val projHandler: Option[ProjectionInvoke => Unit] =
          if projections.isEmpty then None
          else
            Some { (invoke: ProjectionInvoke) =>
              val active = new AtomicBoolean(true)
              val tx = new NativeSqliteTransaction(owner.session, invoke.txId, active, opTimeout)
              val outcome: Either[EventStoreError, Unit] =
                JsonValue.parse(invoke.json) match
                  case Left(parseErr) =>
                    Left(
                      EventStoreError.StorageError(
                        s"invalid SQLite projection invoke JSON: $parseErr"
                      )
                    )
                  case Right(doc) =>
                    val idxOpt = doc.field("projectionIndex").flatMap(_.asInt)
                    val evsRes = doc
                      .field("events")
                      .flatMap(_.asArray)
                      .toRight(WireCodecError("missing events array in SQLite projection invoke"))
                      .flatMap(arr =>
                        WireCodec.sequenceEither(
                          arr.map(WireCodec.decodeStoredEvent(_, invoke.blobs))
                        )
                      )
                    (idxOpt, evsRes) match
                      case (Some(idx), Right(storedEvents))
                          if idx >= 0 && idx < projections.length =>
                        ActiveSqliteInlineHandles.withActive(owner.handleId) {
                          try projections(idx)(tx, storedEvents)
                          catch
                            case err: Throwable =>
                              val msg = Option(err.getMessage)
                                .filter(_.nonEmpty)
                                .getOrElse(err.getClass.getName)
                              Left(
                                EventStoreError.StorageError(
                                  s"SQLite inline projection threw: $msg"
                                )
                              )
                        }
                      case (idx, Left(werr)) =>
                        Left(
                          EventStoreError.StorageError(
                            s"invalid SQLite projection events (index=$idx): ${werr.reason}"
                          )
                        )
                      case (idx, _) =>
                        Left(
                          EventStoreError.StorageError(
                            s"SQLite inline projection index out of range: $idx"
                          )
                        )

              active.set(false)
              val completeJson = outcome match
                case Right(()) => JsonValue.stringify(WireCodec.unitOk)
                case Left(err) =>
                  JsonValue.stringify(JsonValue.obj("err" -> WireCodec.encodeEventStoreError(err)))
              try
                val _ = Await.result(
                  owner.session.request(
                    NativeOpCodes.OpSqliteProjComplete,
                    invoke.txId,
                    completeJson
                  ),
                  opTimeout
                )
              catch case _: Throwable => ()
            }

        owner.session
          .requestWithProjectionHandler(
            NativeOpCodes.OpSqliteAppend,
            owner.handleId,
            reqJson,
            blobs.toVector,
            projHandler
          )
          .map(SqliteNativeCodec.parseStoreReply(_, WireCodec.decodeAppendResult))
      }

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val req = JsonValue.obj(
        "streamId" -> JsonValue.Str(streamId.asString),
        "options" -> WireCodec.encodeReadStreamOptions(options)
      )
      owner.session
        .request(NativeOpCodes.OpSqliteReadStream, owner.handleId, JsonValue.stringify(req))
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      owner.session
        .request(
          NativeOpCodes.OpSqliteReadAll,
          owner.handleId,
          JsonValue.stringify(WireCodec.encodeReadAllOptions(options))
        )
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
      owner.session
        .request(NativeOpCodes.OpSqliteStreamVersion, owner.handleId, JsonValue.stringify(req))
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    private val owner: NativeHandleOwner,
    private val clockCoordinator: ClockWriteCoordinator
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val req = JsonValue.obj("projectionName" -> JsonValue.Str(projectionName.asString))
      owner.session
        .request(NativeOpCodes.OpSqliteCheckpointLoad, owner.handleId, JsonValue.stringify(req))
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      clockCoordinator.runSerialized { tsOpt =>
        val fields = ArrayBuffer[(String, JsonValue)](
          "projectionName" -> JsonValue.Str(projectionName.asString),
          "globalPosition" -> WireCodec.encodeInt64(position.toLong)
        )
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        owner.session
          .request(
            NativeOpCodes.OpSqliteCheckpointSave,
            owner.handleId,
            JsonValue.stringify(JsonValue.Obj(fields.toVector))
          )
          .map(SqliteNativeCodec.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))
      }

final class SqliteSnapshotStore private[sqlite] (
    private val owner: NativeHandleOwner
) extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
      owner.session
        .request(NativeOpCodes.OpSqliteSnapshotLoad, owner.handleId, JsonValue.stringify(req))
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val blobs = ArrayBuffer.empty[IArray[Byte]]
      val encoded = WireCodec.encodeSnapshot(snapshot, blobs)
      owner.session
        .request(
          NativeOpCodes.OpSqliteSnapshotSave,
          owner.handleId,
          JsonValue.stringify(encoded),
          blobs.toVector
        )
        .map(SqliteNativeCodec.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class SqliteDatabase private (
    private val owner: NativeHandleOwner,
    val config: SqliteConfig,
    private val clockCoordinator: ClockWriteCoordinator
):
  def eventStore: SqliteEventStore =
    new SqliteEventStore(owner, clockCoordinator, config.callbackTimeoutMillis, Vector.empty)

  val checkpointStore: SqliteCheckpointStore =
    new SqliteCheckpointStore(owner, clockCoordinator)

  val snapshotStore: SqliteSnapshotStore =
    new SqliteSnapshotStore(owner)

  def execute(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  )(using ExecutionContext): Future[Either[EventStoreError, Long]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      owner.session
        .request(NativeOpCodes.OpSqliteExecute, owner.handleId, reqJson, blobs)
        .map(SqliteNativeCodec.parseStoreReply(_, (j, _) => WireCodec.decodeInt64(j)))

  def query(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[SqliteRow]]] =
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      owner.session
        .request(NativeOpCodes.OpSqliteQuery, owner.handleId, reqJson, blobs)
        .map {
          SqliteNativeCodec.parseStoreReply(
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
    if ActiveSqliteInlineHandles.isActiveOnCurrentThread(owner.handleId) then
      Future.successful(Left(EventStoreError.StorageError(SqliteWire.ReentrantReason)))
    else
      val (reqJson, blobs) = SqliteNativeCodec.encodeSqlRequest(sql, params)
      owner.session
        .request(NativeOpCodes.OpSqliteQueryOne, owner.handleId, reqJson, blobs)
        .map {
          SqliteNativeCodec.parseStoreReply(
            _,
            (j, outBlobs) =>
              j match
                case JsonValue.Null => Right(None)
                case other => SqliteWire.decodeRow(other, outBlobs).map(Some(_))
          )
        }

  def isClosed: Boolean =
    if owner.isMarkedClosed then true
    else
      try
        val res = Await.result(
          owner.session.request(NativeOpCodes.OpSqliteIsClosed, owner.handleId, "{}"),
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
      owner.session.request(NativeOpCodes.OpSqliteClose, owner.handleId, "{}").map(_ => ())
    else Future.unit

object SqliteDatabase:
  def open(config: SqliteConfig)(using
      ExecutionContext
  ): Future[Either[SqliteOpenError, SqliteDatabase]] =
    NativeRuntime.shared match
      case Left(err) => Future.successful(Left(SqliteOpenError.DriverError(err.message)))
      case Right(session) => openWithSession(session, config)

  private[sqlite] def openWithSession(session: NativeBridgeSession, config: SqliteConfig)(using
      ExecutionContext
  ): Future[Either[SqliteOpenError, SqliteDatabase]] =
    session
      .request(
        NativeOpCodes.OpSqliteOpen,
        0L,
        JsonValue.stringify(SqliteWire.encodeOpenConfig(config))
      )
      .map {
        case Left(err) => Left(SqliteOpenError.DriverError(err.message))
        case Right(reply) =>
          JsonValue.parse(reply.json) match
            case Left(e) => Left(SqliteOpenError.DriverError(s"invalid SQLite open JSON: $e"))
            case Right(doc) =>
              doc
                .field("ok")
                .flatMap(_.field("handleId"))
                .flatMap(_.asString)
                .flatMap(_.toLongOption) match
                case Some(hid) =>
                  Right(
                    new SqliteDatabase(
                      session.ownHandle(hid),
                      config,
                      new ClockWriteCoordinator(config.clock)
                    )
                  )
                case None =>
                  doc.field("err") match
                    case Some(errJson) => Left(SqliteWire.decodeOpenError(errJson))
                    case None => Left(SqliteOpenError.DriverError(reply.json))
      }
