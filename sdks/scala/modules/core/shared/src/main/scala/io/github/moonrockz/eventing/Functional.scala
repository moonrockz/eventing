package io.github.moonrockz.eventing

import scala.concurrent.{ExecutionContext, Future}

final class Decider[C, S, E, R] private (
    val initial: S,
    private val decideFn: (C, S) => Either[R, Vector[E]],
    private val evolveFn: (S, E) => S,
    private val isTerminalFn: S => Boolean
):
  def decide(command: C, state: S): Either[R, Vector[E]] = decideFn(command, state)
  def evolve(state: S, event: E): S = evolveFn(state, event)
  def isTerminal(state: S): Boolean = isTerminalFn(state)
  def fold(events: IterableOnce[E]): S = foldFrom(initial, events)
  def foldFrom(start: S, events: IterableOnce[E]): S =
    events.iterator.foldLeft(start)(evolveFn)
  def decideFrom(history: IterableOnce[E], command: C): Either[R, Vector[E]] =
    decide(command, fold(history))

  def mapCommand[C2](f: C2 => C): Decider[C2, S, E, R] =
    new Decider(initial, (c2, s) => decideFn(f(c2), s), evolveFn, isTerminalFn)

  def mapEvent[E2](to: E => E2, from: E2 => Option[E]): Decider[C, S, E2, R] =
    new Decider(
      initial,
      (c, s) => decideFn(c, s).map(_.map(to)),
      (s, e2) => from(e2).fold(s)(evolveFn(s, _)),
      isTerminalFn
    )

  def mapRejection[R2](f: R => R2): Decider[C, S, E, R2] =
    new Decider(initial, (c, s) => decideFn(c, s).left.map(f), evolveFn, isTerminalFn)

  def combine[C2, S2, E2, R2](
      other: Decider[C2, S2, E2, R2]
  ): Decider[Either[C, C2], (S, S2), Either[E, E2], Either[R, R2]] =
    new Decider(
      initial = (initial, other.initial),
      decideFn = {
        case (Left(c), (s1, _)) => decideFn(c, s1).left.map(Left(_)).map(_.map(Left(_)))
        case (Right(c2), (_, s2)) =>
          other.decideFn(c2, s2).left.map(Right(_)).map(_.map(Right(_)))
      },
      evolveFn = {
        case ((s1, s2), Left(e)) => (evolveFn(s1, e), s2)
        case ((s1, s2), Right(e2)) => (s1, other.evolveFn(s2, e2))
      },
      isTerminalFn = { case (s1, s2) => isTerminalFn(s1) && other.isTerminalFn(s2) }
    )

object Decider:
  def apply[C, S, E, R](
      initial: S,
      decide: (C, S) => Either[R, Vector[E]],
      evolve: (S, E) => S,
      isTerminal: S => Boolean = (_: S) => false
  ): Decider[C, S, E, R] =
    new Decider(initial, decide, evolve, isTerminal)

final class View[S, E] private (
    val initial: S,
    private val evolveFn: (S, E) => S
):
  def evolve(state: S, event: E): S = evolveFn(state, event)
  def fold(events: IterableOnce[E]): S = foldFrom(initial, events)
  def foldFrom(start: S, events: IterableOnce[E]): S =
    events.iterator.foldLeft(start)(evolveFn)

  def mapEvent[E2](f: E2 => Option[E]): View[S, E2] =
    new View(initial, (s, e2) => f(e2).fold(s)(evolveFn(s, _)))

  def combine[S2](other: View[S2, E]): View[(S, S2), E] =
    new View(
      (initial, other.initial),
      (pair, e) => (evolveFn(pair._1, e), other.evolveFn(pair._2, e))
    )

object View:
  def apply[S, E](initial: S, evolve: (S, E) => S): View[S, E] =
    new View(initial, evolve)

final class Reactor[E, C] private (private val reactFn: E => Vector[C]):
  def react(event: E): Vector[C] = reactFn(event)
  def mapEvent[E2](f: E2 => Option[E]): Reactor[E2, C] =
    new Reactor(e2 => f(e2).fold(Vector.empty)(reactFn))
  def mapCommand[C2](f: C => C2): Reactor[E, C2] =
    new Reactor(e => reactFn(e).map(f))
  def combine(other: Reactor[E, C]): Reactor[E, C] =
    new Reactor(e => reactFn(e) ++ other.reactFn(e))

object Reactor:
  def apply[E, C](react: E => Vector[C]): Reactor[E, C] = new Reactor(react)
  def empty[E, C]: Reactor[E, C] = new Reactor(_ => Vector.empty)

final class Upcaster private (
    private val applyFn: (EventType, Payload) => Either[CodecError, (EventType, Payload)]
):
  def apply(eventType: EventType, payload: Payload): Either[CodecError, (EventType, Payload)] =
    applyFn(eventType, payload)

  def andThen(next: Upcaster): Upcaster =
    new Upcaster((et, p) => applyFn(et, p).flatMap { case (et2, p2) => next.applyFn(et2, p2) })

object Upcaster:
  val identity: Upcaster = new Upcaster((et, p) => Right((et, p)))

  def apply(fn: (EventType, Payload) => Either[CodecError, (EventType, Payload)]): Upcaster =
    new Upcaster(fn)

  def forEventType(
      target: EventType,
      fn: Payload => Either[CodecError, (EventType, Payload)]
  ): Upcaster =
    new Upcaster((et, p) => if et == target then fn(p) else Right((et, p)))

  def pipeline(steps: Seq[Upcaster]): Upcaster =
    steps.foldLeft(identity)(_ andThen _)

final class EventCodec[E] private (
    private val encodeFn: E => Either[CodecError, EncodedEvent],
    private val decodeFn: (EventType, Payload) => Either[CodecError, E]
):
  def encode(event: E): Either[CodecError, EncodedEvent] = encodeFn(event)
  def decode(eventType: EventType, payload: Payload): Either[CodecError, E] =
    decodeFn(eventType, payload)
  def decodeEncoded(encoded: EncodedEvent): Either[CodecError, E] =
    decodeFn(encoded.eventType, encoded.payload)
  def decodeStored(stored: StoredEvent[Payload]): Either[CodecError, StoredEvent[E]] =
    decodeFn(stored.eventType, stored.data).map(decoded => stored.mapData(_ => decoded))
  def withUpcaster(upcaster: Upcaster): EventCodec[E] =
    new EventCodec(
      encodeFn,
      (et, p) => upcaster(et, p).flatMap { case (et2, p2) => decodeFn(et2, p2) }
    )

object EventCodec:
  def apply[E](
      encode: E => Either[CodecError, EncodedEvent],
      decode: (EventType, Payload) => Either[CodecError, E]
  ): EventCodec[E] =
    new EventCodec(encode, decode)

final class SnapshotCodec[S] private (
    val schemaVersion: SchemaVersion,
    private val encodeFn: S => Either[CodecError, Payload],
    private val decodeFn: Payload => Either[CodecError, S]
):
  def encode(state: S): Either[CodecError, Payload] = encodeFn(state)
  def decode(payload: Payload): Either[CodecError, S] = decodeFn(payload)

  def encodeSnapshot(
      streamId: StreamId,
      streamVersion: StreamVersion,
      state: S,
      recordedAt: Timestamp
  ): Either[CodecError, Snapshot] =
    encodeFn(state).map(p => Snapshot(streamId, streamVersion, p, recordedAt, schemaVersion))

  def decodeSnapshot(snapshot: Snapshot): Either[CodecError, Option[S]] =
    if snapshot.schemaVersion != schemaVersion then Right(None)
    else decodeFn(snapshot.payload).map(Some(_))

object SnapshotCodec:
  def apply[S](
      encode: S => Either[CodecError, Payload],
      decode: Payload => Either[CodecError, S],
      schemaVersion: SchemaVersion = SchemaVersion.first
  ): SnapshotCodec[S] =
    new SnapshotCodec(schemaVersion, encode, decode)

trait EventStore:
  def append(
      streamId: StreamId,
      expectedVersion: ExpectedVersion,
      events: Vector[ProposedEvent],
      streamType: Option[StreamType] = None
  )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]]

  def readStream(
      streamId: StreamId,
      options: ReadStreamOptions = ReadStreamOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]]

  def readAll(
      options: ReadAllOptions = ReadAllOptions.default
  )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]]

  def streamVersion(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[StreamVersion]]]

trait CheckpointStore:
  def load(
      projectionName: ProjectionName
  )(using ExecutionContext): Future[Either[EventStoreError, Option[GlobalPosition]]]

  def save(
      projectionName: ProjectionName,
      position: GlobalPosition
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]]

trait SnapshotStore:
  def load(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[Snapshot]]]

  def save(
      snapshot: Snapshot
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]]

final class SnapshotSource[S](
    private val store: SnapshotStore,
    val codec: SnapshotCodec[S]
):
  private[eventing] def tryRestore(
      streamId: StreamId
  )(using ExecutionContext): Future[Either[EventStoreError, Option[(S, StreamVersion)]]] =
    store.load(streamId).map {
      case Left(err) => Left(err)
      case Right(None) => Right(None)
      case Right(Some(snapshot)) =>
        if snapshot.streamId != streamId then Right(None)
        else
          codec.decodeSnapshot(snapshot) match
            case Right(Some(state)) => Right(Some((state, snapshot.streamVersion)))
            case Right(None) | Left(_) => Right(None)
    }

final class SnapshotConfig[S] private (
    val source: SnapshotSource[S],
    val policy: SnapshotPolicy,
    private val writer: Option[(SnapshotStore, Clock)]
):
  def toSource: SnapshotSource[S] = source

  private[eventing] def maybeSave(
      streamId: StreamId,
      previousSnapshotVersion: Option[StreamVersion],
      newVersion: StreamVersion,
      state: S
  )(using ExecutionContext): Future[Either[EventStoreError, Unit]] =
    writer match
      case None => Future.successful(Right(()))
      case Some((store, clock)) =>
        if !policy.shouldSnapshot(previousSnapshotVersion, newVersion) then
          Future.successful(Right(()))
        else
          val recordedAt =
            try Right(clock.now())
            catch
              case err: Throwable =>
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                Left(EventStoreError.StorageError(s"snapshot clock threw: $msg"))
          recordedAt match
            case Left(err) => Future.successful(Left(err))
            case Right(ts) =>
              source.codec.encodeSnapshot(streamId, newVersion, state, ts) match
                case Left(ce) => Future.successful(Left(EventStoreError.CodecError(ce)))
                case Right(snap) => store.save(snap)

object SnapshotConfig:
  def apply[S](
      store: SnapshotStore,
      codec: SnapshotCodec[S],
      clock: Clock,
      policy: SnapshotPolicy = SnapshotPolicy.never
  ): SnapshotConfig[S] =
    new SnapshotConfig(new SnapshotSource(store, codec), policy, Some((store, clock)))

  def readOnly[S](store: SnapshotStore, codec: SnapshotCodec[S]): SnapshotConfig[S] =
    new SnapshotConfig(new SnapshotSource(store, codec), SnapshotPolicy.never, None)

final class ProjectionHandler[E](
    private val handleFn: (
        Vector[StoredEvent[E]],
        ExecutionContext
    ) => Future[Either[EventStoreError, Unit]]
):
  def handle(batch: Vector[StoredEvent[E]])(using
      ec: ExecutionContext
  ): Future[Either[EventStoreError, Unit]] =
    handleFn(batch, ec)

object ProjectionHandler:
  def apply[E](
      handle: Vector[StoredEvent[E]] => ExecutionContext ?=> Future[Either[EventStoreError, Unit]]
  ): ProjectionHandler[E] =
    new ProjectionHandler((batch, ec) => handle(batch)(using ec))

  def sync[E](
      handle: Vector[StoredEvent[E]] => Either[EventStoreError, Unit]
  ): ProjectionHandler[E] =
    new ProjectionHandler((batch, _) => Future.successful(handle(batch)))

private[eventing] object StreamFolding:
  def foldStream[S, E](
      store: EventStore,
      streamId: StreamId,
      initialState: S,
      evolve: (S, E) => S,
      codec: EventCodec[E],
      batchSize: Option[BatchSize],
      snapshots: Option[SnapshotSource[S]]
  )(using
      ExecutionContext
  ): Future[Either[EventStoreError, (S, Option[StreamVersion], Option[StreamVersion])]] =
    val restoredFuture: Future[Either[EventStoreError, Option[(S, StreamVersion)]]] =
      snapshots match
        case Some(src) => src.tryRestore(streamId)
        case None => Future.successful(Right(None))

    restoredFuture.flatMap {
      case Left(err) => Future.successful(Left(err))
      case Right(restored) =>
        val (initState, initLastVer, loadedSnapVer, nextFrom, skipRead) = restored match
          case Some((snapState, snapVer)) =>
            snapVer.next match
              case Right(next) => (snapState, Some(snapVer), Some(snapVer), Some(next), false)
              case Left(_) => (snapState, Some(snapVer), Some(snapVer), None, true)
          case None => (initialState, None, None, None, false)

        if skipRead then Future.successful(Right((initState, initLastVer, loadedSnapVer)))
        else
          batchSize match
            case None =>
              store
                .readStream(streamId, ReadStreamOptions.default.withFromVersion(nextFrom))
                .map {
                  case Left(err) => Left(err)
                  case Right(rawEvents) =>
                    decodeAndFold(rawEvents, initState, initLastVer, evolve, codec).map {
                      case (s, v) => (s, v, loadedSnapVer)
                    }
                }
            case Some(bs) =>
              val pageLimit = bs.toInt
              def loop(
                  cursor: Option[StreamVersion],
                  state: S,
                  lastVer: Option[StreamVersion]
              ): Future[
                Either[EventStoreError, (S, Option[StreamVersion], Option[StreamVersion])]
              ] =
                val opts =
                  ReadStreamOptions.default.withFromVersion(cursor).withBatchSize(Some(bs))
                store.readStream(streamId, opts).flatMap {
                  case Left(err) => Future.successful(Left(err))
                  case Right(page) if page.isEmpty =>
                    Future.successful(Right((state, lastVer, loadedSnapVer)))
                  case Right(page) =>
                    decodeAndFold(page, state, lastVer, evolve, codec) match
                      case Left(err) => Future.successful(Left(err))
                      case Right((nextState, nextLastVer)) =>
                        if page.length < pageLimit then
                          Future.successful(Right((nextState, nextLastVer, loadedSnapVer)))
                        else
                          page.last.streamVersion.next match
                            case Right(nextCursor) => loop(Some(nextCursor), nextState, nextLastVer)
                            case Left(_) =>
                              Future.successful(Right((nextState, nextLastVer, loadedSnapVer)))
                }
              loop(nextFrom, initState, initLastVer)
    }

  private def decodeAndFold[S, E](
      rawEvents: Vector[StoredEvent[Payload]],
      startState: S,
      startVer: Option[StreamVersion],
      evolve: (S, E) => S,
      codec: EventCodec[E]
  ): Either[EventStoreError, (S, Option[StreamVersion])] =
    var state = startState
    var lastVer = startVer
    var i = 0
    while i < rawEvents.length do
      codec.decodeStored(rawEvents(i)) match
        case Left(ce) => return Left(EventStoreError.CodecError(ce))
        case Right(decoded) =>
          state = evolve(state, decoded.data)
          lastVer = Some(decoded.streamVersion)
      i += 1
    Right((state, lastVer))

object Projections:
  def projectStream[S, E](
      store: EventStore,
      streamId: StreamId,
      view: View[S, E],
      codec: EventCodec[E],
      upcaster: Option[Upcaster] = None,
      batchSize: Option[BatchSize] = None,
      snapshots: Option[SnapshotSource[S]] = None
  )(using ExecutionContext): Future[Either[EventStoreError, S]] =
    val effectiveCodec = upcaster.fold(codec)(codec.withUpcaster)
    StreamFolding
      .foldStream(store, streamId, view.initial, view.evolve, effectiveCodec, batchSize, snapshots)
      .map(_.map(_._1))

final class DeciderRunner[C, S, E, R] private (
    private val store: EventStore,
    private val decider: Decider[C, S, E, R],
    private val codec: EventCodec[E],
    private val idGenerator: IdGenerator,
    val streamType: Option[StreamType],
    val readBatchSize: Option[BatchSize],
    val retryPolicy: RetryPolicy,
    private val snapshots: Option[SnapshotConfig[S]]
):
  def execute(
      streamId: StreamId,
      command: C,
      metadata: EventMetadata = EventMetadata.empty
  )(using ExecutionContext): Future[Either[EventStoreError, CommandOutcome[S, E, R]]] =
    val maxAttempts = retryPolicy.maxAttempts
    val snapshotSource = snapshots.map(_.toSource)

    def attempt(n: Int): Future[Either[EventStoreError, CommandOutcome[S, E, R]]] =
      StreamFolding
        .foldStream(
          store,
          streamId,
          decider.initial,
          decider.evolve,
          codec,
          readBatchSize,
          snapshotSource
        )
        .flatMap {
          case Left(err) => Future.successful(Left(err))
          case Right((currentState, lastVersion, loadedSnapVersion)) =>
            decider.decide(command, currentState) match
              case Left(rejection) =>
                Future.successful(Right(CommandOutcome.Rejected(rejection)))
              case Right(emitted) if emitted.isEmpty =>
                Future.successful(Right(CommandOutcome.NoOp(currentState)))
              case Right(emitted) =>
                encodeBatch(emitted, metadata) match
                  case Left(err) => Future.successful(Left(err))
                  case Right(proposed) =>
                    val expected = lastVersion match
                      case None => ExpectedVersion.NoStream
                      case Some(v) => ExpectedVersion.Exact(v)
                    store.append(streamId, expected, proposed, streamType).flatMap {
                      case Left(conflict: EventStoreError.ConcurrencyConflict) =>
                        if n < maxAttempts then attempt(n + 1)
                        else Future.successful(Left(conflict))
                      case Left(err) => Future.successful(Left(err))
                      case Right(appendResult) =>
                        val newState = decider.foldFrom(currentState, emitted)
                        val recorded = appendResult.recordedEvents
                        val storedEventsResult: Either[EventStoreError, Vector[StoredEvent[E]]] =
                          if recorded.length == emitted.length then
                            Right(
                              recorded.indices.toVector
                                .map(i => recorded(i).mapData(_ => emitted(i)))
                            )
                          else decodeStoredBatch(recorded)
                        storedEventsResult match
                          case Left(err) => Future.successful(Left(err))
                          case Right(storedEvents) =>
                            val snapFuture: Future[Either[EventStoreError, Unit]] =
                              (snapshots, appendResult.nextExpectedVersion) match
                                case (Some(cfg), Some(newVer)) =>
                                  cfg.maybeSave(streamId, loadedSnapVersion, newVer, newState)
                                case _ => Future.successful(Right(()))
                            snapFuture.map(
                              _.map(_ => CommandOutcome.Accepted(newState, storedEvents))
                            )
                    }
        }

    attempt(1)

  private def encodeBatch(
      emitted: Vector[E],
      metadata: EventMetadata
  ): Either[EventStoreError, Vector[ProposedEvent]] =
    val out = Vector.newBuilder[ProposedEvent]
    var i = 0
    while i < emitted.length do
      codec.encode(emitted(i)) match
        case Left(ce) => return Left(EventStoreError.CodecError(ce))
        case Right(encoded) =>
          out += encoded.toProposedEvent(idGenerator.next(), metadata)
      i += 1
    Right(out.result())

  private def decodeStoredBatch(
      recorded: Vector[StoredEvent[Payload]]
  ): Either[EventStoreError, Vector[StoredEvent[E]]] =
    val out = Vector.newBuilder[StoredEvent[E]]
    var i = 0
    while i < recorded.length do
      codec.decodeStored(recorded(i)) match
        case Left(ce) => return Left(EventStoreError.CodecError(ce))
        case Right(ev) => out += ev
      i += 1
    Right(out.result())

object DeciderRunner:
  def apply[C, S, E, R](
      store: EventStore,
      decider: Decider[C, S, E, R],
      codec: EventCodec[E],
      idGenerator: IdGenerator,
      upcaster: Option[Upcaster] = None,
      streamType: Option[StreamType] = None,
      readBatchSize: Option[BatchSize] = None,
      retryPolicy: RetryPolicy = RetryPolicy.default,
      snapshots: Option[SnapshotConfig[S]] = None
  ): DeciderRunner[C, S, E, R] =
    val effectiveCodec = upcaster.fold(codec)(codec.withUpcaster)
    new DeciderRunner(
      store,
      decider,
      effectiveCodec,
      idGenerator,
      streamType,
      readBatchSize,
      retryPolicy,
      snapshots
    )

final class CatchUpRunner[E] private (
    private val store: EventStore,
    private val checkpoints: CheckpointStore,
    val projectionName: ProjectionName,
    val batchSize: BatchSize,
    val streamType: Option[StreamType],
    private val codec: EventCodec[E],
    private val handler: ProjectionHandler[E]
):
  def catchUpOnce()(using ExecutionContext): Future[Either[EventStoreError, CatchUpSummary]] =
    checkpoints.load(projectionName).flatMap {
      case Left(err) => Future.successful(Left(err))
      case Right(lastPos) =>
        val opts = ReadAllOptions.default
          .withAfterPosition(lastPos)
          .withStreamType(streamType)
          .withBatchSize(Some(batchSize))
        store.readAll(opts).flatMap {
          case Left(err) => Future.successful(Left(err))
          case Right(rawBatch) if rawBatch.isEmpty =>
            Future.successful(Right(CatchUpSummary(0, lastPos)))
          case Right(rawBatch) =>
            decodeBatch(rawBatch) match
              case Left(err) => Future.successful(Left(err))
              case Right(decoded) =>
                handler.handle(decoded).flatMap {
                  case Left(err) => Future.successful(Left(err))
                  case Right(()) =>
                    val batchLastPos = decoded.last.globalPosition
                    checkpoints.save(projectionName, batchLastPos).map {
                      case Left(err) => Left(err)
                      case Right(()) => Right(CatchUpSummary(decoded.length, Some(batchLastPos)))
                    }
                }
        }
    }

  def catchUpAll()(using ExecutionContext): Future[Either[EventStoreError, CatchUpSummary]] =
    val pageLimit = batchSize.toInt
    checkpoints.load(projectionName).flatMap {
      case Left(err) => Future.successful(Left(err))
      case Right(initialPos) =>
        def loop(
            lastPos: Option[GlobalPosition],
            totalProcessed: Int
        ): Future[Either[EventStoreError, CatchUpSummary]] =
          val opts = ReadAllOptions.default
            .withAfterPosition(lastPos)
            .withStreamType(streamType)
            .withBatchSize(Some(batchSize))
          store.readAll(opts).flatMap {
            case Left(err) => Future.successful(Left(err))
            case Right(rawBatch) if rawBatch.isEmpty =>
              Future.successful(Right(CatchUpSummary(totalProcessed, lastPos)))
            case Right(rawBatch) =>
              decodeBatch(rawBatch) match
                case Left(err) => Future.successful(Left(err))
                case Right(decoded) =>
                  handler.handle(decoded).flatMap {
                    case Left(err) => Future.successful(Left(err))
                    case Right(()) =>
                      val batchLastPos = decoded.last.globalPosition
                      checkpoints.save(projectionName, batchLastPos).flatMap {
                        case Left(err) => Future.successful(Left(err))
                        case Right(()) =>
                          val nextTotal = totalProcessed + decoded.length
                          if rawBatch.length < pageLimit then
                            Future.successful(Right(CatchUpSummary(nextTotal, Some(batchLastPos))))
                          else loop(Some(batchLastPos), nextTotal)
                      }
                  }
          }
        loop(initialPos, 0)
    }

  private def decodeBatch(
      rawBatch: Vector[StoredEvent[Payload]]
  ): Either[EventStoreError, Vector[StoredEvent[E]]] =
    val out = Vector.newBuilder[StoredEvent[E]]
    var i = 0
    while i < rawBatch.length do
      codec.decodeStored(rawBatch(i)) match
        case Left(ce) => return Left(EventStoreError.CodecError(ce))
        case Right(ev) => out += ev
      i += 1
    Right(out.result())

object CatchUpRunner:
  def apply[E](
      store: EventStore,
      checkpoints: CheckpointStore,
      projectionName: ProjectionName,
      batchSize: BatchSize,
      codec: EventCodec[E],
      handler: ProjectionHandler[E],
      upcaster: Option[Upcaster] = None,
      streamType: Option[StreamType] = None
  ): CatchUpRunner[E] =
    val effectiveCodec = upcaster.fold(codec)(codec.withUpcaster)
    new CatchUpRunner(
      store,
      checkpoints,
      projectionName,
      batchSize,
      streamType,
      effectiveCodec,
      handler
    )
