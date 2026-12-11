package io.github.moonrockz.eventing.testing

import io.github.moonrockz.eventing.{Decider, EventId, Timestamp, TimestampError}

enum BddAssertionError derives CanEqual:
  case EventsMismatch(expected: String, actual: String)
  case UnexpectedEvents(actual: String)
  case UnexpectedRejection(expected: String, actual: String)
  case ExpectedRejection(expected: String, actual: String)
  case RejectionMismatch(expected: String, actual: String)

enum FakeClockError derives CanEqual:
  case NegativeDelta(millis: Long)
  case Overflow(baseMillis: Long, deltaMillis: Long)

enum SequentialIdGeneratorError derives CanEqual:
  case EmptyPrefix(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case PrefixTooLong(input: String, maxLength: Int, actualLength: Int)

final class GivenContext[C, S, E, R] private[testing] (
    private val decider: Decider[C, S, E, R],
    val history: Vector[E],
    val state: S
):
  def when(command: C): WhenResult[S, E, R] =
    val outcome = decider.decide(command, state)
    val stateAfter = outcome match
      case Right(emitted) => decider.foldFrom(state, emitted)
      case Left(_) => state
    new WhenResult(
      stateBefore = state,
      stateAfter = stateAfter,
      isTerminal = decider.isTerminal(stateAfter),
      outcome = outcome
    )

final class WhenResult[S, E, R] private[testing] (
    val stateBefore: S,
    val stateAfter: S,
    val isTerminal: Boolean,
    val outcome: Either[R, Vector[E]]
):
  def emittedEvents: Option[Vector[E]] = outcome.toOption
  def rejection: Option[R] = outcome.left.toOption

  def thenEvents(expected: Seq[E]): Either[BddAssertionError, Unit] =
    val expectedVec = expected.toVector
    outcome match
      case Left(rej) =>
        Left(BddAssertionError.UnexpectedRejection(expectedVec.toString, rej.toString))
      case Right(actual) =>
        if actual == expectedVec then Right(())
        else Left(BddAssertionError.EventsMismatch(expectedVec.toString, actual.toString))

  def thenNoEvents: Either[BddAssertionError, Unit] =
    outcome match
      case Left(rej) =>
        Left(BddAssertionError.UnexpectedRejection("[]", rej.toString))
      case Right(actual) if actual.isEmpty => Right(())
      case Right(actual) =>
        Left(BddAssertionError.UnexpectedEvents(actual.toString))

  def thenRejected(expected: R): Either[BddAssertionError, Unit] =
    outcome match
      case Right(actual) =>
        Left(BddAssertionError.ExpectedRejection(expected.toString, actual.toString))
      case Left(actual) =>
        if actual == expected then Right(())
        else Left(BddAssertionError.RejectionMismatch(expected.toString, actual.toString))

object Bdd:
  def `given`[C, S, E, R](
      decider: Decider[C, S, E, R],
      history: Seq[E] = Seq.empty
  ): GivenContext[C, S, E, R] =
    val vec = history.toVector
    new GivenContext(decider, vec, decider.fold(vec))

  def givenHistory[C, S, E, R](
      decider: Decider[C, S, E, R],
      history: Seq[E] = Seq.empty
  ): GivenContext[C, S, E, R] =
    `given`(decider, history)

final class FakeClock(initial: Timestamp = Timestamp.zero):
  private val lock = new AnyRef
  private var current: Timestamp = initial

  def now: Timestamp = lock.synchronized(current)

  def advance(millis: Long): Either[FakeClockError, Unit] =
    lock.synchronized {
      if millis < 0L then Left(FakeClockError.NegativeDelta(millis))
      else
        current.addMillis(millis) match
          case Right(next) =>
            current = next
            Right(())
          case Left(TimestampError.Overflow(base, delta)) =>
            Left(FakeClockError.Overflow(base, delta))
          case Left(TimestampError.Negative(_)) =>
            Left(FakeClockError.NegativeDelta(millis))
    }

  def clock: io.github.moonrockz.eventing.Clock =
    io.github.moonrockz.eventing.Clock.custom(() => now)

final class SequentialIdGenerator private (val prefix: String):
  private val lock = new AnyRef
  private var counter: Long = 0L

  def generatedCount: Long = lock.synchronized(counter)

  def next(): EventId =
    lock.synchronized {
      counter += 1L
      EventId(s"$prefix-$counter") match
        case Right(id) => id
        case Left(err) =>
          throw new IllegalStateException(s"validated prefix produced invalid EventId: $err")
    }

  def idGenerator: io.github.moonrockz.eventing.IdGenerator =
    io.github.moonrockz.eventing.IdGenerator(() => next())

object SequentialIdGenerator:
  final val MaxPrefixLength: Int = 236

  def default: SequentialIdGenerator = new SequentialIdGenerator("evt")

  def apply(prefix: String = "evt"): Either[SequentialIdGeneratorError, SequentialIdGenerator] =
    validatePrefix(prefix).map(new SequentialIdGenerator(_))

  private def validatePrefix(prefix: String): Either[SequentialIdGeneratorError, String] =
    val len = prefix.length
    var i = 0
    var hasNonWs = false
    var firstCp = -1
    var lastCp = -1
    var hasCtrl = false
    while i < len do
      val cp = prefix.codePointAt(i)
      if firstCp == -1 then firstCp = cp
      lastCp = cp
      if !isMoonBitWhitespace(cp) then hasNonWs = true
      if (cp >= 0x00 && cp <= 0x1f) || cp == 0x7f then hasCtrl = true
      i += Character.charCount(cp)

    if !hasNonWs then Left(SequentialIdGeneratorError.EmptyPrefix(prefix))
    else if isMoonBitWhitespace(firstCp) || isMoonBitWhitespace(lastCp) then
      Left(SequentialIdGeneratorError.SurroundingWhitespace(prefix))
    else if hasCtrl then Left(SequentialIdGeneratorError.ControlCharacter(prefix))
    else if len > MaxPrefixLength then
      Left(SequentialIdGeneratorError.PrefixTooLong(prefix, MaxPrefixLength, len))
    else Right(prefix)

  private def isMoonBitWhitespace(cp: Int): Boolean =
    if cp <= 0x20 then cp == ' '.toInt || (cp >= 0x09 && cp <= 0x0d)
    else
      cp == 0x0085 || cp == 0x00a0 || cp == 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 ||
      cp == 0x202f || cp == 0x205f || cp == 0x3000
