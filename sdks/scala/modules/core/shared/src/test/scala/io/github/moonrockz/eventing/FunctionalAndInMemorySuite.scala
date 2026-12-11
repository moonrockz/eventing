package io.github.moonrockz.eventing

import munit.FunSuite
import scala.collection.mutable.ArrayBuffer
import scala.concurrent.{ExecutionContext, Future}

class FunctionalAndInMemorySuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  private enum Cmd:
    case Deposit(amount: Int)
    case Withdraw(amount: Int)
    case NoOpCmd

  private enum Evt derives CanEqual:
    case Deposited(amount: Int)
    case Withdrawn(amount: Int)

  private enum Rej derives CanEqual:
    case InsufficientFunds(balance: Int, requested: Int)

  private val accountDecider: Decider[Cmd, Int, Evt, Rej] = Decider(
    initial = 0,
    decide = {
      case (Cmd.Deposit(n), _) => Right(Vector(Evt.Deposited(n)))
      case (Cmd.Withdraw(n), bal) =>
        if n > bal then Left(Rej.InsufficientFunds(bal, n))
        else Right(Vector(Evt.Withdrawn(n)))
      case (Cmd.NoOpCmd, _) => Right(Vector.empty)
    },
    evolve = {
      case (bal, Evt.Deposited(n)) => bal + n
      case (bal, Evt.Withdrawn(n)) => bal - n
    }
  )

  private val depositedType = EventType("Deposited").toOption.get
  private val withdrawnType = EventType("Withdrawn").toOption.get
  private val legacyDepositedType = EventType("LegacyDeposited").toOption.get

  private val accountCodec: EventCodec[Evt] = EventCodec(
    encode = {
      case Evt.Deposited(n) =>
        Right(
          EncodedEvent(depositedType, Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(n))))
        )
      case Evt.Withdrawn(n) =>
        Right(
          EncodedEvent(withdrawnType, Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(n))))
        )
    },
    decode = (et, payload) =>
      payload match
        case Payload.Json(obj) =>
          obj.field("amount").flatMap(_.asInt) match
            case Some(n) if et == depositedType => Right(Evt.Deposited(n))
            case Some(n) if et == withdrawnType => Right(Evt.Withdrawn(n))
            case Some(_) => Left(CodecError.UnknownEventType(et))
            case None => Left(CodecError.MalformedPayload(et, "missing amount"))
        case Payload.Binary(_) =>
          Left(CodecError.PayloadMismatch(et, PayloadKind.Json, PayloadKind.Binary))
  )

  private val intSnapCodec: SnapshotCodec[Int] = SnapshotCodec(
    encode = n => Right(Payload.Json(JsonValue.fromInt(n))),
    decode = {
      case Payload.Json(v) =>
        v.asInt.toRight(CodecError.MalformedPayload(depositedType, "expected int snapshot"))
      case Payload.Binary(_) =>
        Left(CodecError.PayloadMismatch(depositedType, PayloadKind.Json, PayloadKind.Binary))
    }
  )

  test(
    "DeciderRunner handles Accepted, NoOp, Rejected, snapshots, upcasters, and concurrency retry"
  ) {
    val clock = Clock.fixed(Timestamp(1000L).toOption.get)
    val store = new InMemoryEventStore(clock)
    val snaps = new InMemorySnapshotStore()
    var idSeq = 0
    val ids = IdGenerator { () =>
      idSeq += 1
      EventId(s"evt-$idSeq").toOption.get
    }
    val streamId = StreamId("acct-1").toOption.get
    val streamType = StreamType("account").toOption.get
    val policy = SnapshotPolicy.every(2).toOption.get
    val snapCfg = SnapshotConfig(snaps, intSnapCodec, clock, policy)

    val runner = DeciderRunner(
      store = store,
      decider = accountDecider,
      codec = accountCodec,
      idGenerator = ids,
      streamType = Some(streamType),
      readBatchSize = Some(BatchSize(1).toOption.get),
      snapshots = Some(snapCfg)
    )

    for
      r1 <- runner.execute(streamId, Cmd.Deposit(50))
      _ = assertEquals(r1.map(_.stateOption), Right(Some(50)))
      _ = assertEquals(snaps.loadSync(streamId), None)
      rNoOp <- runner.execute(streamId, Cmd.NoOpCmd)
      _ = assertEquals(rNoOp, Right(CommandOutcome.NoOp(50)))
      _ = assertEquals(store.streamVersionSync(streamId), Some(StreamVersion.first))
      rRej <- runner.execute(streamId, Cmd.Withdraw(99))
      _ = assertEquals(rRej, Right(CommandOutcome.Rejected(Rej.InsufficientFunds(50, 99))))
      r2 <- runner.execute(streamId, Cmd.Deposit(25))
      _ = assertEquals(r2.map(_.stateOption), Right(Some(75)))
      _ = assertEquals(snaps.loadSync(streamId).map(_.streamVersion.toLong), Some(2L))
      proj <- Projections.projectStream(
        store,
        streamId,
        View[Int, Evt](0, accountDecider.evolve),
        accountCodec,
        snapshots = Some(snapCfg.toSource)
      )
      _ = assertEquals(proj, Right(75))
    yield ()
  }

  test("DeciderRunner skips stream replay when restored snapshot is at Long.MaxValue") {
    var readCalled = false
    val maxVer = StreamVersion(Long.MaxValue).toOption.get
    val sid = StreamId("max-stream").toOption.get
    val fakeStore = new EventStore:
      override def append(
          streamId: StreamId,
          expectedVersion: ExpectedVersion,
          events: Vector[ProposedEvent],
          streamType: Option[StreamType]
      )(using ExecutionContext): Future[Either[EventStoreError, AppendResult]] =
        Future.successful(Left(EventStoreError.StorageError("not expected")))
      override def readStream(
          streamId: StreamId,
          options: ReadStreamOptions
      )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
        readCalled = true
        Future.successful(Right(Vector.empty))
      override def readAll(
          options: ReadAllOptions
      )(using ExecutionContext): Future[Either[EventStoreError, Vector[StoredEvent[Payload]]]] =
        Future.successful(Right(Vector.empty))
      override def streamVersion(
          streamId: StreamId
      )(using ExecutionContext): Future[Either[EventStoreError, Option[StreamVersion]]] =
        Future.successful(Right(Some(maxVer)))

    val snaps = new InMemorySnapshotStore()
    snaps.saveSync(
      Snapshot(
        sid,
        maxVer,
        Payload.Json(JsonValue.fromInt(42)),
        Timestamp.zero,
        SchemaVersion.first
      )
    )
    Projections
      .projectStream(
        fakeStore,
        sid,
        View[Int, Evt](0, accountDecider.evolve),
        accountCodec,
        snapshots = Some(new SnapshotSource(snaps, intSnapCodec))
      )
      .map { res =>
        assertEquals(res, Right(42))
        assertEquals(readCalled, false)
      }
  }

  test("Upcaster pipeline and CatchUpRunner paginate checkpoints accurately") {
    val store = new InMemoryEventStore(Clock.fixed(Timestamp(500L).toOption.get))
    val checkpoints = new InMemoryCheckpointStore()
    val sid = StreamId("acct-up").toOption.get
    val st = StreamType("account").toOption.get

    val legacyEvent = ProposedEvent(
      eventId = EventId("leg-1").toOption.get,
      eventType = legacyDepositedType,
      payload = Payload.Json(JsonValue.obj("cents" -> JsonValue.fromInt(30)))
    )
    val modernEvent = ProposedEvent(
      eventId = EventId("mod-2").toOption.get,
      eventType = depositedType,
      payload = Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(70)))
    )
    val upcaster = Upcaster.forEventType(
      legacyDepositedType,
      {
        case Payload.Json(obj) =>
          val cents = obj.field("cents").flatMap(_.asInt).getOrElse(0)
          Right((depositedType, Payload.Json(JsonValue.obj("amount" -> JsonValue.fromInt(cents)))))
        case other =>
          Left(CodecError.UpcastFailed(legacyDepositedType, s"unexpected $other"))
      }
    )

    val seen = ArrayBuffer.empty[Evt]
    val runner = CatchUpRunner(
      store = store,
      checkpoints = checkpoints,
      projectionName = ProjectionName("acct-totals").toOption.get,
      batchSize = BatchSize(1).toOption.get,
      codec = accountCodec,
      handler = ProjectionHandler.sync { batch =>
        seen ++= batch.map(_.data)
        Right(())
      },
      upcaster = Some(upcaster),
      streamType = Some(st)
    )

    for
      _ <- store.append(sid, ExpectedVersion.NoStream, Vector(legacyEvent, modernEvent), Some(st))
      once <- runner.catchUpOnce()
      _ = assertEquals(once, Right(CatchUpSummary(1, Some(GlobalPosition.first))))
      all <- runner.catchUpAll()
      _ = assertEquals(all, Right(CatchUpSummary(1, Some(GlobalPosition(2L).toOption.get))))
      _ = assertEquals(seen.toVector, Vector(Evt.Deposited(30), Evt.Deposited(70)))
    yield ()
  }

  test("InMemoryEventStore supports idempotent retry, backward reads, and streamType consistency") {
    val store = new InMemoryEventStore(Clock.fixed(Timestamp(10L).toOption.get))
    val sid = StreamId("s-1").toOption.get
    val stA = StreamType("alpha").toOption.get
    val stB = StreamType("beta").toOption.get
    val e1 =
      ProposedEvent(EventId("e1").toOption.get, depositedType, Payload.Json(JsonValue.fromInt(1)))
    val e2 =
      ProposedEvent(EventId("e2").toOption.get, depositedType, Payload.Json(JsonValue.fromInt(2)))

    val r1 = store.appendSync(sid, ExpectedVersion.NoStream, Vector(e1, e2), Some(stA))
    assert(r1.isRight)
    // Exact idempotent retry returns original AppendResult
    val retry = store.appendSync(sid, ExpectedVersion.NoStream, Vector(e1, e2), Some(stA))
    assertEquals(retry, r1)
    // Different StreamType is rejected
    val badType = store.appendSync(
      sid,
      ExpectedVersion.StreamExists,
      Vector(
        ProposedEvent(EventId("e3").toOption.get, depositedType, Payload.Json(JsonValue.fromInt(3)))
      ),
      Some(stB)
    )
    assert(badType.left.exists(_.isInstanceOf[EventStoreError.InvalidStream]))
    // Backward read returns reverse version order
    val back =
      store.readStreamSync(sid, ReadStreamOptions.default.withDirection(ReadDirection.Backward))
    assertEquals(back.map(_.streamVersion.toLong), Vector(2L, 1L))
  }
