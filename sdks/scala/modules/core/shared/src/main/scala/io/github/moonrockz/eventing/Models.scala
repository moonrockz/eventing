package io.github.moonrockz.eventing

import scala.annotation.targetName
import scala.collection.immutable.ListMap

enum ReadDirection derives CanEqual:
  case Forward
  case Backward

enum ExpectedVersion derives CanEqual:
  case Any
  case NoStream
  case StreamExists
  case Exact(version: StreamVersion)

  def matches(actual: Option[StreamVersion]): Boolean = this match
    case ExpectedVersion.Any => true
    case ExpectedVersion.NoStream => actual.isEmpty
    case ExpectedVersion.StreamExists => actual.isDefined
    case ExpectedVersion.Exact(expected) => actual.contains(expected)

enum PayloadKind derives CanEqual:
  case Json
  case Binary

final class BinaryPayload private (
    val bytes: IArray[Byte],
    val contentType: ContentType
) derives CanEqual:
  def length: Int = bytes.length
  def isEmpty: Boolean = bytes.isEmpty
  def toByteArray: Array[Byte] = IArray.genericWrapArray(bytes).toArray

  override def equals(that: Any): Boolean = that match
    case other: BinaryPayload =>
      if this eq other then true
      else if contentType != other.contentType || bytes.length != other.bytes.length then false
      else
        var i = 0
        var same = true
        while i < bytes.length && same do
          if bytes(i) != other.bytes(i) then same = false
          i += 1
        same
    case _ => false

  override def hashCode(): Int =
    var h = 1
    var i = 0
    while i < bytes.length do
      h = 31 * h + bytes(i)
      i += 1
    31 * contentType.hashCode + h

  override def toString: String =
    s"BinaryPayload(length=${bytes.length}, contentType=${contentType.asString})"

object BinaryPayload:
  def fromBytes(bytes: Array[Byte], contentType: ContentType): BinaryPayload =
    new BinaryPayload(IArray.unsafeFromArray(bytes.clone()), contentType)

  def fromIArray(bytes: IArray[Byte], contentType: ContentType): BinaryPayload =
    new BinaryPayload(bytes, contentType)

enum Payload derives CanEqual:
  case Json(value: JsonValue)
  case Binary(payload: BinaryPayload)

  def kind: PayloadKind = this match
    case Payload.Json(_) => PayloadKind.Json
    case Payload.Binary(_) => PayloadKind.Binary

object Payload:
  def binary(bytes: Array[Byte], contentType: ContentType): Payload =
    Payload.Binary(BinaryPayload.fromBytes(bytes, contentType))

  @targetName("binaryIArray")
  def binary(bytes: IArray[Byte], contentType: ContentType): Payload =
    Payload.Binary(BinaryPayload.fromIArray(bytes, contentType))

final case class EventMetadata private (
    correlationId: Option[CorrelationId],
    causationId: Option[CausationId],
    custom: ListMap[String, String]
) derives CanEqual:
  def entries: Vector[(String, String)] = custom.toVector
  def get(key: String): Option[String] = custom.get(key)
  def contains(key: String): Boolean = custom.contains(key)
  def withCorrelationId(id: Option[CorrelationId]): EventMetadata =
    copy(correlationId = id)
  def withCausationId(id: Option[CausationId]): EventMetadata =
    copy(causationId = id)
  def withCustom(key: String, value: String): EventMetadata =
    copy(custom = custom.updated(key, value))
  def withoutCustom(key: String): EventMetadata =
    copy(custom = custom.removed(key))

object EventMetadata:
  val empty: EventMetadata = EventMetadata(None, None, ListMap.empty)

  def apply(
      correlationId: Option[CorrelationId] = None,
      causationId: Option[CausationId] = None,
      custom: IterableOnce[(String, String)] = Iterable.empty
  ): EventMetadata =
    new EventMetadata(correlationId, causationId, ListMap.from(custom))

final case class EncodedEvent(
    eventType: EventType,
    payload: Payload,
    schemaVersion: SchemaVersion = SchemaVersion.first
) derives CanEqual:
  def toProposedEvent(
      eventId: EventId,
      metadata: EventMetadata = EventMetadata.empty
  ): ProposedEvent =
    ProposedEvent(
      eventId = eventId,
      eventType = eventType,
      payload = payload,
      schemaVersion = schemaVersion,
      metadata = metadata
    )

final case class ProposedEvent(
    eventId: EventId,
    eventType: EventType,
    payload: Payload,
    schemaVersion: SchemaVersion = SchemaVersion.first,
    metadata: EventMetadata = EventMetadata.empty
) derives CanEqual

final case class StoredEvent[+E](
    eventId: EventId,
    streamId: StreamId,
    streamType: Option[StreamType],
    streamVersion: StreamVersion,
    globalPosition: GlobalPosition,
    eventType: EventType,
    schemaVersion: SchemaVersion,
    recordedAt: Timestamp,
    metadata: EventMetadata,
    data: E
) derives CanEqual:
  def mapData[U](f: E => U): StoredEvent[U] =
    copy(data = f(data))

final case class AppendResult(
    streamId: StreamId,
    nextExpectedVersion: Option[StreamVersion],
    lastGlobalPosition: Option[GlobalPosition],
    recordedEvents: Vector[StoredEvent[Payload]]
) derives CanEqual

final case class ReadStreamOptions(
    fromVersion: Option[StreamVersion] = None,
    direction: ReadDirection = ReadDirection.Forward,
    batchSize: Option[BatchSize] = None
) derives CanEqual:
  def withFromVersion(version: Option[StreamVersion]): ReadStreamOptions =
    copy(fromVersion = version)
  def withDirection(dir: ReadDirection): ReadStreamOptions =
    copy(direction = dir)
  def withBatchSize(size: Option[BatchSize]): ReadStreamOptions =
    copy(batchSize = size)

object ReadStreamOptions:
  val default: ReadStreamOptions = ReadStreamOptions()

final case class ReadAllOptions(
    afterPosition: Option[GlobalPosition] = None,
    streamType: Option[StreamType] = None,
    batchSize: Option[BatchSize] = None
) derives CanEqual:
  def withAfterPosition(position: Option[GlobalPosition]): ReadAllOptions =
    copy(afterPosition = position)
  def withStreamType(st: Option[StreamType]): ReadAllOptions =
    copy(streamType = st)
  def withBatchSize(size: Option[BatchSize]): ReadAllOptions =
    copy(batchSize = size)

object ReadAllOptions:
  val default: ReadAllOptions = ReadAllOptions()

final case class Snapshot(
    streamId: StreamId,
    streamVersion: StreamVersion,
    payload: Payload,
    recordedAt: Timestamp,
    schemaVersion: SchemaVersion = SchemaVersion.first
) derives CanEqual

sealed abstract class SnapshotPolicy private () derives CanEqual:
  def interval: Option[Int] = this match
    case SnapshotPolicy.Never => None
    case SnapshotPolicy.EveryEvents(n) => Some(n)

  def shouldSnapshot(
      previousSnapshotVersion: Option[StreamVersion],
      newVersion: StreamVersion
  ): Boolean = this match
    case SnapshotPolicy.Never => false
    case SnapshotPolicy.EveryEvents(n) =>
      val base = previousSnapshotVersion.map(_.toLong).getOrElse(0L)
      val current = newVersion.toLong
      current > base && (current - base) >= n.toLong

object SnapshotPolicy:
  private case object Never extends SnapshotPolicy
  private final case class EveryEvents(n: Int) extends SnapshotPolicy

  val never: SnapshotPolicy = Never
  val always: SnapshotPolicy = EveryEvents(1)

  def every(interval: Int): Either[SnapshotPolicyError, SnapshotPolicy] =
    if interval <= 0 then Left(SnapshotPolicyError.NonPositiveInterval(interval))
    else Right(EveryEvents(interval))

enum CommandOutcome[+S, +E, +R] derives CanEqual:
  case Accepted(state: S, events: Vector[StoredEvent[E]])
  case NoOp(state: S)
  case Rejected(rejection: R)

  def isAccepted: Boolean = this match
    case CommandOutcome.Accepted(_, _) => true
    case _ => false

  def isNoOp: Boolean = this match
    case CommandOutcome.NoOp(_) => true
    case _ => false

  def isRejected: Boolean = this match
    case CommandOutcome.Rejected(_) => true
    case _ => false

  def stateOption: Option[S] = this match
    case CommandOutcome.Accepted(s, _) => Some(s)
    case CommandOutcome.NoOp(s) => Some(s)
    case CommandOutcome.Rejected(_) => None

  def eventsVector: Vector[StoredEvent[E]] = this match
    case CommandOutcome.Accepted(_, evs) => evs
    case _ => Vector.empty

  def rejectionOption: Option[R] = this match
    case CommandOutcome.Rejected(r) => Some(r)
    case _ => None

final case class CatchUpSummary(
    eventsProcessed: Int,
    lastPosition: Option[GlobalPosition]
) derives CanEqual
