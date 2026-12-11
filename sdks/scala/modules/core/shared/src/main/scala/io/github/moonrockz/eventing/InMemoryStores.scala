package io.github.moonrockz.eventing

import scala.collection.mutable
import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}

/** Thread-safe zero-dependency in-memory `EventStore` matching `pkgs/eventing/memory/` semantics.
  */
final class InMemoryEventStore(clock: Clock = Clock.system) extends EventStore:
  private val lock = new AnyRef
  private val streams = mutable.HashMap.empty[StreamId, ArrayBuffer[StoredEvent[Payload]]]
  private val streamTypes = mutable.HashMap.empty[StreamId, Option[StreamType]]
  private val globalLog = ArrayBuffer.empty[StoredEvent[Payload]]
  private val knownEventIds = mutable.HashSet.empty[EventId]

  def appendSync(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  ): Either[EventStoreError, AppendResult] =
    lock.synchronized {
      checkBatchUniqueIds(streamId, events).flatMap { _ =>
        val actual = currentVersion(streamId)
        if !expectedVersion.matches(actual) then
          streams
            .get(streamId)
            .flatMap(ex => matchIdempotentRetry(streamId, expectedVersion, ex, events)) match
            case Some(idempotentResult) =>
              val existingType = streamTypes.getOrElse(streamId, None)
              resolveExistingStreamType(streamId, existingType, streamType).map(_ =>
                idempotentResult
              )
            case None =>
              Left(EventStoreError.ConcurrencyConflict(streamId, expectedVersion, actual))
        else
          val effectiveTypeResult = actual match
            case Some(_) =>
              val existingType = streamTypes.getOrElse(streamId, None)
              resolveExistingStreamType(streamId, existingType, streamType)
            case None => Right(streamType)
          effectiveTypeResult.flatMap { effectiveStreamType =>
            if events.isEmpty then
              Right(
                AppendResult(
                  streamId = streamId,
                  nextExpectedVersion = actual,
                  lastGlobalPosition = streamLastGlobalPosition(streamId),
                  recordedEvents = Vector.empty
                )
              )
            else
              events.find(e => knownEventIds.contains(e.eventId)) match
                case Some(dup) =>
                  Left(EventStoreError.DuplicateEventId(streamId, dup.eventId))
                case None =>
                  val recordedAtResult =
                    try Right(clock.now())
                    catch
                      case err: Throwable =>
                        val msg =
                          Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                        Left(EventStoreError.StorageError(s"clock threw: $msg"))
                  recordedAtResult.flatMap { recordedAt =>
                    val planned = ArrayBuffer.empty[StoredEvent[Payload]]
                    var nextVer = actual
                    var nextPos = lastGlobalPosition()
                    var errOpt: Option[EventStoreError] = None
                    var i = 0
                    while i < events.length && errOpt.isEmpty do
                      val ev = events(i)
                      val verRes = nextVer match
                        case None => Right(StreamVersion.first)
                        case Some(v) =>
                          v.next.left.map(_ =>
                            EventStoreError.StorageError("stream version overflow")
                          )
                      val posRes = nextPos match
                        case None => Right(GlobalPosition.first)
                        case Some(p) =>
                          p.next.left.map(_ =>
                            EventStoreError.StorageError("global position overflow")
                          )
                      (verRes, posRes) match
                        case (Left(e), _) => errOpt = Some(e)
                        case (_, Left(e)) => errOpt = Some(e)
                        case (Right(ver), Right(pos)) =>
                          planned += StoredEvent(
                            eventId = ev.eventId,
                            streamId = streamId,
                            streamType = effectiveStreamType,
                            streamVersion = ver,
                            globalPosition = pos,
                            eventType = ev.eventType,
                            schemaVersion = ev.schemaVersion,
                            recordedAt = recordedAt,
                            metadata = ev.metadata,
                            data = ev.payload
                          )
                          nextVer = Some(ver)
                          nextPos = Some(pos)
                      i += 1

                    errOpt match
                      case Some(err) => Left(err)
                      case None =>
                        val streamEvents = streams.getOrElseUpdate(
                          streamId, {
                            streamTypes.put(streamId, effectiveStreamType)
                            ArrayBuffer.empty[StoredEvent[Payload]]
                          }
                        )
                        val committed = planned.toVector
                        committed.foreach { stored =>
                          streamEvents += stored
                          globalLog += stored
                          knownEventIds += stored.eventId
                        }
                        Right(
                          AppendResult(
                            streamId = streamId,
                            nextExpectedVersion = nextVer,
                            lastGlobalPosition = nextPos,
                            recordedEvents = committed
                          )
                        )
                  }
          }
      }
    }

  def readStreamSync(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  ): Vector[StoredEvent[Payload]] =
    lock.synchronized {
      streams.get(streamId) match
        case None => Vector.empty
        case Some(events) if events.isEmpty => Vector.empty
        case Some(events) =>
          val len = events.length
          val len64 = len.toLong
          val limit = options.batchSize.map(_.toInt).getOrElse(len)
          options.direction match
            case ReadDirection.Forward =>
              val startIdx = options.fromVersion match
                case None => 0
                case Some(fromVer) =>
                  val v64 = fromVer.toLong
                  if v64 > len64 then return Vector.empty
                  (v64 - 1L).toInt
              val remaining = len - startIdx
              val count = math.min(limit, remaining)
              val out = Vector.newBuilder[StoredEvent[Payload]]
              var i = 0
              while i < count do
                out += events(startIdx + i)
                i += 1
              out.result()
            case ReadDirection.Backward =>
              val startIdx = options.fromVersion match
                case None => len - 1
                case Some(fromVer) =>
                  val v64 = fromVer.toLong
                  if v64 >= len64 then len - 1 else (v64 - 1L).toInt
              val available = startIdx + 1
              val count = math.min(limit, available)
              val out = Vector.newBuilder[StoredEvent[Payload]]
              var i = 0
              while i < count do
                out += events(startIdx - i)
                i += 1
              out.result()
    }

  def readAllSync(
      options: ReadAllOptions = ReadAllOptions.default
  ): Vector[StoredEvent[Payload]] =
    lock.synchronized {
      val len = globalLog.length
      if len == 0 then return Vector.empty
      val len64 = len.toLong
      val startIdx = options.afterPosition match
        case None => 0
        case Some(pos) =>
          val p64 = pos.toLong
          if p64 >= len64 then return Vector.empty
          p64.toInt
      val filter = options.streamType
      val limit = options.batchSize.map(_.toInt)
      val out = ArrayBuffer.empty[StoredEvent[Payload]]
      var i = startIdx
      while i < len && limit.forall(out.length < _) do
        val ev = globalLog(i)
        if filter.forall(expected => ev.streamType.contains(expected)) then out += ev
        i += 1
      out.toVector
    }

  def streamVersionSync(streamId: StreamId): Option[StreamVersion] =
    lock.synchronized(currentVersion(streamId))

  override def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
    Future.successful(appendSync(streamId, expectedVersion, events, streamType))

  override def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    Future.successful(Right(readStreamSync(streamId, options)))

  override def readAll(
      options: ReadAllOptions = ReadAllOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
    Future.successful(Right(readAllSync(options)))

  override def streamVersion(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[StreamVersion]]] =
    Future.successful(Right(streamVersionSync(streamId)))

  private def currentVersion(streamId: StreamId): Option[StreamVersion] =
    streams.get(streamId).flatMap(_.lastOption).map(_.streamVersion)

  private def streamLastGlobalPosition(streamId: StreamId): Option[GlobalPosition] =
    streams.get(streamId).flatMap(_.lastOption).map(_.globalPosition)

  private def lastGlobalPosition(): Option[GlobalPosition] =
    globalLog.lastOption.map(_.globalPosition)

  private def checkBatchUniqueIds(
      streamId: StreamId,
      events: Vector[ProposedEvent]
  ): Either[EventStoreError, Unit] =
    val seen = mutable.HashSet.empty[EventId]
    var i = 0
    while i < events.length do
      val id = events(i).eventId
      if !seen.add(id) then return Left(EventStoreError.DuplicateEventId(streamId, id))
      i += 1
    Right(())

  private def resolveExistingStreamType(
      streamId: StreamId,
      existingType: Option[StreamType],
      suppliedType: Option[StreamType]
  ): Either[EventStoreError, Option[StreamType]] =
    (existingType, suppliedType) match
      case (existing, None) => Right(existing)
      case (Some(existing), Some(supplied)) =>
        if existing == supplied then Right(Some(existing))
        else
          Left(
            EventStoreError.InvalidStream(
              streamId,
              "stream already exists with a different StreamType"
            )
          )
      case (None, Some(_)) =>
        Left(
          EventStoreError.InvalidStream(
            streamId,
            "stream already exists without a StreamType"
          )
        )

  private def matchIdempotentRetry(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      existing: ArrayBuffer[StoredEvent[Payload]],
      proposed: Vector[ProposedEvent]
  ): Option[AppendResult] =
    if proposed.isEmpty then return None
    val start64Opt = expectedVersion match
      case ExpectedVersion.NoStream => Some(0L)
      case ExpectedVersion.Exact(v) => Some(v.toLong)
      case ExpectedVersion.Any | ExpectedVersion.StreamExists => None
    start64Opt.flatMap { start64 =>
      val existingLen64 = existing.length.toLong
      val proposedLen64 = proposed.length.toLong
      if start64 < 0L || start64 > existingLen64 || proposedLen64 > existingLen64 - start64 then
        None
      else
        val startIdx = start64.toInt
        val slice = Vector.newBuilder[StoredEvent[Payload]]
        var i = 0
        var matched = true
        while i < proposed.length && matched do
          val stored = existing(startIdx + i)
          if stored.eventId != proposed(i).eventId then matched = false
          else slice += stored
          i += 1
        if !matched then None
        else
          val vec = slice.result()
          val last = vec.last
          Some(
            AppendResult(
              streamId = streamId,
              nextExpectedVersion = Some(last.streamVersion),
              lastGlobalPosition = Some(last.globalPosition),
              recordedEvents = vec
            )
          )
    }

final class InMemoryCheckpointStore extends CheckpointStore:
  private val lock = new AnyRef
  private val checkpoints = mutable.HashMap.empty[ProjectionName, GlobalPosition]

  def loadSync(projectionName: ProjectionName): Option[GlobalPosition] =
    lock.synchronized(checkpoints.get(projectionName))

  def saveSync(projectionName: ProjectionName, position: GlobalPosition): Unit =
    lock.synchronized {
      val _ = checkpoints.put(projectionName, position)
    }

  override def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]] =
    Future.successful(Right(loadSync(projectionName)))

  override def save(
      projectionName: ProjectionName,
      position: GlobalPosition
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    Future.successful(Right(saveSync(projectionName, position)))

final class InMemorySnapshotStore extends SnapshotStore:
  private val lock = new AnyRef
  private val snapshots = mutable.HashMap.empty[StreamId, Snapshot]

  def loadSync(streamId: StreamId): Option[Snapshot] =
    lock.synchronized(snapshots.get(streamId))

  def saveSync(snapshot: Snapshot): Unit =
    lock.synchronized {
      val _ = snapshots.put(snapshot.streamId, snapshot)
    }

  override def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]] =
    Future.successful(Right(loadSync(streamId)))

  override def save(
      snapshot: Snapshot
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    Future.successful(Right(saveSync(snapshot)))
