package io.github.moonrockz.eventing

import scala.concurrent.{ExecutionContext, Future, Promise}
import scala.util.Try

import UnicodeWhitespace.Violation

opaque type StreamId = String
object StreamId:
  def apply(raw: String): Either[StreamIdError, StreamId] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => StreamIdError.Empty(raw)
      case Violation.SurroundingWhitespace => StreamIdError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => StreamIdError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => StreamIdError.TooLong(raw, max, actual)
    }

  private[eventing] def unsafe(raw: String): StreamId = raw

  given CanEqual[StreamId, StreamId] = CanEqual.derived
  given Ordering[StreamId] = Ordering.String

  extension (self: StreamId) def asString: String = self

opaque type StreamType = String
object StreamType:
  def apply(raw: String): Either[StreamTypeError, StreamType] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => StreamTypeError.Empty(raw)
      case Violation.SurroundingWhitespace => StreamTypeError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => StreamTypeError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => StreamTypeError.TooLong(raw, max, actual)
    }

  given CanEqual[StreamType, StreamType] = CanEqual.derived
  given Ordering[StreamType] = Ordering.String

  extension (self: StreamType) def asString: String = self

opaque type EventId = String
object EventId:
  def apply(raw: String): Either[EventIdError, EventId] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => EventIdError.Empty(raw)
      case Violation.SurroundingWhitespace => EventIdError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => EventIdError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => EventIdError.TooLong(raw, max, actual)
    }

  private[eventing] def unsafe(raw: String): EventId = raw

  given CanEqual[EventId, EventId] = CanEqual.derived
  given Ordering[EventId] = Ordering.String

  extension (self: EventId) def asString: String = self

opaque type EventType = String
object EventType:
  def apply(raw: String): Either[EventTypeError, EventType] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => EventTypeError.Empty(raw)
      case Violation.SurroundingWhitespace => EventTypeError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => EventTypeError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => EventTypeError.TooLong(raw, max, actual)
    }

  given CanEqual[EventType, EventType] = CanEqual.derived
  given Ordering[EventType] = Ordering.String

  extension (self: EventType) def asString: String = self

opaque type ContentType = String
object ContentType:
  def apply(raw: String): Either[ContentTypeError, ContentType] =
    UnicodeWhitespace.parseIdentifierText(raw) match
      case Left(Violation.Empty) => Left(ContentTypeError.Empty(raw))
      case Left(Violation.SurroundingWhitespace) =>
        Left(ContentTypeError.SurroundingWhitespace(raw))
      case Left(Violation.ControlCharacter) => Left(ContentTypeError.ControlCharacter(raw))
      case Left(Violation.TooLong(max, actual)) =>
        Left(ContentTypeError.TooLong(raw, max, actual))
      case Right(value) =>
        var slashCount = 0
        var beforeSlashLen = 0
        var afterSlashLen = 0
        var i = 0
        val len = value.length
        var valid = true
        while i < len && valid do
          val cp = value.codePointAt(i)
          if UnicodeWhitespace.isMoonBitWhitespace(cp) then valid = false
          else if cp == '/'.toInt then slashCount += 1
          else if slashCount == 0 then beforeSlashLen += 1
          else afterSlashLen += 1
          i += Character.charCount(cp)
        if valid && slashCount == 1 && beforeSlashLen > 0 && afterSlashLen > 0 then Right(value)
        else Left(ContentTypeError.InvalidFormat(raw))

  given CanEqual[ContentType, ContentType] = CanEqual.derived
  given Ordering[ContentType] = Ordering.String

  extension (self: ContentType) def asString: String = self

opaque type CorrelationId = String
object CorrelationId:
  def apply(raw: String): Either[CorrelationIdError, CorrelationId] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => CorrelationIdError.Empty(raw)
      case Violation.SurroundingWhitespace => CorrelationIdError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => CorrelationIdError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => CorrelationIdError.TooLong(raw, max, actual)
    }

  given CanEqual[CorrelationId, CorrelationId] = CanEqual.derived
  given Ordering[CorrelationId] = Ordering.String

  extension (self: CorrelationId) def asString: String = self

opaque type CausationId = String
object CausationId:
  def apply(raw: String): Either[CausationIdError, CausationId] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => CausationIdError.Empty(raw)
      case Violation.SurroundingWhitespace => CausationIdError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => CausationIdError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => CausationIdError.TooLong(raw, max, actual)
    }

  given CanEqual[CausationId, CausationId] = CanEqual.derived
  given Ordering[CausationId] = Ordering.String

  extension (self: CausationId) def asString: String = self

opaque type ProjectionName = String
object ProjectionName:
  def apply(raw: String): Either[ProjectionNameError, ProjectionName] =
    UnicodeWhitespace.parseIdentifierText(raw).left.map {
      case Violation.Empty => ProjectionNameError.Empty(raw)
      case Violation.SurroundingWhitespace => ProjectionNameError.SurroundingWhitespace(raw)
      case Violation.ControlCharacter => ProjectionNameError.ControlCharacter(raw)
      case Violation.TooLong(max, actual) => ProjectionNameError.TooLong(raw, max, actual)
    }

  given CanEqual[ProjectionName, ProjectionName] = CanEqual.derived
  given Ordering[ProjectionName] = Ordering.String

  extension (self: ProjectionName) def asString: String = self

opaque type StreamVersion = Long
object StreamVersion:
  val first: StreamVersion = 1L

  def apply(value: Long): Either[StreamVersionError, StreamVersion] =
    if value <= 0L then Left(StreamVersionError.NonPositive(value)) else Right(value)

  given CanEqual[StreamVersion, StreamVersion] = CanEqual.derived
  given Ordering[StreamVersion] = Ordering.Long

  extension (self: StreamVersion)
    def toLong: Long = self
    def next: Either[OverflowError, StreamVersion] =
      if self == Long.MaxValue then Left(OverflowError.MaxValueExceeded("StreamVersion"))
      else Right(self + 1L)

opaque type GlobalPosition = Long
object GlobalPosition:
  val first: GlobalPosition = 1L

  def apply(value: Long): Either[GlobalPositionError, GlobalPosition] =
    if value <= 0L then Left(GlobalPositionError.NonPositive(value)) else Right(value)

  given CanEqual[GlobalPosition, GlobalPosition] = CanEqual.derived
  given Ordering[GlobalPosition] = Ordering.Long

  extension (self: GlobalPosition)
    def toLong: Long = self
    def next: Either[OverflowError, GlobalPosition] =
      if self == Long.MaxValue then Left(OverflowError.MaxValueExceeded("GlobalPosition"))
      else Right(self + 1L)

opaque type SnapshotVersion = Long
object SnapshotVersion:
  val first: SnapshotVersion = 1L

  def apply(value: Long): Either[SnapshotVersionError, SnapshotVersion] =
    if value <= 0L then Left(SnapshotVersionError.NonPositive(value)) else Right(value)

  given CanEqual[SnapshotVersion, SnapshotVersion] = CanEqual.derived
  given Ordering[SnapshotVersion] = Ordering.Long

  extension (self: SnapshotVersion)
    def toLong: Long = self
    def next: Either[OverflowError, SnapshotVersion] =
      if self == Long.MaxValue then Left(OverflowError.MaxValueExceeded("SnapshotVersion"))
      else Right(self + 1L)

opaque type SchemaVersion = Int
object SchemaVersion:
  val first: SchemaVersion = 1

  def apply(value: Int): Either[SchemaVersionError, SchemaVersion] =
    if value <= 0 then Left(SchemaVersionError.NonPositive(value)) else Right(value)

  given CanEqual[SchemaVersion, SchemaVersion] = CanEqual.derived
  given Ordering[SchemaVersion] = Ordering.Int

  extension (self: SchemaVersion)
    def toInt: Int = self
    def next: Either[OverflowError, SchemaVersion] =
      if self == Int.MaxValue then Left(OverflowError.MaxValueExceeded("SchemaVersion"))
      else Right(self + 1)

opaque type BatchSize = Int
object BatchSize:
  val first: BatchSize = 1

  def apply(value: Int): Either[BatchSizeError, BatchSize] =
    if value <= 0 then Left(BatchSizeError.NonPositive(value)) else Right(value)

  given CanEqual[BatchSize, BatchSize] = CanEqual.derived
  given Ordering[BatchSize] = Ordering.Int

  extension (self: BatchSize)
    def toInt: Int = self
    def next: Either[OverflowError, BatchSize] =
      if self == Int.MaxValue then Left(OverflowError.MaxValueExceeded("BatchSize"))
      else Right(self + 1)

opaque type RetryPolicy = Int
object RetryPolicy:
  val noRetry: RetryPolicy = 1
  val default: RetryPolicy = 3

  def apply(maxAttempts: Int): Either[RetryPolicyError, RetryPolicy] =
    if maxAttempts <= 0 then Left(RetryPolicyError.NonPositiveMaxAttempts(maxAttempts))
    else Right(maxAttempts)

  given CanEqual[RetryPolicy, RetryPolicy] = CanEqual.derived
  given Ordering[RetryPolicy] = Ordering.Int

  extension (self: RetryPolicy) def maxAttempts: Int = self

opaque type Timestamp = Long
object Timestamp:
  val zero: Timestamp = 0L

  def apply(epochMillis: Long): Either[TimestampError, Timestamp] =
    if epochMillis < 0L then Left(TimestampError.Negative(epochMillis)) else Right(epochMillis)

  def nowSystem(): Timestamp =
    val millis = System.currentTimeMillis()
    if millis < 0L then 0L else millis

  given CanEqual[Timestamp, Timestamp] = CanEqual.derived
  given Ordering[Timestamp] = Ordering.Long

  extension (self: Timestamp)
    def epochMillis: Long = self
    def addMillis(deltaMillis: Long): Either[TimestampError, Timestamp] =
      if deltaMillis > 0L && self > Long.MaxValue - deltaMillis then
        Left(TimestampError.Overflow(self, deltaMillis))
      else
        val next = self + deltaMillis
        if next < 0L then Left(TimestampError.Negative(next))
        else Right(next)

sealed trait Clock:
  def now(): Timestamp

object Clock:
  case object SystemClock extends Clock:
    override def now(): Timestamp = Timestamp.nowSystem()

  final case class FixedClock(timestamp: Timestamp) extends Clock:
    override def now(): Timestamp = timestamp

  final class CustomClock(private val supplier: () => Timestamp) extends Clock:
    override def now(): Timestamp = supplier()

  val system: Clock = SystemClock
  def fixed(timestamp: Timestamp): Clock = FixedClock(timestamp)
  def custom(nowFn: () => Timestamp): Clock = new CustomClock(nowFn)
  def apply(nowFn: () => Timestamp): Clock = new CustomClock(nowFn)

/** Per-store serializer for durable adapters using `Clock.custom`.
  *
  * For `Clock.system` and `Clock.fixed`, executes immediately without serialization or host
  * sampling. For `Clock.custom`, serializes writes via a promise chain, samples `clock.now()`
  * inside `Try` before invoking `op`, and fails closed with `Left(EventStoreError.StorageError(_))`
  * if the custom clock throws.
  */
final class ClockWriteCoordinator(val clock: Clock):
  private val lock = new AnyRef
  private var tail: Future[Unit] = Future.unit

  def isCustom: Boolean = clock match
    case _: Clock.CustomClock => true
    case _ => false

  def sampleFailClosed(): Either[EventStoreError, Option[Timestamp]] =
    clock match
      case c: Clock.CustomClock =>
        Try(c.now()).toEither match
          case Right(ts) => Right(Some(ts))
          case Left(err) =>
            val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
            Left(EventStoreError.StorageError(s"custom clock threw: $msg"))
      case _ => Right(None)

  def runSerialized[A](
      op: Option[Timestamp] => Future[Either[EventStoreError, A]]
  )(using ec: ExecutionContext): Future[Either[EventStoreError, A]] =
    clock match
      case _: Clock.CustomClock =>
        val done = Promise[Unit]()
        val prev = lock.synchronized {
          val p = tail
          tail = done.future
          p
        }
        val result = prev.flatMap { _ =>
          sampleFailClosed() match
            case Left(err) => Future.successful(Left(err))
            case Right(ts) =>
              try op(ts)
              catch
                case err: Throwable =>
                  val msg =
                    Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                  Future.successful(Left(EventStoreError.StorageError(msg)))
        }
        result.onComplete(_ => done.trySuccess(()))
        result
      case _ =>
        op(None)

final class IdGenerator private (private val nextFn: () => EventId):
  def next(): EventId = nextFn()

object IdGenerator:
  def apply(nextFn: () => EventId): IdGenerator = new IdGenerator(nextFn)
  def fixed(eventId: EventId): IdGenerator = new IdGenerator(() => eventId)
