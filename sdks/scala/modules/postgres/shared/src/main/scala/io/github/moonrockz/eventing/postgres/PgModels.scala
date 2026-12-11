package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*

import java.nio.charset.StandardCharsets
import java.util.Arrays
import scala.collection.mutable.ArrayBuffer

enum PgIdentifierField derives CanEqual:
  case Schema
  case Prefix
  case Channel

enum PgConfigError derives CanEqual:
  case EmptyIdentifier(field: PgIdentifierField, input: String)
  case IdentifierTooLong(
      field: PgIdentifierField,
      input: String,
      maxBytes: Int,
      actualBytes: Int
  )
  case InvalidIdentifierStart(field: PgIdentifierField, input: String)
  case InvalidIdentifierCharacter(field: PgIdentifierField, input: String, ch: Char)
  case NonPositiveDuration(millis: Long)
  case NonPositiveCallbackTimeout(millis: Int)
  case NegativeMinConnections(minConnections: Int)
  case NonPositiveMaxConnections(maxConnections: Int)
  case MinExceedsMaxConnections(minConnections: Int, maxConnections: Int)

enum PgConnectionField derives CanEqual:
  case Host
  case User
  case Database

enum PgConnectionConfigError derives CanEqual:
  case EmptyField(field: PgConnectionField, input: String)
  case SurroundingWhitespace(field: PgConnectionField, input: String)
  case ControlCharacter(field: PgConnectionField, input: String, ch: Char)
  case InvalidPort(port: Int)

enum PgSnapshotError derives CanEqual:
  case EmptyXid(input: String)
  case InvalidXid(input: String)
  case ZeroXid
  case XminExceedsXmax(xmin: PgXid8, xmax: PgXid8)

enum SqlStateError derives CanEqual:
  case InvalidLength(input: String, actualLength: Int)
  case InvalidCharacter(input: String, ch: Char)

enum EventNotificationError derives CanEqual:
  case InvalidJson(input: String, reason: String)
  case ExpectedJsonObject(input: String)
  case MissingField(field: String)
  case InvalidFieldType(field: String, expected: String)
  case InvalidStreamId(input: String, error: StreamIdError)
  case InvalidStreamType(input: String, error: StreamTypeError)
  case InvalidGlobalPosition(value: Long, error: GlobalPositionError)
  case InvalidEventCount(value: Int, error: BatchSizeError)

enum PgCoordinatorError derives CanEqual:
  case ConnectionError(reason: String)
  case ServerError(sqlstate: Option[SqlState], reason: String)
  case ProtocolError(reason: String)
  case LeaseAlreadyReleased(lockKey: AdvisoryLockKey)

enum PgListenerError derives CanEqual:
  case ConnectionError(reason: String)
  case ServerError(sqlstate: Option[SqlState], reason: String)
  case ProtocolError(reason: String)
  case InvalidPayload(channel: PgChannelName, payload: String, error: EventNotificationError)
  case ConcurrentWait

private object PgValidation:
  final val MaxIdentifierBytes: Int = 63
  final val MaxTablePrefixBytes: Int = 45
  final val Fnv1aOffsetBasis: Long = 0xcbf29ce484222325L
  final val Fnv1aPrime: Long = 0x00000100000001b3L

  def isAsciiAlphaOrUnderscore(c: Char): Boolean =
    (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_'

  def isAsciiDigit(c: Char): Boolean = c >= '0' && c <= '9'

  def isPgIdentifierChar(c: Char): Boolean =
    isAsciiAlphaOrUnderscore(c) || isAsciiDigit(c)

  def parseIdentifier(
      field: PgIdentifierField,
      text: String,
      maxBytes: Int
  ): Either[PgConfigError, String] =
    if text.isEmpty then Left(PgConfigError.EmptyIdentifier(field, text))
    else
      var i = 0
      while i < text.length do
        val c = text.charAt(i)
        if !isPgIdentifierChar(c) then
          return Left(PgConfigError.InvalidIdentifierCharacter(field, text, c))
        i += 1
      if !isAsciiAlphaOrUnderscore(text.charAt(0)) then
        Left(PgConfigError.InvalidIdentifierStart(field, text))
      else if text.length > maxBytes then
        Left(PgConfigError.IdentifierTooLong(field, text, maxBytes, text.length))
      else Right(text)

  def parseConnectionField(
      field: PgConnectionField,
      text: String
  ): Either[PgConnectionConfigError, String] =
    if text.isEmpty then Left(PgConnectionConfigError.EmptyField(field, text))
    else
      var i = 0
      while i < text.length do
        val c = text.charAt(i)
        val code = c.toInt
        if code <= 31 || code == 127 then
          return Left(PgConnectionConfigError.ControlCharacter(field, text, c))
        i += 1
      val first = text.charAt(0)
      val last = text.charAt(text.length - 1)
      def isAsciiWs(c: Char): Boolean = c == ' ' || (c >= '\t' && c <= '\r')
      if isAsciiWs(first) || isAsciiWs(last) then
        Left(PgConnectionConfigError.SurroundingWhitespace(field, text))
      else Right(text)

  def fnv1aUpdateBytes(hash: Long, bytes: Array[Byte]): Long =
    var acc = hash
    var i = 0
    while i < bytes.length do
      acc = (acc ^ (bytes(i).toLong & 0xffL)) * Fnv1aPrime
      i += 1
    acc

  def fnv1aUpdateByte(hash: Long, b: Byte): Long =
    (hash ^ (b.toLong & 0xffL)) * Fnv1aPrime

opaque type DurationMillis = Long
object DurationMillis:
  def apply(millis: Long): Either[PgConfigError, DurationMillis] =
    if millis <= 0L then Left(PgConfigError.NonPositiveDuration(millis))
    else Right(millis)

  private[postgres] def unsafe(millis: Long): DurationMillis = millis

  given CanEqual[DurationMillis, DurationMillis] = CanEqual.derived
  given Ordering[DurationMillis] = Ordering.Long

  extension (self: DurationMillis) def millis: Long = self

opaque type PgSchemaName = String
object PgSchemaName:
  val publicSchema: PgSchemaName = "public"
  val default: PgSchemaName = publicSchema

  def apply(raw: String): Either[PgConfigError, PgSchemaName] =
    PgValidation.parseIdentifier(PgIdentifierField.Schema, raw, PgValidation.MaxIdentifierBytes)

  private[postgres] def unsafe(raw: String): PgSchemaName = raw

  given CanEqual[PgSchemaName, PgSchemaName] = CanEqual.derived
  given Ordering[PgSchemaName] = Ordering.String

  extension (self: PgSchemaName)
    def asString: String = self
    def quoted: String = "\"" + self + "\""

opaque type TablePrefix = String
object TablePrefix:
  val none: TablePrefix = ""
  val defaultPrefix: TablePrefix = "eventing_"
  val default: TablePrefix = defaultPrefix

  def apply(raw: String): Either[PgConfigError, TablePrefix] =
    PgValidation.parseIdentifier(PgIdentifierField.Prefix, raw, PgValidation.MaxTablePrefixBytes)

  private[postgres] def unsafe(raw: String): TablePrefix = raw

  given CanEqual[TablePrefix, TablePrefix] = CanEqual.derived
  given Ordering[TablePrefix] = Ordering.String

  extension (self: TablePrefix)
    def asString: String = self
    def isEmpty: Boolean = self.isEmpty

opaque type PgChannelName = String
object PgChannelName:
  def apply(raw: String): Either[PgConfigError, PgChannelName] =
    PgValidation.parseIdentifier(PgIdentifierField.Channel, raw, PgValidation.MaxIdentifierBytes)

  private[postgres] def unsafe(raw: String): PgChannelName = raw

  given CanEqual[PgChannelName, PgChannelName] = CanEqual.derived
  given Ordering[PgChannelName] = Ordering.String

  extension (self: PgChannelName)
    def asString: String = self
    def quoted: String = "\"" + self + "\""

opaque type AdvisoryLockKey = Long
object AdvisoryLockKey:
  def apply(key: Long): AdvisoryLockKey = key
  def fromLong(key: Long): AdvisoryLockKey = key

  def forProjection(schema: PgSchemaName, projection: ProjectionName): AdvisoryLockKey =
    var h = PgValidation.Fnv1aOffsetBasis
    h = PgValidation.fnv1aUpdateBytes(h, (schema: String).getBytes(StandardCharsets.UTF_8))
    h = PgValidation.fnv1aUpdateByte(h, 0.toByte)
    h = PgValidation.fnv1aUpdateBytes(h, projection.asString.getBytes(StandardCharsets.UTF_8))
    h

  def forSchemaBootstrap(schema: PgSchemaName, tablePrefix: TablePrefix): AdvisoryLockKey =
    var h = PgValidation.Fnv1aOffsetBasis
    h = PgValidation.fnv1aUpdateBytes(h, "eventing:bootstrap".getBytes(StandardCharsets.UTF_8))
    h = PgValidation.fnv1aUpdateByte(h, 0.toByte)
    h = PgValidation.fnv1aUpdateBytes(h, (schema: String).getBytes(StandardCharsets.UTF_8))
    h = PgValidation.fnv1aUpdateByte(h, 0.toByte)
    h = PgValidation.fnv1aUpdateBytes(h, (tablePrefix: String).getBytes(StandardCharsets.UTF_8))
    h

  given CanEqual[AdvisoryLockKey, AdvisoryLockKey] = CanEqual.derived
  given Ordering[AdvisoryLockKey] = Ordering.Long

  extension (self: AdvisoryLockKey) def toLong: Long = self

opaque type SqlState = String
object SqlState:
  val uniqueViolation: SqlState = "23505"
  val serializationFailure: SqlState = "40001"
  val deadlockDetected: SqlState = "40P01"
  val inFailedSqlTransaction: SqlState = "25P02"

  def apply(raw: String): Either[SqlStateError, SqlState] =
    if raw.length != 5 then Left(SqlStateError.InvalidLength(raw, raw.length))
    else
      var i = 0
      while i < 5 do
        val c = raw.charAt(i)
        val ok = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z')
        if !ok then return Left(SqlStateError.InvalidCharacter(raw, c))
        i += 1
      Right(raw)

  def parseOptional(raw: Option[String]): Option[SqlState] =
    raw.flatMap(s => apply(s).toOption)

  given CanEqual[SqlState, SqlState] = CanEqual.derived
  given Ordering[SqlState] = Ordering.String

  extension (self: SqlState) def asString: String = self

/** Unsigned 64-bit PostgreSQL transaction ID (`xid8`, strictly non-zero). */
opaque type PgXid8 = Long
object PgXid8:
  def fromUnsignedLong(value: Long): Either[PgSnapshotError, PgXid8] =
    if value == 0L then Left(PgSnapshotError.ZeroXid)
    else Right(value)

  def parse(raw: String): Either[PgSnapshotError, PgXid8] =
    if raw.isEmpty then Left(PgSnapshotError.EmptyXid(raw))
    else
      var i = 0
      while i < raw.length do
        val c = raw.charAt(i)
        if c < '0' || c > '9' then return Left(PgSnapshotError.InvalidXid(raw))
        i += 1
      try
        val parsed = java.lang.Long.parseUnsignedLong(raw)
        if parsed == 0L then Left(PgSnapshotError.ZeroXid)
        else Right(parsed)
      catch case _: NumberFormatException => Left(PgSnapshotError.InvalidXid(raw))

  given CanEqual[PgXid8, PgXid8] = CanEqual.derived
  given Ordering[PgXid8] with
    def compare(x: PgXid8, y: PgXid8): Int = java.lang.Long.compareUnsigned(x, y)

  extension (self: PgXid8)
    def toUnsignedLong: Long = self
    def asUnsignedString: String = java.lang.Long.toUnsignedString(self)
    def <(other: PgXid8): Boolean = java.lang.Long.compareUnsigned(self, other) < 0
    def <=(other: PgXid8): Boolean = java.lang.Long.compareUnsigned(self, other) <= 0
    def >(other: PgXid8): Boolean = java.lang.Long.compareUnsigned(self, other) > 0
    def >=(other: PgXid8): Boolean = java.lang.Long.compareUnsigned(self, other) >= 0

final class PgTxSnapshot private (val xmin: PgXid8, val xmax: PgXid8) derives CanEqual:
  def provesCompleted(observedXmax: PgXid8): Boolean = xmin >= observedXmax

  override def equals(that: Any): Boolean = that match
    case other: PgTxSnapshot => xmin == other.xmin && xmax == other.xmax
    case _ => false

  override def hashCode(): Int = 31 * xmin.hashCode + xmax.hashCode

  override def toString: String =
    s"PgTxSnapshot(xmin=${xmin.asUnsignedString}, xmax=${xmax.asUnsignedString})"

object PgTxSnapshot:
  def apply(xmin: PgXid8, xmax: PgXid8): Either[PgSnapshotError, PgTxSnapshot] =
    if xmin > xmax then Left(PgSnapshotError.XminExceedsXmax(xmin, xmax))
    else Right(new PgTxSnapshot(xmin, xmax))

  def parse(xminText: String, xmaxText: String): Either[PgSnapshotError, PgTxSnapshot] =
    for
      xmin <- PgXid8.parse(xminText)
      xmax <- PgXid8.parse(xmaxText)
      snap <- apply(xmin, xmax)
    yield snap

final class PoolConfig private (
    val minConnections: Int,
    val maxConnections: Int,
    val acquireTimeout: DurationMillis
) derives CanEqual:
  override def equals(that: Any): Boolean = that match
    case other: PoolConfig =>
      minConnections == other.minConnections &&
      maxConnections == other.maxConnections &&
      acquireTimeout == other.acquireTimeout
    case _ => false

  override def hashCode(): Int =
    31 * (31 * minConnections + maxConnections) + acquireTimeout.hashCode

object PoolConfig:
  val default: PoolConfig = new PoolConfig(0, 16, DurationMillis.unsafe(30000L))

  def apply(
      minConnections: Int = 0,
      maxConnections: Int = 16,
      acquireTimeout: DurationMillis = DurationMillis.unsafe(30000L)
  ): Either[PgConfigError, PoolConfig] =
    if minConnections < 0 then Left(PgConfigError.NegativeMinConnections(minConnections))
    else if maxConnections <= 0 then Left(PgConfigError.NonPositiveMaxConnections(maxConnections))
    else if minConnections > maxConnections then
      Left(PgConfigError.MinExceedsMaxConnections(minConnections, maxConnections))
    else Right(new PoolConfig(minConnections, maxConnections, acquireTimeout))

final class GapPolicy private (
    val stallWarningThreshold: DurationMillis,
    val maxGapSpan: BatchSize
) derives CanEqual:
  def withStallWarningThreshold(threshold: DurationMillis): GapPolicy =
    new GapPolicy(threshold, maxGapSpan)

  def withMaxGapSpan(span: BatchSize): GapPolicy =
    new GapPolicy(stallWarningThreshold, span)

  override def equals(that: Any): Boolean = that match
    case other: GapPolicy =>
      stallWarningThreshold == other.stallWarningThreshold && maxGapSpan == other.maxGapSpan
    case _ => false

  override def hashCode(): Int = 31 * stallWarningThreshold.hashCode + maxGapSpan.hashCode

object GapPolicy:
  val default: GapPolicy =
    new GapPolicy(DurationMillis.unsafe(5000L), BatchSize(1024).toOption.get)

  def apply(
      stallWarningThreshold: DurationMillis = DurationMillis.unsafe(5000L),
      maxGapSpan: BatchSize = BatchSize(1024).toOption.get
  ): GapPolicy =
    new GapPolicy(stallWarningThreshold, maxGapSpan)

final class PgConnectionConfig private (
    val host: String,
    val port: Int,
    val user: String,
    val password: String,
    val database: String
) derives CanEqual:
  def withHost(next: String): Either[PgConnectionConfigError, PgConnectionConfig] =
    PgValidation
      .parseConnectionField(PgConnectionField.Host, next)
      .map(h => new PgConnectionConfig(h, port, user, password, database))

  def withPort(next: Int): Either[PgConnectionConfigError, PgConnectionConfig] =
    if next < 1 || next > 65535 then Left(PgConnectionConfigError.InvalidPort(next))
    else Right(new PgConnectionConfig(host, next, user, password, database))

  def withUser(next: String): Either[PgConnectionConfigError, PgConnectionConfig] =
    PgValidation
      .parseConnectionField(PgConnectionField.User, next)
      .map(u => new PgConnectionConfig(host, port, u, password, database))

  def withPassword(next: String): PgConnectionConfig =
    new PgConnectionConfig(host, port, user, next, database)

  def withDatabase(next: String): Either[PgConnectionConfigError, PgConnectionConfig] =
    PgValidation
      .parseConnectionField(PgConnectionField.Database, next)
      .map(d => new PgConnectionConfig(host, port, user, password, d))

  override def equals(that: Any): Boolean = that match
    case other: PgConnectionConfig =>
      host == other.host && port == other.port && user == other.user &&
      password == other.password && database == other.database
    case _ => false

  override def hashCode(): Int =
    31 * (31 * (31 * (31 * host.hashCode + port) + user.hashCode) + password.hashCode) + database.hashCode

  override def toString: String =
    s"PgConnectionConfig(host=$host, port=$port, user=$user, database=$database, password=***)"

object PgConnectionConfig:
  def apply(
      host: String,
      port: Int = 5432,
      user: String,
      password: String = "",
      database: String
  ): Either[PgConnectionConfigError, PgConnectionConfig] =
    for
      h <- PgValidation.parseConnectionField(PgConnectionField.Host, host)
      _ <-
        if port < 1 || port > 65535 then Left(PgConnectionConfigError.InvalidPort(port))
        else Right(())
      u <- PgValidation.parseConnectionField(PgConnectionField.User, user)
      d <- PgValidation.parseConnectionField(PgConnectionField.Database, database)
    yield new PgConnectionConfig(h, port, u, password, d)

opaque type CallbackTimeout = Int
object CallbackTimeout:
  val default: CallbackTimeout = 30000

  def apply(millis: Int): Either[PgConfigError, CallbackTimeout] =
    if millis <= 0 then Left(PgConfigError.NonPositiveCallbackTimeout(millis))
    else Right(millis)

  given CanEqual[CallbackTimeout, CallbackTimeout] = CanEqual.derived
  given Ordering[CallbackTimeout] = Ordering.Int

  extension (self: CallbackTimeout) def millis: Int = self

final class PgStoreConfig private (
    val clock: Clock,
    val schema: PgSchemaName,
    val tablePrefix: TablePrefix,
    val notifyChannel: Option[PgChannelName],
    val pool: PoolConfig,
    val callbackTimeout: Option[CallbackTimeout]
):
  def withClock(next: Clock): PgStoreConfig =
    new PgStoreConfig(next, schema, tablePrefix, notifyChannel, pool, callbackTimeout)

  def withSchema(next: PgSchemaName): PgStoreConfig =
    new PgStoreConfig(clock, next, tablePrefix, notifyChannel, pool, callbackTimeout)

  def withTablePrefix(next: TablePrefix): PgStoreConfig =
    new PgStoreConfig(clock, schema, next, notifyChannel, pool, callbackTimeout)

  def withNotifyChannel(next: Option[PgChannelName]): PgStoreConfig =
    new PgStoreConfig(clock, schema, tablePrefix, next, pool, callbackTimeout)

  def withPool(next: PoolConfig): PgStoreConfig =
    new PgStoreConfig(clock, schema, tablePrefix, notifyChannel, next, callbackTimeout)

  def withCallbackTimeout(timeout: CallbackTimeout): PgStoreConfig =
    new PgStoreConfig(clock, schema, tablePrefix, notifyChannel, pool, Some(timeout))

object PgStoreConfig:
  def apply(
      clock: Clock = Clock.system,
      schema: PgSchemaName = PgSchemaName.publicSchema,
      tablePrefix: TablePrefix = TablePrefix.defaultPrefix,
      notifyChannel: Option[PgChannelName] = None,
      pool: PoolConfig = PoolConfig.default
  ): PgStoreConfig =
    new PgStoreConfig(clock, schema, tablePrefix, notifyChannel, pool, None)

enum PgParam derives CanEqual:
  case Null
  case Bool(value: Boolean)
  case IntVal(value: Int)
  case Int64(value: Long)
  case DoubleVal(value: Double)
  case Text(value: String)
  case BytesVal(bytes: IArray[Byte])
  case JsonVal(value: JsonValue)
  case ArrayVal(items: Vector[PgParam])

  override def equals(that: Any): Boolean = that match
    case other: PgParam =>
      if this eq other then true
      else if (this eq PgParam.Null) || (other eq PgParam.Null) then false
      else
        (this, other) match
          case (PgParam.Bool(a), PgParam.Bool(b)) => a == b
          case (PgParam.IntVal(a), PgParam.IntVal(b)) => a == b
          case (PgParam.Int64(a), PgParam.Int64(b)) => a == b
          case (PgParam.DoubleVal(a), PgParam.DoubleVal(b)) =>
            (a.isNaN && b.isNaN) || java.lang.Double.doubleToLongBits(a) == java.lang.Double
              .doubleToLongBits(b)
          case (PgParam.Text(a), PgParam.Text(b)) => a == b
          case (PgParam.BytesVal(a), PgParam.BytesVal(b)) =>
            Arrays.equals(IArray.genericWrapArray(a).toArray, IArray.genericWrapArray(b).toArray)
          case (PgParam.JsonVal(a), PgParam.JsonVal(b)) => a == b
          case (PgParam.ArrayVal(a), PgParam.ArrayVal(b)) => a == b
          case _ => false
    case _ => false

  override def hashCode(): Int =
    if this eq PgParam.Null then 0
    else
      this match
        case PgParam.Bool(a) => 31 * 1 + a.hashCode
        case PgParam.IntVal(a) => 31 * 2 + a
        case PgParam.Int64(a) => 31 * 3 + a.hashCode
        case PgParam.DoubleVal(a) =>
          val bits =
            if a.isNaN then java.lang.Double.doubleToLongBits(Double.NaN)
            else java.lang.Double.doubleToLongBits(a)
          31 * 4 + (bits ^ (bits >>> 32)).toInt
        case PgParam.Text(a) => 31 * 5 + a.hashCode
        case PgParam.BytesVal(a) => 31 * 6 + Arrays.hashCode(IArray.genericWrapArray(a).toArray)
        case PgParam.JsonVal(a) => 31 * 7 + a.hashCode
        case PgParam.ArrayVal(a) => 31 * 8 + a.hashCode
        case _ => 0

object PgParam:
  def bytes(raw: Array[Byte]): PgParam = PgParam.BytesVal(IArray.unsafeFromArray(raw.clone()))

private[postgres] object PgSqlEscaper:
  private def isSqlIdentUnit(c: Char): Boolean =
    (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '$'

  private def isDollarTagStart(c: Char): Boolean =
    (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_'

  private def isDollarTagBody(c: Char): Boolean =
    isDollarTagStart(c) || (c >= '0' && c <= '9')

  private def dollarQuoteTagEnd(sql: String, start: Int): Int =
    val n = sql.length
    if start + 1 >= n then -1
    else if sql.charAt(start + 1) == '$' then start + 1
    else if !isDollarTagStart(sql.charAt(start + 1)) then -1
    else
      var i = start + 2
      while i < n do
        val ch = sql.charAt(i)
        if ch == '$' then return i
        if !isDollarTagBody(ch) then return -1
        i += 1
      -1

  def escapeJsonbOperators(sql: String): String =
    val sb = new StringBuilder(sql.length)
    val n = sql.length
    var i = 0
    var copyFrom = 0
    while i < n do
      val c = sql.charAt(i)
      if (c == 'E' || c == 'e') && i + 1 < n && sql.charAt(
          i + 1
        ) == '\'' && (i == 0 || !isSqlIdentUnit(
          sql.charAt(i - 1)
        ))
      then
        i += 2
        var done = false
        while i < n && !done do
          val d = sql.charAt(i)
          if d == '\\' && i + 1 < n then i += 2
          else if d == '\'' then
            if i + 1 < n && sql.charAt(i + 1) == '\'' then i += 2
            else
              i += 1
              done = true
          else i += 1
      else if c == '\'' then
        i += 1
        var done = false
        while i < n && !done do
          if sql.charAt(i) == '\'' then
            if i + 1 < n && sql.charAt(i + 1) == '\'' then i += 2
            else
              i += 1
              done = true
          else i += 1
      else if c == '"' then
        i += 1
        var done = false
        while i < n && !done do
          if sql.charAt(i) == '"' then
            if i + 1 < n && sql.charAt(i + 1) == '"' then i += 2
            else
              i += 1
              done = true
          else i += 1
      else if c == '$' then
        val tagEnd = dollarQuoteTagEnd(sql, i)
        if tagEnd < 0 then i += 1
        else
          val tag = sql.substring(i, tagEnd + 1)
          val close = sql.indexOf(tag, tagEnd + 1)
          if close < 0 then i = n
          else i = close + tag.length
      else if c == '-' && i + 1 < n && sql.charAt(i + 1) == '-' then
        i += 2
        while i < n && sql.charAt(i) != '\n' do i += 1
      else if c == '/' && i + 1 < n && sql.charAt(i + 1) == '*' then
        i += 2
        var depth = 1
        while i < n && depth > 0 do
          if i + 1 < n && sql.charAt(i) == '/' && sql.charAt(i + 1) == '*' then
            depth += 1
            i += 2
          else if i + 1 < n && sql.charAt(i) == '*' && sql.charAt(i + 1) == '/' then
            depth -= 1
            i += 2
          else i += 1
      else if c == '?' then
        if i > copyFrom then sb.append(sql.substring(copyFrom, i))
        if i + 1 < n && sql.charAt(i + 1) == '|' then
          sb.append("??|")
          i += 2
        else if i + 1 < n && sql.charAt(i + 1) == '&' then
          sb.append("??&")
          i += 2
        else
          sb.append("??")
          i += 1
        copyFrom = i
      else i += 1
    if copyFrom < n then sb.append(sql.substring(copyFrom, n))
    sb.toString

final case class RawSql(asString: String) derives CanEqual:
  def prepare: PgSql = PgSql.fromPreparedString(PgSqlEscaper.escapeJsonbOperators(asString))

final class PgSql private (val asString: String) derives CanEqual:
  override def equals(that: Any): Boolean = that match
    case other: PgSql => asString == other.asString
    case _ => false

  override def hashCode(): Int = asString.hashCode

  override def toString: String = s"PgSql($asString)"

object PgSql:
  def fromRawSql(raw: RawSql): PgSql = raw.prepare
  private[postgres] def fromPreparedString(escaped: String): PgSql = new PgSql(escaped)

final class PgQuery private (
    private val sqlParts: Vector[String],
    val params: Vector[PgParam]
) derives CanEqual:
  def sql(fragment: String): PgQuery = new PgQuery(sqlParts :+ fragment, params)

  def param(value: PgParam): PgQuery =
    val idx = params.length + 1
    new PgQuery(sqlParts :+ s"$$$idx", params :+ value)

  def append(other: PgQuery): PgQuery =
    val baseCount = params.length
    val shifted = other.sqlParts.map { part =>
      if part.startsWith("$") && part.length > 1 && part.substring(1).forall(_.isDigit) then
        s"$$${part.substring(1).toInt + baseCount}"
      else part
    }
    new PgQuery(sqlParts ++ shifted, params ++ other.params)

  def paramCount: Int = params.length

  def toPgSql: PgSql =
    PgSql.fromPreparedString(PgSqlEscaper.escapeJsonbOperators(sqlParts.mkString))

  override def equals(that: Any): Boolean = that match
    case other: PgQuery => toPgSql == other.toPgSql && params == other.params
    case _ => false

  override def hashCode(): Int = 31 * toPgSql.hashCode + params.hashCode

object PgQuery:
  val empty: PgQuery = new PgQuery(Vector.empty, Vector.empty)
  def fromSql(sql: String): PgQuery = new PgQuery(Vector(sql), Vector.empty)

enum PgValue derives CanEqual:
  case Null
  case Bool(value: Boolean)
  case IntVal(value: Int)
  case Int64(value: Long)
  case DoubleVal(value: Double)
  case Text(value: String)
  case Blob(bytes: IArray[Byte])
  case Time(value: String)
  case Numeric(value: String)
  case Uuid(bytes: IArray[Byte])
  case Json(value: String)
  case ArrayVal(items: Vector[PgValue])

  override def equals(that: Any): Boolean = that match
    case other: PgValue =>
      if this eq other then true
      else if (this eq PgValue.Null) || (other eq PgValue.Null) then false
      else
        (this, other) match
          case (PgValue.Bool(a), PgValue.Bool(b)) => a == b
          case (PgValue.IntVal(a), PgValue.IntVal(b)) => a == b
          case (PgValue.Int64(a), PgValue.Int64(b)) => a == b
          case (PgValue.DoubleVal(a), PgValue.DoubleVal(b)) =>
            (a.isNaN && b.isNaN) || java.lang.Double.doubleToLongBits(a) == java.lang.Double
              .doubleToLongBits(b)
          case (PgValue.Text(a), PgValue.Text(b)) => a == b
          case (PgValue.Blob(a), PgValue.Blob(b)) =>
            Arrays.equals(IArray.genericWrapArray(a).toArray, IArray.genericWrapArray(b).toArray)
          case (PgValue.Time(a), PgValue.Time(b)) => a == b
          case (PgValue.Numeric(a), PgValue.Numeric(b)) => a == b
          case (PgValue.Uuid(a), PgValue.Uuid(b)) =>
            Arrays.equals(IArray.genericWrapArray(a).toArray, IArray.genericWrapArray(b).toArray)
          case (PgValue.Json(a), PgValue.Json(b)) => a == b
          case (PgValue.ArrayVal(a), PgValue.ArrayVal(b)) => a == b
          case _ => false
    case _ => false

  override def hashCode(): Int =
    if this eq PgValue.Null then 0
    else
      this match
        case PgValue.Bool(a) => 31 * 1 + a.hashCode
        case PgValue.IntVal(a) => 31 * 2 + a
        case PgValue.Int64(a) => 31 * 3 + a.hashCode
        case PgValue.DoubleVal(a) =>
          val bits =
            if a.isNaN then java.lang.Double.doubleToLongBits(Double.NaN)
            else java.lang.Double.doubleToLongBits(a)
          31 * 4 + (bits ^ (bits >>> 32)).toInt
        case PgValue.Text(a) => 31 * 5 + a.hashCode
        case PgValue.Blob(a) => 31 * 6 + Arrays.hashCode(IArray.genericWrapArray(a).toArray)
        case PgValue.Time(a) => 31 * 7 + a.hashCode
        case PgValue.Numeric(a) => 31 * 8 + a.hashCode
        case PgValue.Uuid(a) => 31 * 9 + Arrays.hashCode(IArray.genericWrapArray(a).toArray)
        case PgValue.Json(a) => 31 * 10 + a.hashCode
        case PgValue.ArrayVal(a) => 31 * 11 + a.hashCode
        case _ => 0

final case class PgRow(columns: Vector[String], values: Vector[PgValue]) derives CanEqual:
  private lazy val indexByName: Map[String, Int] =
    val b = Map.newBuilder[String, Int]
    var i = columns.length - 1
    while i >= 0 do
      b += (columns(i) -> i)
      i -= 1
    b.result()

  def get(index: Int): Either[EventStoreError, PgValue] =
    if index < 0 || index >= values.length then
      Left(
        EventStoreError.StorageError(
          s"PostgreSQL row column index out of bounds: $index (length ${values.length})"
        )
      )
    else Right(values(index))

  def byName(name: String): Option[PgValue] =
    indexByName.get(name).map(values(_))

final case class PgExecResult(rowsAffected: Long, lastInsertId: Option[Long] = None)
    derives CanEqual

final case class EventNotification(
    streamId: StreamId,
    streamType: Option[StreamType],
    lastGlobalPosition: GlobalPosition,
    eventCount: BatchSize
) derives CanEqual

enum NotificationPollResult derives CanEqual:
  case Received(notification: EventNotification)
  case TimedOut
  case Closed

enum LeaseAcquisition[+L] derives CanEqual:
  case Acquired(lease: L)
  case AlreadyHeld

final case class PendingGap(
    missingFrom: GlobalPosition,
    observedAt: Timestamp,
    observedXmax: PgXid8
) derives CanEqual

final case class SkippedGap(
    from: GlobalPosition,
    through: GlobalPosition
) derives CanEqual

enum CatchUpStatus derives CanEqual:
  case CaughtUp
  case Delivered
  case AdvancedPastPermanentGap(skipped: SkippedGap)
  case HoldingGap(missingFrom: GlobalPosition, observedXmax: PgXid8)
  case WaitingForActiveWriters(missingFrom: GlobalPosition, elapsedMs: DurationMillis)

final case class GapStepResult[+E](
    deliverable: Vector[StoredEvent[E]],
    nextCheckpoint: Option[GlobalPosition],
    pendingGap: Option[PendingGap],
    status: CatchUpStatus
) derives CanEqual

final case class GapCatchUpSummary(
    eventsProcessed: Int,
    lastPosition: Option[GlobalPosition],
    status: CatchUpStatus
) derives CanEqual

private[postgres] object PgWireCodec:
  def encodeValue(value: PgValue, blobs: ArrayBuffer[IArray[Byte]]): JsonValue =
    if value eq PgValue.Null then WireCodec.unitVariant("null")
    else
      value match
        case PgValue.Bool(b) => WireCodec.tagged("bool", JsonValue.Bool(b))
        case PgValue.IntVal(i) => WireCodec.tagged("int", JsonValue.fromInt(i))
        case PgValue.Int64(l) => WireCodec.tagged("int64", WireCodec.encodeInt64(l))
        case PgValue.DoubleVal(d) => WireCodec.tagged("double", WireCodec.encodeWireDouble(d))
        case PgValue.Text(s) => WireCodec.tagged("text", JsonValue.Str(s))
        case PgValue.Blob(bytes) =>
          val idx = blobs.length
          blobs += bytes
          WireCodec.tagged("blob", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))
        case PgValue.Time(s) => WireCodec.tagged("time", JsonValue.Str(s))
        case PgValue.Numeric(s) => WireCodec.tagged("numeric", JsonValue.Str(s))
        case PgValue.Uuid(bytes) =>
          val idx = blobs.length
          blobs += bytes
          WireCodec.tagged("uuid", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))
        case PgValue.Json(s) => WireCodec.tagged("json", JsonValue.Str(s))
        case PgValue.ArrayVal(items) =>
          WireCodec.tagged("array", JsonValue.Arr(items.map(encodeValue(_, blobs))))
        case _ => WireCodec.unitVariant("null")

  def decodeValue(json: JsonValue, blobs: Vector[IArray[Byte]]): Either[WireCodecError, PgValue] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("null", v) => WireCodec.expectUnitObject(v, "null").map(_ => PgValue.Null)
      case ("bool", v) =>
        v.asBoolean.toRight(WireCodecError("expected bool")).map(PgValue.Bool(_))
      case ("int", v) => v.asInt.toRight(WireCodecError("expected int")).map(PgValue.IntVal(_))
      case ("int64", v) => WireCodec.decodeInt64(v).map(PgValue.Int64(_))
      case ("double", v) => WireCodec.decodeWireDouble(v).map(PgValue.DoubleVal(_))
      case ("text", v) => v.asString.toRight(WireCodecError("expected text")).map(PgValue.Text(_))
      case ("blob", obj) =>
        obj
          .field("blobIndex")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing blobIndex"))
          .flatMap(idx =>
            if idx >= 0 && idx < blobs.length then Right(PgValue.Blob(blobs(idx)))
            else Left(WireCodecError(s"blobIndex $idx out of bounds"))
          )
      case ("time", v) => v.asString.toRight(WireCodecError("expected time")).map(PgValue.Time(_))
      case ("numeric", v) =>
        v.asString.toRight(WireCodecError("expected numeric")).map(PgValue.Numeric(_))
      case ("uuid", obj) =>
        obj
          .field("blobIndex")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing uuid blobIndex"))
          .flatMap(idx =>
            if idx >= 0 && idx < blobs.length then Right(PgValue.Uuid(blobs(idx)))
            else Left(WireCodecError(s"uuid blobIndex $idx out of bounds"))
          )
      case ("json", v) => v.asString.toRight(WireCodecError("expected json")).map(PgValue.Json(_))
      case ("array", v) =>
        v.asArray
          .toRight(WireCodecError("expected array"))
          .flatMap(arr => WireCodec.sequenceEither(arr.map(decodeValue(_, blobs))))
          .map(PgValue.ArrayVal(_))
      case (tag, _) => Left(WireCodecError(s"unknown PgValue tag '$tag'"))
    }

  def decodeRow(json: JsonValue, blobs: Vector[IArray[Byte]]): Either[WireCodecError, PgRow] =
    for
      colsArr <- json.field("columns").flatMap(_.asArray).toRight(WireCodecError("missing columns"))
      cols <- WireCodec.sequenceEither(
        colsArr.map(_.asString.toRight(WireCodecError("non-string column")))
      )
      valsArr <- json.field("values").flatMap(_.asArray).toRight(WireCodecError("missing values"))
      vals <- WireCodec.sequenceEither(valsArr.map(decodeValue(_, blobs)))
    yield PgRow(cols, vals)
