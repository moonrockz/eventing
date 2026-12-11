package io.github.moonrockz.eventing.jsonl

import io.github.moonrockz.eventing.*

import scala.collection.mutable.ArrayBuffer

enum JsonlConfigError derives CanEqual:
  case EmptyRootDir
  case InvalidRootDirWhitespace(input: String)
  case InvalidRootDirControlChar(input: String)
  case NegativeLockTimeout(millis: Int)
  case LockTimeoutTooLarge(millis: Int, maxMillis: Int)
  case StaleLockTtlTooSmall(millis: Int, minMillis: Int)
  case StaleLockTtlTooLarge(millis: Int, maxMillis: Int)

enum JsonlLayout derives CanEqual:
  case SingleLog
  case PerStream

enum SyncPolicy derives CanEqual:
  case NoSync
  case Data
  case Full

enum RecoveryPolicy derives CanEqual:
  case RepairTornTail
  case Strict

enum JsonlOpenError derives CanEqual:
  case LayoutMismatch(expected: JsonlLayout, found: JsonlLayout)
  case UnsupportedFormatVersion(found: Int, maxSupported: Int)
  case CorruptManifest(reason: String)
  case CorruptLog(path: String, reason: String)
  case LockTimeoutExceeded(lockPath: String, timeoutMillis: Int)
  case IoError(reason: String)

opaque type JsonlRootDir = String
object JsonlRootDir:
  def apply(raw: String): Either[JsonlConfigError, JsonlRootDir] =
    if raw.isEmpty then Left(JsonlConfigError.EmptyRootDir)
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
      if hasControl then Left(JsonlConfigError.InvalidRootDirControlChar(raw))
      else if isWs(firstCp) || isWs(lastCp) then
        Left(JsonlConfigError.InvalidRootDirWhitespace(raw))
      else Right(raw)

  private def isWs(cp: Int): Boolean =
    if cp <= 0x20 then cp == ' '.toInt || (cp >= 0x09 && cp <= 0x0d)
    else
      cp == 0x0085 || cp == 0x00a0 || cp == 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 ||
      cp == 0x202f || cp == 0x205f || cp == 0x3000

  given CanEqual[JsonlRootDir, JsonlRootDir] = CanEqual.derived
  given Ordering[JsonlRootDir] = Ordering.String

  extension (self: JsonlRootDir) def asString: String = self

opaque type LockTimeout = Int
object LockTimeout:
  final val MaxMillis: Int = 3600000
  val default: LockTimeout = 5000

  def apply(millis: Int): Either[JsonlConfigError, LockTimeout] =
    if millis < 0 then Left(JsonlConfigError.NegativeLockTimeout(millis))
    else if millis > MaxMillis then Left(JsonlConfigError.LockTimeoutTooLarge(millis, MaxMillis))
    else Right(millis)

  given CanEqual[LockTimeout, LockTimeout] = CanEqual.derived
  given Ordering[LockTimeout] = Ordering.Int

  extension (self: LockTimeout) def millis: Int = self

opaque type StaleLockTtl = Int
object StaleLockTtl:
  final val MinMillis: Int = 1000
  final val MaxMillis: Int = 3600000
  val default: StaleLockTtl = 30000

  def apply(millis: Int): Either[JsonlConfigError, StaleLockTtl] =
    if millis < MinMillis then Left(JsonlConfigError.StaleLockTtlTooSmall(millis, MinMillis))
    else if millis > MaxMillis then Left(JsonlConfigError.StaleLockTtlTooLarge(millis, MaxMillis))
    else Right(millis)

  given CanEqual[StaleLockTtl, StaleLockTtl] = CanEqual.derived
  given Ordering[StaleLockTtl] = Ordering.Int

  extension (self: StaleLockTtl) def millis: Int = self

final class JsonlConfig private (
    val rootDir: JsonlRootDir,
    val clock: Clock,
    val layout: JsonlLayout,
    val syncPolicy: Option[SyncPolicy],
    val recoveryPolicy: Option[RecoveryPolicy],
    val lockTimeout: Option[LockTimeout],
    val staleLockTtl: Option[StaleLockTtl]
):
  def withSyncPolicy(policy: SyncPolicy): JsonlConfig =
    new JsonlConfig(rootDir, clock, layout, Some(policy), recoveryPolicy, lockTimeout, staleLockTtl)

  def withRecoveryPolicy(policy: RecoveryPolicy): JsonlConfig =
    new JsonlConfig(rootDir, clock, layout, syncPolicy, Some(policy), lockTimeout, staleLockTtl)

  def withLockTimeout(timeout: LockTimeout): JsonlConfig =
    new JsonlConfig(rootDir, clock, layout, syncPolicy, recoveryPolicy, Some(timeout), staleLockTtl)

  def withStaleLockTtl(ttl: StaleLockTtl): JsonlConfig =
    new JsonlConfig(rootDir, clock, layout, syncPolicy, recoveryPolicy, lockTimeout, Some(ttl))

object JsonlConfig:
  def directory(
      rootDir: JsonlRootDir,
      clock: Clock = Clock.system,
      layout: JsonlLayout = JsonlLayout.SingleLog
  ): JsonlConfig =
    new JsonlConfig(rootDir, clock, layout, None, None, None, None)

private[jsonl] object JsonlWire:
  def encodeLayout(layout: JsonlLayout): JsonValue = layout match
    case JsonlLayout.SingleLog => WireCodec.unitVariant("singleLog")
    case JsonlLayout.PerStream => WireCodec.unitVariant("perStream")

  def decodeLayout(json: JsonValue): JsonlLayout =
    WireCodec.decodeSingleTag(json) match
      case Right(("perStream", _)) => JsonlLayout.PerStream
      case _ => JsonlLayout.SingleLog

  def encodeSyncPolicy(policy: SyncPolicy): JsonValue = policy match
    case SyncPolicy.NoSync => WireCodec.unitVariant("noSync")
    case SyncPolicy.Data => WireCodec.unitVariant("data")
    case SyncPolicy.Full => WireCodec.unitVariant("full")

  def encodeRecoveryPolicy(policy: RecoveryPolicy): JsonValue = policy match
    case RecoveryPolicy.RepairTornTail => WireCodec.unitVariant("repairTornTail")
    case RecoveryPolicy.Strict => WireCodec.unitVariant("strict")

  def encodeOpenConfig(config: JsonlConfig): JsonValue =
    val (clockMode, initialMillis) = config.clock match
      case Clock.SystemClock => ("system", "0")
      case Clock.FixedClock(ts) => ("fixed", ts.epochMillis.toString)
      case _: Clock.CustomClock => ("custom", "0")
    val fields = ArrayBuffer[(String, JsonValue)](
      "rootDir" -> JsonValue.Str(config.rootDir.asString),
      "layout" -> encodeLayout(config.layout),
      "clockMode" -> JsonValue.Str(clockMode),
      "initialMillis" -> JsonValue.Str(initialMillis)
    )
    config.syncPolicy.foreach(p => fields += ("syncPolicy" -> encodeSyncPolicy(p)))
    config.recoveryPolicy.foreach(p => fields += ("recoveryPolicy" -> encodeRecoveryPolicy(p)))
    config.lockTimeout.foreach(t => fields += ("lockTimeoutMillis" -> JsonValue.fromInt(t.millis)))
    config.staleLockTtl.foreach(t =>
      fields += ("staleLockTtlMillis" -> JsonValue.fromInt(t.millis))
    )
    JsonValue.Obj(fields.toVector)

  def decodeOpenError(json: JsonValue): JsonlOpenError =
    WireCodec.decodeSingleTag(json) match
      case Right(("layoutMismatch", obj)) =>
        JsonlOpenError.LayoutMismatch(
          obj.field("expected").map(decodeLayout).getOrElse(JsonlLayout.SingleLog),
          obj.field("found").map(decodeLayout).getOrElse(JsonlLayout.SingleLog)
        )
      case Right(("unsupportedFormatVersion", obj)) =>
        JsonlOpenError.UnsupportedFormatVersion(
          obj.field("found").flatMap(_.asInt).getOrElse(0),
          obj.field("maxSupported").flatMap(_.asInt).getOrElse(0)
        )
      case Right(("corruptManifest", obj)) =>
        JsonlOpenError.CorruptManifest(
          obj.field("reason").flatMap(_.asString).getOrElse("corrupt manifest")
        )
      case Right(("corruptLog", obj)) =>
        JsonlOpenError.CorruptLog(
          obj.field("path").flatMap(_.asString).getOrElse(""),
          obj.field("reason").flatMap(_.asString).getOrElse("corrupt log")
        )
      case Right(("lockTimeoutExceeded", obj)) =>
        JsonlOpenError.LockTimeoutExceeded(
          obj.field("lockPath").flatMap(_.asString).getOrElse(""),
          obj.field("timeoutMillis").flatMap(_.asInt).getOrElse(0)
        )
      case Right(("ioError", obj)) =>
        JsonlOpenError.IoError(obj.field("reason").flatMap(_.asString).getOrElse("io error"))
      case _ =>
        JsonlOpenError.IoError(JsonValue.stringify(json))
