package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*

import java.util.concurrent.atomic.AtomicBoolean
import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{Await, ExecutionContext, Future}
import scala.concurrent.duration.*

final case class PgPoolStats(
    maxSize: Int,
    openCount: Int,
    idleCount: Int,
    inUseCount: Int,
    isClosed: Boolean
) derives CanEqual

final class PgPool private (
    private[postgres] val owner: NativeHandleOwner,
    val connection: PgConnectionConfig,
    val poolConfig: PoolConfig
):
  def stats()(using ExecutionContext): Future[Either[EventStoreError, PgPoolStats]] =
    owner.session.request(NativeOpCodes.OpPgPoolStats, owner.handleId, "{}").map {
      PgWireJson.parseStoreReply(
        _,
        (j, _) =>
          for
            maxS <- j.field("maxSize").flatMap(_.asInt).toRight(WireCodecError("missing maxSize"))
            openC <- j
              .field("openCount")
              .flatMap(_.asInt)
              .toRight(WireCodecError("missing openCount"))
            idleC <- j
              .field("idleCount")
              .flatMap(_.asInt)
              .toRight(WireCodecError("missing idleCount"))
            inUse <- j
              .field("inUseCount")
              .flatMap(_.asInt)
              .toRight(WireCodecError("missing inUseCount"))
            closed <- j
              .field("isClosed")
              .flatMap(_.asBoolean)
              .toRight(WireCodecError("missing isClosed"))
          yield PgPoolStats(maxS, openC, idleC, inUse, closed)
      )
    }

  def execute(query: PgQuery)(using
      ExecutionContext
  ): Future[Either[EventStoreError, PgExecResult]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val req = PgWireJson.encodePgQuery(query, blobs)
    owner.session
      .request(
        NativeOpCodes.OpPgPoolExecute,
        owner.handleId,
        JsonValue.stringify(req),
        blobs.toVector
      )
      .map(PgWireJson.parseStoreReply(_, (j, _) => PgWireJson.decodeExecResult(j)))

  def query(q: PgQuery)(using ExecutionContext): Future[Either[EventStoreError, Vector[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    val req = PgWireJson.encodePgQuery(q, blobs)
    owner.session
      .request(
        NativeOpCodes.OpPgPoolQuery,
        owner.handleId,
        JsonValue.stringify(req),
        blobs.toVector
      )
      .map {
        PgWireJson.parseStoreReply(
          _,
          (j, outBlobs) =>
            j.asArray
              .toRight(WireCodecError("expected row array"))
              .flatMap(arr => WireCodec.sequenceEither(arr.map(PgWireCodec.decodeRow(_, outBlobs))))
        )
      }

  def close()(using ExecutionContext): Future[Unit] =
    if owner.markClosed() then
      owner.session.request(NativeOpCodes.OpPgPoolClose, owner.handleId, "{}").map(_ => ())
    else Future.unit

object PgPool:
  def open(
      connection: PgConnectionConfig,
      poolConfig: PoolConfig = PoolConfig.default
  )(using ExecutionContext): Future[Either[EventStoreError, PgPool]] =
    NativeRuntime.shared match
      case Left(err) => Future.successful(Left(EventStoreError.StorageError(err.message)))
      case Right(session) => openWithSession(session, connection, poolConfig)

  private[postgres] def openWithSession(
      session: NativeBridgeSession,
      connection: PgConnectionConfig,
      poolConfig: PoolConfig
  )(using ExecutionContext): Future[Either[EventStoreError, PgPool]] =
    val req = JsonValue.obj(
      "connection" -> PgWireJson.encodeConnectionConfig(connection),
      "pool" -> PgWireJson.encodePoolConfig(poolConfig)
    )
    session.request(NativeOpCodes.OpPgPoolOpen, 0L, JsonValue.stringify(req)).map {
      PgWireJson
        .parseStoreReply(
          _,
          (j, _) =>
            j.field("handleId")
              .flatMap(_.asString)
              .flatMap(_.toLongOption)
              .toRight(WireCodecError("missing PgPool handleId"))
        )
        .map(hid => new PgPool(session.ownHandle(hid), connection, poolConfig))
    }

object PgSchemaBootstrap:
  def ensureSchema(pool: PgPool, config: PgStoreConfig)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Unit]] =
    pool.owner.session
      .request(
        NativeOpCodes.OpPgEnsureSchema,
        pool.owner.handleId,
        JsonValue.stringify(PgWireJson.encodeStoreConfig(config))
      )
      .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

  def ensureLayout(
      pool: PgPool,
      schema: PgSchemaName = PgSchemaName.publicSchema,
      tablePrefix: TablePrefix = TablePrefix.defaultPrefix
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    val req = JsonValue.obj(
      "schema" -> JsonValue.Str(schema.asString),
      "tablePrefix" -> JsonValue.Str(tablePrefix.asString)
    )
    pool.owner.session
      .request(NativeOpCodes.OpPgEnsureLayout, pool.owner.handleId, JsonValue.stringify(req))
      .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class PgTx private[postgres] (
    private val session: NativeBridgeSession,
    private val txId: Long,
    private val active: AtomicBoolean,
    private val clock: Clock
):
  private val inactiveErr: EventStoreError =
    EventStoreError.StorageError("PostgreSQL transaction handle is no longer active")

  private def runStatement[A](
      op: Int,
      stmtJson: JsonValue,
      blobs: Vector[IArray[Byte]],
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A]
  )(using ExecutionContext): Future[Either[EventStoreError, A]] =
    if !active.get() then Future.successful(Left(inactiveErr))
    else
      session
        .request(op, txId, JsonValue.stringify(stmtJson), blobs)
        .map(PgWireJson.parseStoreReply(_, decodeOk))

  def execute(query: PgQuery)(using
      ExecutionContext
  ): Future[Either[EventStoreError, PgExecResult]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxExecute,
      PgWireJson.encodeStatementQuery(query, blobs),
      blobs.toVector,
      (j, _) => PgWireJson.decodeExecResult(j)
    )

  def executeSql(sql: RawSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, PgExecResult]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxExecute,
      PgWireJson.encodeStatementRawSql(sql, params, blobs),
      blobs.toVector,
      (j, _) => PgWireJson.decodeExecResult(j)
    )

  def executePrepared(sql: PgSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, PgExecResult]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxExecute,
      PgWireJson.encodeStatementPrepared(sql, params, blobs),
      blobs.toVector,
      (j, _) => PgWireJson.decodeExecResult(j)
    )

  def query(q: PgQuery)(using ExecutionContext): Future[Either[EventStoreError, Vector[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQuery,
      PgWireJson.encodeStatementQuery(q, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j.asArray
          .toRight(WireCodecError("expected row array"))
          .flatMap(arr => WireCodec.sequenceEither(arr.map(PgWireCodec.decodeRow(_, outBlobs))))
    )

  def querySql(sql: RawSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Vector[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQuery,
      PgWireJson.encodeStatementRawSql(sql, params, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j.asArray
          .toRight(WireCodecError("expected row array"))
          .flatMap(arr => WireCodec.sequenceEither(arr.map(PgWireCodec.decodeRow(_, outBlobs))))
    )

  def queryPrepared(sql: PgSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Vector[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQuery,
      PgWireJson.encodeStatementPrepared(sql, params, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j.asArray
          .toRight(WireCodecError("expected row array"))
          .flatMap(arr => WireCodec.sequenceEither(arr.map(PgWireCodec.decodeRow(_, outBlobs))))
    )

  def queryOne(q: PgQuery)(using ExecutionContext): Future[Either[EventStoreError, Option[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQueryOne,
      PgWireJson.encodeStatementQuery(q, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j match
          case JsonValue.Null => Right(None)
          case other => PgWireCodec.decodeRow(other, outBlobs).map(Some(_))
    )

  def queryOneSql(sql: RawSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Option[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQueryOne,
      PgWireJson.encodeStatementRawSql(sql, params, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j match
          case JsonValue.Null => Right(None)
          case other => PgWireCodec.decodeRow(other, outBlobs).map(Some(_))
    )

  def queryOnePrepared(sql: PgSql, params: Vector[PgParam] = Vector.empty)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Option[PgRow]]] =
    val blobs = ArrayBuffer.empty[IArray[Byte]]
    runStatement(
      NativeOpCodes.OpPgTxQueryOne,
      PgWireJson.encodeStatementPrepared(sql, params, blobs),
      blobs.toVector,
      (j, outBlobs) =>
        j match
          case JsonValue.Null => Right(None)
          case other => PgWireCodec.decodeRow(other, outBlobs).map(Some(_))
    )

  def appendInTx(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    if !active.get() then Future.successful(Left(inactiveErr))
    else
      PgWireJson.sampleClockForRequest(clock) match
        case Left(err) => Future.successful(Left(err))
        case Right(tsOpt) =>
          val blobs = ArrayBuffer.empty[IArray[Byte]]
          val fields = ArrayBuffer[(String, JsonValue)](
            "streamId" -> JsonValue.Str(streamId.asString),
            "expectedVersion" -> WireCodec.encodeExpectedVersion(expectedVersion),
            "events" -> JsonValue.Arr(events.map(WireCodec.encodeProposedEvent(_, blobs)))
          )
          streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
          tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
          session
            .request(
              NativeOpCodes.OpPgTxAppend,
              txId,
              JsonValue.stringify(JsonValue.Obj(fields.toVector)),
              blobs.toVector
            )
            .map(PgWireJson.parseStoreReply(_, WireCodec.decodeAppendResult))

  def loadCheckpoint(projectionName: ProjectionName)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    if !active.get() then Future.successful(Left(inactiveErr))
    else
      val req = JsonValue.obj("projectionName" -> JsonValue.Str(projectionName.asString))
      session.request(NativeOpCodes.OpPgTxLoadCheckpoint, txId, JsonValue.stringify(req)).map {
        PgWireJson.parseStoreReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    GlobalPosition(n).left.map(e => WireCodecError(e.toString)).map(Some(_))
                  )
        )
      }

  def saveCheckpoint(projectionName: ProjectionName, position: GlobalPosition)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Unit]] =
    if !active.get() then Future.successful(Left(inactiveErr))
    else
      PgWireJson.sampleClockForRequest(clock) match
        case Left(err) => Future.successful(Left(err))
        case Right(tsOpt) =>
          val fields = ArrayBuffer[(String, JsonValue)](
            "projectionName" -> JsonValue.Str(projectionName.asString),
            "globalPosition" -> WireCodec.encodeInt64(position.toLong)
          )
          tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
          session
            .request(
              NativeOpCodes.OpPgTxSaveCheckpoint,
              txId,
              JsonValue.stringify(JsonValue.Obj(fields.toVector))
            )
            .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final case class PgInlineProjection(
    name: ProjectionName,
    apply: (PgTx, Vector[StoredEvent[Payload]]) => ExecutionContext ?=> Future[
      Either[EventStoreError, Unit]
    ]
)

final class PgCheckpointStore private[postgres] (
    private val owner: NativeHandleOwner,
    private val clock: Clock
) extends CheckpointStore:
  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    val req = JsonValue.obj("projectionName" -> JsonValue.Str(projectionName.asString))
    owner.session
      .request(NativeOpCodes.OpPgCheckpointLoad, owner.handleId, JsonValue.stringify(req))
      .map {
        PgWireJson.parseStoreReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    GlobalPosition(n).left.map(e => WireCodecError(e.toString)).map(Some(_))
                  )
        )
      }

  override def save(
      projectionName: ProjectionName,
      position: GlobalPosition
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    PgWireJson.sampleClockForRequest(clock) match
      case Left(err) => Future.successful(Left(err))
      case Right(tsOpt) =>
        val fields = ArrayBuffer[(String, JsonValue)](
          "projectionName" -> JsonValue.Str(projectionName.asString),
          "globalPosition" -> WireCodec.encodeInt64(position.toLong)
        )
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        owner.session
          .request(
            NativeOpCodes.OpPgCheckpointSave,
            owner.handleId,
            JsonValue.stringify(JsonValue.Obj(fields.toVector))
          )
          .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class PgSnapshotStore private[postgres] (
    private val owner: NativeHandleOwner
) extends SnapshotStore:
  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
    owner.session
      .request(NativeOpCodes.OpPgSnapshotLoad, owner.handleId, JsonValue.stringify(req))
      .map {
        PgWireJson.parseStoreReply(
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
        NativeOpCodes.OpPgSnapshotSave,
        owner.handleId,
        JsonValue.stringify(encoded),
        blobs.toVector
      )
      .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

final class PgEventStore private (
    private val owner: NativeHandleOwner,
    val pool: PgPool,
    val config: PgStoreConfig,
    private val projections: Vector[PgInlineProjection]
) extends EventStore:
  val checkpointStore: PgCheckpointStore = new PgCheckpointStore(owner, config.clock)
  val snapshotStore: PgSnapshotStore = new PgSnapshotStore(owner)

  def inlineProjectionNames: Vector[ProjectionName] = projections.map(_.name)

  def withInlineProjection(projection: PgInlineProjection): PgEventStore =
    new PgEventStore(owner, pool, config, projections :+ projection)

  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    PgWireJson.sampleClockForRequest(config.clock) match
      case Left(err) => Future.successful(Left(err))
      case Right(tsOpt) =>
        val blobs = ArrayBuffer.empty[IArray[Byte]]
        val fields = ArrayBuffer[(String, JsonValue)](
          "streamId" -> JsonValue.Str(streamId.asString),
          "expectedVersion" -> WireCodec.encodeExpectedVersion(expectedVersion),
          "events" -> JsonValue.Arr(events.map(WireCodec.encodeProposedEvent(_, blobs)))
        )
        streamType.foreach(st => fields += ("streamType" -> JsonValue.Str(st.asString)))
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        if projections.nonEmpty then
          fields += (
            "inlineProjectionNames" -> JsonValue.Arr(
              projections.map(p => JsonValue.Str(p.name.asString))
            )
          )
        config.callbackTimeout.foreach(t =>
          fields += ("callbackTimeoutMs" -> JsonValue.fromInt(t.millis))
        )
        val ec = summon[ExecutionContext]
        val projHandler: Option[ProjectionInvoke => Unit] =
          if projections.isEmpty then None
          else
            Some { (invoke: ProjectionInvoke) =>
              val active = new AtomicBoolean(true)
              val tx = new PgTx(owner.session, invoke.txId, active, config.clock)
              val fut: Future[Either[EventStoreError, Unit]] =
                JsonValue.parse(invoke.json) match
                  case Left(parseErr) =>
                    Future.successful(
                      Left(EventStoreError.StorageError(s"invalid PG invoke JSON: $parseErr"))
                    )
                  case Right(doc) =>
                    val idxOpt = doc.field("projectionIndex").flatMap(_.asInt)
                    val evsRes = doc
                      .field("events")
                      .flatMap(_.asArray)
                      .toRight(WireCodecError("missing events array in PG projection invoke"))
                      .flatMap(arr =>
                        WireCodec.sequenceEither(
                          arr.map(WireCodec.decodeStoredEvent(_, invoke.blobs))
                        )
                      )
                    (idxOpt, evsRes) match
                      case (Some(idx), Right(storedEvents))
                          if idx >= 0 && idx < projections.length =>
                        try
                          projections(idx)
                            .apply(tx, storedEvents)(using ec)
                            .recover { case err: Throwable =>
                              val msg = Option(err.getMessage)
                                .filter(_.nonEmpty)
                                .getOrElse(err.getClass.getName)
                              Left(
                                EventStoreError.StorageError(s"PG inline projection failed: $msg")
                              )
                            }(using ec)
                        catch
                          case err: Throwable =>
                            val msg = Option(err.getMessage)
                              .filter(_.nonEmpty)
                              .getOrElse(err.getClass.getName)
                            Future.successful(
                              Left(
                                EventStoreError.StorageError(s"PG inline projection threw: $msg")
                              )
                            )
                      case (idx, Left(werr)) =>
                        Future.successful(
                          Left(
                            EventStoreError.StorageError(
                              s"invalid PG projection events (index=$idx): ${werr.reason}"
                            )
                          )
                        )
                      case (idx, _) =>
                        Future.successful(
                          Left(
                            EventStoreError.StorageError(s"PG projection index out of range: $idx")
                          )
                        )

              fut.onComplete { outcomeTry =>
                active.set(false)
                val completeJson = outcomeTry match
                  case scala.util.Success(Right(())) => JsonValue.stringify(WireCodec.unitOk)
                  case scala.util.Success(Left(err)) =>
                    JsonValue.stringify(
                      JsonValue.obj("err" -> WireCodec.encodeEventStoreError(err))
                    )
                  case scala.util.Failure(err) =>
                    val msg =
                      Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                    JsonValue.stringify(
                      JsonValue.obj(
                        "err" -> WireCodec.encodeEventStoreError(
                          EventStoreError.StorageError(s"PG inline projection failed: $msg")
                        )
                      )
                    )
                val _ =
                  owner.session.request(NativeOpCodes.OpPgProjComplete, invoke.txId, completeJson)
              }(using ec)
            }

        owner.session
          .requestWithProjectionHandler(
            NativeOpCodes.OpPgAppend,
            owner.handleId,
            JsonValue.stringify(JsonValue.Obj(fields.toVector)),
            blobs.toVector,
            projHandler
          )
          .map(PgWireJson.parseStoreReply(_, WireCodec.decodeAppendResult))

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    val req = JsonValue.obj(
      "streamId" -> JsonValue.Str(streamId.asString),
      "options" -> WireCodec.encodeReadStreamOptions(options)
    )
    owner.session
      .request(NativeOpCodes.OpPgReadStream, owner.handleId, JsonValue.stringify(req))
      .map {
        PgWireJson.parseStoreReply(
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
        NativeOpCodes.OpPgReadAll,
        owner.handleId,
        JsonValue.stringify(WireCodec.encodeReadAllOptions(options))
      )
      .map {
        PgWireJson.parseStoreReply(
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
      .request(NativeOpCodes.OpPgStreamVersion, owner.handleId, JsonValue.stringify(req))
      .map {
        PgWireJson.parseStoreReply(
          _,
          (j, _) =>
            j match
              case JsonValue.Null => Right(None)
              case other =>
                WireCodec
                  .decodeInt64(other)
                  .flatMap(n =>
                    StreamVersion(n).left.map(e => WireCodecError(e.toString)).map(Some(_))
                  )
        )
      }

  def archiveStream(streamId: StreamId)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Unit]] =
    PgWireJson.sampleClockForRequest(config.clock) match
      case Left(err) => Future.successful(Left(err))
      case Right(tsOpt) =>
        val fields =
          ArrayBuffer[(String, JsonValue)]("streamId" -> JsonValue.Str(streamId.asString))
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        owner.session
          .request(
            NativeOpCodes.OpPgArchiveStream,
            owner.handleId,
            JsonValue.stringify(JsonValue.Obj(fields.toVector))
          )
          .map(PgWireJson.parseStoreReply(_, (j, _) => WireCodec.decodeUnitOk(j)))

  def isStreamArchived(streamId: StreamId)(using
      ExecutionContext
  ): Future[Either[EventStoreError, Boolean]] =
    val req = JsonValue.obj("streamId" -> JsonValue.Str(streamId.asString))
    owner.session
      .request(NativeOpCodes.OpPgIsStreamArchived, owner.handleId, JsonValue.stringify(req))
      .map {
        PgWireJson.parseStoreReply(
          _,
          (j, _) => j.asBoolean.toRight(WireCodecError("expected bool"))
        )
      }

  def withTransaction[R](
      body: PgTx => Future[Either[EventStoreError, R]]
  )(using ExecutionContext): Future[Either[EventStoreError, R]] =
    PgWireJson.sampleClockForRequest(config.clock) match
      case Left(err) => Future.successful(Left(err))
      case Right(tsOpt) =>
        val fields = ArrayBuffer.empty[(String, JsonValue)]
        tsOpt.foreach(ts => fields += ("timestamp" -> WireCodec.encodeInt64(ts.epochMillis)))
        config.callbackTimeout.foreach(t =>
          fields += ("callbackTimeoutMs" -> JsonValue.fromInt(t.millis))
        )
        val ec = summon[ExecutionContext]
        @volatile var resultBox: Option[R] = None

        val txHandler: ProjectionInvoke => Unit = { invoke =>
          val active = new AtomicBoolean(true)
          val tx = new PgTx(owner.session, invoke.txId, active, config.clock)
          val bodyFut: Future[Either[EventStoreError, R]] =
            try
              body(tx).recover { case err: Throwable =>
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                Left(EventStoreError.StorageError(s"PG transaction callback failed: $msg"))
              }(using ec)
            catch
              case err: Throwable =>
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                Future.successful(
                  Left(EventStoreError.StorageError(s"PG transaction callback threw: $msg"))
                )
          bodyFut.onComplete { outcomeTry =>
            active.set(false)
            val completeJson = outcomeTry match
              case scala.util.Success(Right(value)) =>
                resultBox = Some(value)
                JsonValue.stringify(WireCodec.unitOk)
              case scala.util.Success(Left(err)) =>
                JsonValue.stringify(JsonValue.obj("err" -> WireCodec.encodeEventStoreError(err)))
              case scala.util.Failure(err) =>
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                JsonValue.stringify(
                  JsonValue.obj(
                    "err" -> WireCodec.encodeEventStoreError(
                      EventStoreError.StorageError(s"PG transaction failed: $msg")
                    )
                  )
                )
            val _ = owner.session.request(NativeOpCodes.OpPgProjComplete, invoke.txId, completeJson)
          }(using ec)
        }

        owner.session
          .requestWithProjectionHandler(
            NativeOpCodes.OpPgWithTransaction,
            owner.handleId,
            JsonValue.stringify(JsonValue.Obj(fields.toVector)),
            Vector.empty,
            Some(txHandler)
          )
          .map { res =>
            PgWireJson.parseStoreReply(res, (j, _) => Right(j)).flatMap { _ =>
              resultBox.toRight(
                EventStoreError.StorageError("PG transaction committed without returning a result")
              )
            }
          }

  def readAllWithSnapshot(
      afterPosition: Option[GlobalPosition],
      limit: BatchSize
  )(using
      ExecutionContext
  ): Future[Either[EventStoreError, (Vector[StoredEvent[Payload]], PgTxSnapshot)]] =
    val fields = ArrayBuffer[(String, JsonValue)]("limit" -> JsonValue.fromInt(limit.toInt))
    afterPosition.foreach(p => fields += ("afterPosition" -> WireCodec.encodeInt64(p.toLong)))
    owner.session
      .request(
        NativeOpCodes.OpPgReadAllWithSnapshot,
        owner.handleId,
        JsonValue.stringify(JsonValue.Obj(fields.toVector))
      )
      .map {
        PgWireJson.parseStoreReply(
          _,
          (j, blobs) =>
            for
              evsArr <- j
                .field("events")
                .flatMap(_.asArray)
                .toRight(WireCodecError("missing events"))
              evs <- WireCodec.sequenceEither(evsArr.map(WireCodec.decodeStoredEvent(_, blobs)))
              snapJson <- j.field("snapshot").toRight(WireCodecError("missing snapshot"))
              snap <- PgWireJson.decodeTxSnapshot(snapJson)
            yield (evs, snap)
        )
      }

object PgEventStore:
  def open(pool: PgPool, config: PgStoreConfig)(using
      ExecutionContext
  ): Future[Either[EventStoreError, PgEventStore]] =
    val fields = ArrayBuffer[(String, JsonValue)]("config" -> PgWireJson.encodeStoreConfig(config))
    config.callbackTimeout.foreach(t =>
      fields += ("callbackTimeoutMs" -> JsonValue.fromInt(t.millis))
    )
    pool.owner.session
      .request(
        NativeOpCodes.OpPgStoreOpen,
        pool.owner.handleId,
        JsonValue.stringify(JsonValue.Obj(fields.toVector))
      )
      .map {
        PgWireJson
          .parseStoreReply(
            _,
            (j, _) =>
              j.field("handleId")
                .flatMap(_.asString)
                .flatMap(_.toLongOption)
                .toRight(WireCodecError("missing PgEventStore handleId"))
          )
          .map(hid =>
            new PgEventStore(pool.owner.session.ownHandle(hid), pool, config, Vector.empty)
          )
      }

final class PgNotificationListener private (
    private val owner: NativeHandleOwner,
    val backendPid: Int,
    val channel: PgChannelName
):
  def nextNotification(timeout: Option[DurationMillis] = None)(using
      ExecutionContext
  ): Future[Either[PgListenerError, NotificationPollResult]] =
    val fields = ArrayBuffer.empty[(String, JsonValue)]
    timeout.foreach(t => fields += ("timeoutMillis" -> WireCodec.encodeInt64(t.millis)))
    owner.session
      .request(
        NativeOpCodes.OpPgListenerNext,
        owner.handleId,
        JsonValue.stringify(JsonValue.Obj(fields.toVector))
      )
      .map {
        case Left(err) => Left(PgListenerError.ConnectionError(err.message))
        case Right(reply) =>
          NativeBridgeSession.parseReply(
            reply,
            (j, _) => PgWireJson.decodeNotificationPollResult(j),
            PgWireJson.decodeListenerError
          ) match
            case Right(res) => Right(res)
            case Left(Right(err)) => Left(err)
            case Left(Left(rtErr)) => Left(PgListenerError.ProtocolError(rtErr.message))
      }

  def isClosed: Boolean =
    if owner.isMarkedClosed then true
    else
      try
        val r = Await.result(
          owner.session.request(NativeOpCodes.OpPgListenerIsClosed, owner.handleId, "{}"),
          5.seconds
        )
        r.toOption
          .flatMap(x => JsonValue.parse(x.json).toOption)
          .flatMap(_.field("ok"))
          .flatMap(_.asBoolean)
          .getOrElse(true)
      catch case _: Throwable => true

  def close()(using ExecutionContext): Future[Unit] =
    if owner.markClosed() then
      owner.session.request(NativeOpCodes.OpPgListenerClose, owner.handleId, "{}").map(_ => ())
    else Future.unit

object PgNotificationListener:
  def connect(connection: PgConnectionConfig, channel: PgChannelName)(using
      ExecutionContext
  ): Future[Either[PgListenerError, PgNotificationListener]] =
    NativeRuntime.shared match
      case Left(err) => Future.successful(Left(PgListenerError.ConnectionError(err.message)))
      case Right(session) =>
        val req = JsonValue.obj(
          "connection" -> PgWireJson.encodeConnectionConfig(connection),
          "channel" -> JsonValue.Str(channel.asString)
        )
        session.request(NativeOpCodes.OpPgListenerConnect, 0L, JsonValue.stringify(req)).map {
          case Left(err) => Left(PgListenerError.ConnectionError(err.message))
          case Right(reply) =>
            NativeBridgeSession.parseReply(
              reply,
              (j, _) =>
                for
                  hid <- j
                    .field("handleId")
                    .flatMap(_.asString)
                    .flatMap(_.toLongOption)
                    .toRight(WireCodecError("missing listener handleId"))
                  pid <- j
                    .field("backendPid")
                    .flatMap(_.asInt)
                    .toRight(WireCodecError("missing backendPid"))
                yield (hid, pid),
              PgWireJson.decodeListenerError
            ) match
              case Right((hid, pid)) =>
                Right(new PgNotificationListener(session.ownHandle(hid), pid, channel))
              case Left(Right(err)) => Left(err)
              case Left(Left(rtErr)) => Left(PgListenerError.ProtocolError(rtErr.message))
        }

final class PgLeaderLease private[postgres] (
    private val owner: NativeHandleOwner,
    val backendPid: Int,
    val lockKey: AdvisoryLockKey
):
  def verifyHeld()(using ExecutionContext): Future[Boolean] =
    owner.session.request(NativeOpCodes.OpPgLeaseVerifyHeld, owner.handleId, "{}").map { res =>
      res.toOption
        .flatMap(r => JsonValue.parse(r.json).toOption)
        .flatMap(_.field("ok"))
        .flatMap(_.asBoolean)
        .getOrElse(false)
    }

  def isReleased: Boolean =
    if owner.isMarkedClosed then true
    else
      try
        val r = Await.result(
          owner.session.request(NativeOpCodes.OpPgLeaseIsReleased, owner.handleId, "{}"),
          5.seconds
        )
        r.toOption
          .flatMap(x => JsonValue.parse(x.json).toOption)
          .flatMap(_.field("ok"))
          .flatMap(_.asBoolean)
          .getOrElse(true)
      catch case _: Throwable => true

  def release()(using ExecutionContext): Future[Either[PgCoordinatorError, Unit]] =
    owner.session.request(NativeOpCodes.OpPgLeaseRelease, owner.handleId, "{}").map {
      case Left(err) => Left(PgCoordinatorError.ConnectionError(err.message))
      case Right(reply) =>
        NativeBridgeSession.parseReply(
          reply,
          (j, _) => WireCodec.decodeUnitOk(j),
          PgWireJson.decodeCoordinatorError
        ) match
          case Right(()) => Right(())
          case Left(Right(err)) => Left(err)
          case Left(Left(rtErr)) => Left(PgCoordinatorError.ProtocolError(rtErr.message))
    }

  def close()(using ExecutionContext): Future[Unit] =
    if owner.markClosed() then
      owner.session.request(NativeOpCodes.OpPgLeaseClose, owner.handleId, "{}").map(_ => ())
    else Future.unit

final class PgLeaderCoordinator(val connection: PgConnectionConfig):
  def tryAcquire(lockKey: AdvisoryLockKey)(using
      ExecutionContext
  ): Future[Either[PgCoordinatorError, LeaseAcquisition[PgLeaderLease]]] =
    val req = JsonValue.obj(
      "connection" -> PgWireJson.encodeConnectionConfig(connection),
      "lockKey" -> WireCodec.encodeInt64(lockKey.toLong)
    )
    runAcquire(req)

  def tryAcquireForProjection(schema: PgSchemaName, projectionName: ProjectionName)(using
      ExecutionContext
  ): Future[Either[PgCoordinatorError, LeaseAcquisition[PgLeaderLease]]] =
    val req = JsonValue.obj(
      "connection" -> PgWireJson.encodeConnectionConfig(connection),
      "schema" -> JsonValue.Str(schema.asString),
      "projectionName" -> JsonValue.Str(projectionName.asString)
    )
    runAcquire(req)

  private def runAcquire(req: JsonValue)(using
      ExecutionContext
  ): Future[Either[PgCoordinatorError, LeaseAcquisition[PgLeaderLease]]] =
    NativeRuntime.shared match
      case Left(err) => Future.successful(Left(PgCoordinatorError.ConnectionError(err.message)))
      case Right(session) =>
        session.request(NativeOpCodes.OpPgLeaderTryAcquire, 0L, JsonValue.stringify(req)).map {
          case Left(err) => Left(PgCoordinatorError.ConnectionError(err.message))
          case Right(reply) =>
            NativeBridgeSession.parseReply(
              reply,
              (j, _) =>
                WireCodec.decodeSingleTag(j).flatMap {
                  case ("alreadyHeld", v) =>
                    WireCodec
                      .expectUnitObject(v, "alreadyHeld")
                      .map(_ => LeaseAcquisition.AlreadyHeld)
                  case ("acquired", obj) =>
                    for
                      hid <- obj
                        .field("handleId")
                        .flatMap(_.asString)
                        .flatMap(_.toLongOption)
                        .toRight(WireCodecError("missing lease handleId"))
                      pid <- obj
                        .field("backendPid")
                        .flatMap(_.asInt)
                        .toRight(WireCodecError("missing lease backendPid"))
                      lk <- obj
                        .field("lockKey")
                        .toRight(WireCodecError("missing lease lockKey"))
                        .flatMap(WireCodec.decodeInt64)
                    yield LeaseAcquisition.Acquired(
                      new PgLeaderLease(session.ownHandle(hid), pid, AdvisoryLockKey(lk))
                    )
                  case (tag, _) => Left(WireCodecError(s"unknown LeaseAcquisition tag '$tag'"))
                },
              PgWireJson.decodeCoordinatorError
            ) match
              case Right(acq) => Right(acq)
              case Left(Right(err)) => Left(err)
              case Left(Left(rtErr)) => Left(PgCoordinatorError.ProtocolError(rtErr.message))
        }

/** Pure Scala gap-aware catch-up runner driving `SequenceGapTracker` over
  * `PgEventStore.readAllWithSnapshot`.
  */
final class GapAwareCatchUp[E](
    val store: PgEventStore,
    val checkpoints: CheckpointStore,
    val projectionName: ProjectionName,
    val batchSize: BatchSize,
    val codec: EventCodec[E],
    val handler: StoredEvent[E] => ExecutionContext ?=> Future[Either[EventStoreError, Unit]],
    val policy: GapPolicy = GapPolicy.default,
    val clock: Clock = Clock.system,
    val upcaster: Upcaster = Upcaster.identity,
    val streamType: Option[StreamType] = None
):
  @volatile private var tracker: SequenceGapTracker = SequenceGapTracker(clock, policy, None)
  @volatile private var checkpointLoaded: Boolean = false
  private val inProgress = new AtomicBoolean(false)

  def lastCheckpoint: Option[GlobalPosition] = tracker.lastCheckpoint
  def pendingGap: Option[PendingGap] = tracker.pendingGap

  private def ensureCheckpointLoaded()(using
      ExecutionContext
  ): Future[Either[EventStoreError, Unit]] =
    if checkpointLoaded then Future.successful(Right(()))
    else
      checkpoints.load(projectionName).map {
        case Left(err) => Left(err)
        case Right(cp) =>
          tracker = SequenceGapTracker(clock, policy, cp)
          checkpointLoaded = true
          Right(())
      }

  def catchUpOnce()(using ExecutionContext): Future[Either[EventStoreError, GapCatchUpSummary]] =
    if !inProgress.compareAndSet(false, true) then
      Future.successful(
        Left(
          EventStoreError.StorageError(
            "GapAwareCatchUp.catchUpOnce cannot be invoked concurrently on the same instance"
          )
        )
      )
    else
      val res = ensureCheckpointLoaded().flatMap {
        case Left(err) => Future.successful(Left(err))
        case Right(()) =>
          store.readAllWithSnapshot(tracker.lastCheckpoint, batchSize).flatMap {
            case Left(err) => Future.successful(Left(err))
            case Right((rawEvents, snapshot)) =>
              val (nextTracker, step) = tracker.advance(rawEvents, snapshot)
              val deliverFut = step.deliverable.foldLeft(
                Future.successful(Right(0): Either[EventStoreError, Int])
              ) { (accF, stored) =>
                accF.flatMap {
                  case Left(err) => Future.successful(Left(err))
                  case Right(count) =>
                    val matchesStreamType = streamType.forall(st => stored.streamType.contains(st))
                    if !matchesStreamType then Future.successful(Right(count))
                    else
                      val effectiveCodec = codec.withUpcaster(upcaster)
                      effectiveCodec.decodeStored(stored) match
                        case Left(cerr) =>
                          Future.successful(
                            Left(EventStoreError.StorageError(s"codec error: $cerr"))
                          )
                        case Right(typedEv) =>
                          handler(typedEv).map(_.map(_ => count + 1))
                }
              }
              deliverFut.flatMap {
                case Left(err) => Future.successful(Left(err))
                case Right(processed) =>
                  val saveF: Future[Either[EventStoreError, Unit]] = step.nextCheckpoint match
                    case Some(cp) if !tracker.lastCheckpoint.contains(cp) =>
                      checkpoints.save(projectionName, cp)
                    case _ => Future.successful(Right(()))
                  saveF.map {
                    case Left(err) => Left(err)
                    case Right(()) =>
                      tracker = nextTracker
                      Right(GapCatchUpSummary(processed, nextTracker.lastCheckpoint, step.status))
                  }
              }
          }
      }
      res.onComplete(_ => inProgress.set(false))
      res

  def catchUpAll()(using ExecutionContext): Future[Either[EventStoreError, GapCatchUpSummary]] =
    def loop(total: Int): Future[Either[EventStoreError, GapCatchUpSummary]] =
      catchUpOnce().flatMap {
        case Left(err) => Future.successful(Left(err))
        case Right(summary) =>
          val nextTotal = total + summary.eventsProcessed
          summary.status match
            case CatchUpStatus.Delivered | _: CatchUpStatus.AdvancedPastPermanentGap
                if summary.eventsProcessed > 0 =>
              loop(nextTotal)
            case _ =>
              Future.successful(Right(summary.copy(eventsProcessed = nextTotal)))
      }
    loop(0)
