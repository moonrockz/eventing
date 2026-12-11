package io.github.moonrockz.eventing.sqlite

import io.github.moonrockz.eventing.*

import java.util.Arrays
import scala.collection.mutable.ArrayBuffer

enum SqliteConfigError derives CanEqual:
  case EmptyPath
  case InvalidPathWhitespace(input: String)
  case InvalidPathControlChar(input: String)
  case ReservedMemoryPath
  case NegativeBusyTimeout(millis: Int)
  case BusyTimeoutTooLarge(millis: Int, maxMillis: Int)
  case NonPositiveCallbackTimeout(millis: Int)

enum SqliteOpenError derives CanEqual:
  case UnsupportedTargetStorage(target: String, reason: String)
  case UnsupportedSchemaVersion(found: Int, maxSupported: Int)
  case DriverError(reason: String)

enum FileJournalMode derives CanEqual:
  case Wal
  case Delete

enum SqliteStorage derives CanEqual:
  case Memory
  case File(path: SqliteFilePath, journalMode: Option[FileJournalMode] = None)

opaque type SqliteFilePath = String
object SqliteFilePath:
  def apply(raw: String): Either[SqliteConfigError, SqliteFilePath] =
    if raw.isEmpty then Left(SqliteConfigError.EmptyPath)
    else
      val len = raw.length
      var i = 0
      var firstCp = -1
      var lastCp = -1
      var hasControl = false
      while i < len do
        val cp = raw.codePointAt(i)
        if firstCp == -1 then firstCp = cp
        lastCp = cp
        if (cp >= 0x00 && cp <= 0x1f) || cp == 0x7f then hasControl = true
        i += Character.charCount(cp)
      if hasControl then Left(SqliteConfigError.InvalidPathControlChar(raw))
      else if isWs(firstCp) || isWs(lastCp) then Left(SqliteConfigError.InvalidPathWhitespace(raw))
      else if raw == ":memory:" then Left(SqliteConfigError.ReservedMemoryPath)
      else Right(raw)

  private def isWs(cp: Int): Boolean =
    if cp <= 0x20 then cp == ' '.toInt || (cp >= 0x09 && cp <= 0x0d)
    else
      cp == 0x0085 || cp == 0x00a0 || cp == 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 ||
      cp == 0x202f || cp == 0x205f || cp == 0x3000

  given CanEqual[SqliteFilePath, SqliteFilePath] = CanEqual.derived
  given Ordering[SqliteFilePath] = Ordering.String

  extension (self: SqliteFilePath) def asString: String = self

opaque type BusyTimeout = Int
object BusyTimeout:
  final val MaxMillis: Int = 3600000
  val default: BusyTimeout = 5000

  def apply(millis: Int): Either[SqliteConfigError, BusyTimeout] =
    if millis < 0 then Left(SqliteConfigError.NegativeBusyTimeout(millis))
    else if millis > MaxMillis then Left(SqliteConfigError.BusyTimeoutTooLarge(millis, MaxMillis))
    else Right(millis)

  given CanEqual[BusyTimeout, BusyTimeout] = CanEqual.derived
  given Ordering[BusyTimeout] = Ordering.Int

  extension (self: BusyTimeout) def millis: Int = self

opaque type CallbackTimeout = Int
object CallbackTimeout:
  val default: CallbackTimeout = 30000

  def apply(millis: Int): Either[SqliteConfigError, CallbackTimeout] =
    if millis <= 0 then Left(SqliteConfigError.NonPositiveCallbackTimeout(millis))
    else Right(millis)

  given CanEqual[CallbackTimeout, CallbackTimeout] = CanEqual.derived
  given Ordering[CallbackTimeout] = Ordering.Int

  extension (self: CallbackTimeout) def millis: Int = self

final class SqliteConfig private (
    val storage: SqliteStorage,
    val clock: Clock,
    val busyTimeout: Option[BusyTimeout],
    val callbackTimeout: Option[CallbackTimeout]
):
  def withBusyTimeout(timeout: BusyTimeout): SqliteConfig =
    new SqliteConfig(storage, clock, Some(timeout), callbackTimeout)

  def withCallbackTimeout(timeout: CallbackTimeout): SqliteConfig =
    new SqliteConfig(storage, clock, busyTimeout, Some(timeout))

object SqliteConfig:
  def inMemory(clock: Clock = Clock.system): SqliteConfig =
    new SqliteConfig(SqliteStorage.Memory, clock, None, None)

  def file(
      path: SqliteFilePath,
      clock: Clock = Clock.system,
      journalMode: Option[FileJournalMode] = None
  ): SqliteConfig =
    new SqliteConfig(SqliteStorage.File(path, journalMode), clock, None, None)

enum SqliteValue derives CanEqual:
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
  case ArrayVal(items: Vector[SqliteValue])

  override def equals(that: Any): Boolean = that match
    case other: SqliteValue =>
      if this eq other then true
      else if (this eq SqliteValue.Null) || (other eq SqliteValue.Null) then false
      else
        (this, other) match
          case (SqliteValue.Bool(a), SqliteValue.Bool(b)) => a == b
          case (SqliteValue.IntVal(a), SqliteValue.IntVal(b)) => a == b
          case (SqliteValue.Int64(a), SqliteValue.Int64(b)) => a == b
          case (SqliteValue.DoubleVal(a), SqliteValue.DoubleVal(b)) =>
            (a.isNaN && b.isNaN) || java.lang.Double.doubleToLongBits(a) == java.lang.Double
              .doubleToLongBits(b)
          case (SqliteValue.Text(a), SqliteValue.Text(b)) => a == b
          case (SqliteValue.Blob(a), SqliteValue.Blob(b)) =>
            Arrays.equals(IArray.genericWrapArray(a).toArray, IArray.genericWrapArray(b).toArray)
          case (SqliteValue.Time(a), SqliteValue.Time(b)) => a == b
          case (SqliteValue.Numeric(a), SqliteValue.Numeric(b)) => a == b
          case (SqliteValue.Uuid(a), SqliteValue.Uuid(b)) =>
            Arrays.equals(IArray.genericWrapArray(a).toArray, IArray.genericWrapArray(b).toArray)
          case (SqliteValue.Json(a), SqliteValue.Json(b)) => a == b
          case (SqliteValue.ArrayVal(a), SqliteValue.ArrayVal(b)) => a == b
          case _ => false
    case _ => false

  override def hashCode(): Int =
    if this eq SqliteValue.Null then 0
    else
      this match
        case SqliteValue.Bool(a) => 31 * 1 + a.hashCode
        case SqliteValue.IntVal(a) => 31 * 2 + a
        case SqliteValue.Int64(a) => 31 * 3 + a.hashCode
        case SqliteValue.DoubleVal(a) =>
          val bits =
            if a.isNaN then java.lang.Double.doubleToLongBits(Double.NaN)
            else java.lang.Double.doubleToLongBits(a)
          31 * 4 + (bits ^ (bits >>> 32)).toInt
        case SqliteValue.Text(a) => 31 * 5 + a.hashCode
        case SqliteValue.Blob(a) => 31 * 6 + Arrays.hashCode(IArray.genericWrapArray(a).toArray)
        case SqliteValue.Time(a) => 31 * 7 + a.hashCode
        case SqliteValue.Numeric(a) => 31 * 8 + a.hashCode
        case SqliteValue.Uuid(a) => 31 * 9 + Arrays.hashCode(IArray.genericWrapArray(a).toArray)
        case SqliteValue.Json(a) => 31 * 10 + a.hashCode
        case SqliteValue.ArrayVal(a) => 31 * 11 + a.hashCode
        case _ => 0

object SqliteValue:
  def blob(bytes: Array[Byte]): SqliteValue =
    SqliteValue.Blob(IArray.unsafeFromArray(bytes.clone()))

  def uuid(bytes: Array[Byte]): SqliteValue =
    SqliteValue.Uuid(IArray.unsafeFromArray(bytes.clone()))

final case class SqliteRow(
    columns: Vector[String],
    values: Vector[SqliteValue]
) derives CanEqual:
  private lazy val indexByName: Map[String, Int] =
    val b = Map.newBuilder[String, Int]
    var i = columns.length - 1
    while i >= 0 do
      b += (columns(i) -> i)
      i -= 1
    b.result()

  def get(index: Int): Either[EventStoreError, SqliteValue] =
    if index < 0 || index >= values.length then
      Left(
        EventStoreError.StorageError(
          s"SQLite row column index out of bounds: $index (length ${values.length})"
        )
      )
    else Right(values(index))

  def byName(name: String): Option[SqliteValue] =
    indexByName.get(name).map(values(_))

trait SqliteTransaction:
  def execute(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Long]
  def query(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Vector[SqliteRow]]
  def queryOne(
      sql: String,
      params: Vector[SqliteValue] = Vector.empty
  ): Either[EventStoreError, Option[SqliteRow]]

type SqliteInlineProjection =
  (SqliteTransaction, Vector[StoredEvent[Payload]]) => Either[EventStoreError, Unit]

private[sqlite] object SqliteWire:
  final val ReentrantReason: String =
    "re-entrant database call inside inline projection; use the transaction handle"
  final val InactiveTxReason: String =
    "SQLite transaction handle is no longer active"

  def encodeJournalMode(mode: FileJournalMode): JsonValue = mode match
    case FileJournalMode.Wal => WireCodec.unitVariant("wal")
    case FileJournalMode.Delete => WireCodec.unitVariant("delete")

  def encodeStorage(storage: SqliteStorage): JsonValue = storage match
    case SqliteStorage.Memory => WireCodec.unitVariant("memory")
    case SqliteStorage.File(path, jm) =>
      val fields = ArrayBuffer[(String, JsonValue)]("path" -> JsonValue.Str(path.asString))
      jm.foreach(m => fields += ("journalMode" -> encodeJournalMode(m)))
      WireCodec.tagged("file", JsonValue.Obj(fields.toVector))

  def encodeOpenConfig(config: SqliteConfig): JsonValue =
    val (clockMode, initialMillis) = config.clock match
      case Clock.SystemClock => ("system", "0")
      case Clock.FixedClock(ts) => ("fixed", ts.epochMillis.toString)
      case _: Clock.CustomClock => ("custom", "0")
    val fields = ArrayBuffer[(String, JsonValue)](
      "storage" -> encodeStorage(config.storage),
      "clockMode" -> JsonValue.Str(clockMode),
      "initialMillis" -> JsonValue.Str(initialMillis)
    )
    config.busyTimeout.foreach(t => fields += ("busyTimeoutMillis" -> JsonValue.fromInt(t.millis)))
    config.callbackTimeout.foreach(t =>
      fields += ("callbackTimeoutMs" -> JsonValue.fromInt(t.millis))
    )
    JsonValue.Obj(fields.toVector)

  def decodeOpenError(json: JsonValue): SqliteOpenError =
    WireCodec.decodeSingleTag(json) match
      case Right(("unsupportedTargetStorage", obj)) =>
        SqliteOpenError.UnsupportedTargetStorage(
          obj.field("target").flatMap(_.asString).getOrElse(""),
          obj.field("reason").flatMap(_.asString).getOrElse("unsupported storage")
        )
      case Right(("unsupportedSchemaVersion", obj)) =>
        SqliteOpenError.UnsupportedSchemaVersion(
          obj.field("found").flatMap(_.asInt).getOrElse(0),
          obj.field("maxSupported").flatMap(_.asInt).getOrElse(0)
        )
      case Right(("driverError", obj)) =>
        SqliteOpenError.DriverError(
          obj.field("reason").flatMap(_.asString).getOrElse("driver error")
        )
      case _ =>
        SqliteOpenError.DriverError(JsonValue.stringify(json))

  def encodeValue(value: SqliteValue, blobs: ArrayBuffer[IArray[Byte]]): JsonValue = value match
    case SqliteValue.Null => WireCodec.unitVariant("null")
    case SqliteValue.Bool(b) => WireCodec.tagged("bool", JsonValue.Bool(b))
    case SqliteValue.IntVal(i) => WireCodec.tagged("int", JsonValue.fromInt(i))
    case SqliteValue.Int64(l) => WireCodec.tagged("int64", WireCodec.encodeInt64(l))
    case SqliteValue.DoubleVal(d) => WireCodec.tagged("double", WireCodec.encodeWireDouble(d))
    case SqliteValue.Text(s) => WireCodec.tagged("text", JsonValue.Str(s))
    case SqliteValue.Blob(bytes) =>
      val idx = blobs.length
      blobs += bytes
      WireCodec.tagged("blob", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))
    case SqliteValue.Time(s) => WireCodec.tagged("time", JsonValue.Str(s))
    case SqliteValue.Numeric(s) => WireCodec.tagged("numeric", JsonValue.Str(s))
    case SqliteValue.Uuid(bytes) =>
      val idx = blobs.length
      blobs += bytes
      WireCodec.tagged("uuid", JsonValue.obj("blobIndex" -> JsonValue.fromInt(idx)))
    case SqliteValue.Json(s) => WireCodec.tagged("json", JsonValue.Str(s))
    case SqliteValue.ArrayVal(items) =>
      WireCodec.tagged("array", JsonValue.Arr(items.map(encodeValue(_, blobs))))

  def decodeValue(
      json: JsonValue,
      blobs: Vector[IArray[Byte]]
  ): Either[WireCodecError, SqliteValue] =
    WireCodec.decodeSingleTag(json).flatMap {
      case ("null", v) => WireCodec.expectUnitObject(v, "null").map(_ => SqliteValue.Null)
      case ("bool", v) =>
        v.asBoolean.toRight(WireCodecError("expected bool")).map(SqliteValue.Bool(_))
      case ("int", v) =>
        v.asInt.toRight(WireCodecError("expected int")).map(SqliteValue.IntVal(_))
      case ("int64", v) => WireCodec.decodeInt64(v).map(SqliteValue.Int64(_))
      case ("double", v) => WireCodec.decodeWireDouble(v).map(SqliteValue.DoubleVal(_))
      case ("text", v) =>
        v.asString.toRight(WireCodecError("expected text string")).map(SqliteValue.Text(_))
      case ("blob", obj) =>
        obj
          .field("blobIndex")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing blobIndex"))
          .flatMap { idx =>
            if idx >= 0 && idx < blobs.length then Right(SqliteValue.Blob(blobs(idx)))
            else Left(WireCodecError(s"blobIndex $idx out of bounds"))
          }
      case ("time", v) =>
        v.asString.toRight(WireCodecError("expected time string")).map(SqliteValue.Time(_))
      case ("numeric", v) =>
        v.asString.toRight(WireCodecError("expected numeric string")).map(SqliteValue.Numeric(_))
      case ("uuid", obj) =>
        obj
          .field("blobIndex")
          .flatMap(_.asInt)
          .toRight(WireCodecError("missing uuid blobIndex"))
          .flatMap { idx =>
            if idx >= 0 && idx < blobs.length then Right(SqliteValue.Uuid(blobs(idx)))
            else Left(WireCodecError(s"uuid blobIndex $idx out of bounds"))
          }
      case ("json", v) =>
        v.asString.toRight(WireCodecError("expected json string")).map(SqliteValue.Json(_))
      case ("array", v) =>
        v.asArray
          .toRight(WireCodecError("expected array"))
          .flatMap(arr => WireCodec.sequenceEither(arr.map(decodeValue(_, blobs))))
          .map(SqliteValue.ArrayVal(_))
      case (tag, _) => Left(WireCodecError(s"unknown SqliteValue tag '$tag'"))
    }

  def decodeRow(json: JsonValue, blobs: Vector[IArray[Byte]]): Either[WireCodecError, SqliteRow] =
    for
      colsArr <- json
        .field("columns")
        .flatMap(_.asArray)
        .toRight(WireCodecError("missing columns array"))
      cols <- WireCodec.sequenceEither(
        colsArr.map(_.asString.toRight(WireCodecError("non-string column name")))
      )
      valsArr <- json
        .field("values")
        .flatMap(_.asArray)
        .toRight(WireCodecError("missing values array"))
      vals <- WireCodec.sequenceEither(valsArr.map(decodeValue(_, blobs)))
    yield SqliteRow(cols, vals)
