package io.github.moonrockz.eventing

enum StreamIdError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum StreamTypeError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum EventIdError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum EventTypeError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum ContentTypeError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)
  case InvalidFormat(input: String)

enum CorrelationIdError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum CausationIdError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum ProjectionNameError derives CanEqual:
  case Empty(input: String)
  case SurroundingWhitespace(input: String)
  case ControlCharacter(input: String)
  case TooLong(input: String, maxLength: Int, actualLength: Int)

enum StreamVersionError derives CanEqual:
  case NonPositive(value: Long)

enum GlobalPositionError derives CanEqual:
  case NonPositive(value: Long)

enum SnapshotVersionError derives CanEqual:
  case NonPositive(value: Long)

enum SchemaVersionError derives CanEqual:
  case NonPositive(value: Int)

enum BatchSizeError derives CanEqual:
  case NonPositive(value: Int)

enum RetryPolicyError derives CanEqual:
  case NonPositiveMaxAttempts(maxAttempts: Int)

enum SnapshotPolicyError derives CanEqual:
  case NonPositiveInterval(interval: Int)

enum TimestampError derives CanEqual:
  case Negative(epochMillis: Long)
  case Overflow(baseMillis: Long, deltaMillis: Long)

enum OverflowError derives CanEqual:
  case MaxValueExceeded(typeName: String)

enum CodecError derives CanEqual:
  case UnknownEventType(eventType: EventType)
  case PayloadMismatch(eventType: EventType, expected: PayloadKind, actual: PayloadKind)
  case MalformedPayload(eventType: EventType, reason: String)
  case EncodeFailed(reason: String)
  case UpcastFailed(eventType: EventType, reason: String)

enum EventStoreError derives CanEqual:
  case ConcurrencyConflict(
      streamId: StreamId,
      expected: ExpectedVersion,
      actual: Option[StreamVersion]
  )
  case DuplicateEventId(streamId: StreamId, eventId: EventId)
  case CodecError(error: io.github.moonrockz.eventing.CodecError)
  case InvalidStream(streamId: StreamId, reason: String)
  case StorageError(reason: String)
