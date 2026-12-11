package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*

import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.{CharacterCodingException, CodingErrorAction, StandardCharsets}
import java.util.concurrent.atomic.AtomicBoolean

enum NativeRuntimeError derives CanEqual:
  case LibraryLoadError(reason: String)
  case InvalidUtf8(reason: String)
  case WireVersionMismatch(expected: Int, actual: Int)
  case SessionClosed(reason: String)
  case SubmitError(status: Int, reason: String)
  case BridgeFault(error: BridgeError)

  def message: String = this match
    case LibraryLoadError(r) => s"native library load error: $r"
    case InvalidUtf8(r) => s"invalid UTF-8: $r"
    case WireVersionMismatch(e, a) => s"native bridge wire version mismatch: expected $e, got $a"
    case SessionClosed(r) => s"native bridge session closed: $r"
    case SubmitError(s, r) => s"native submit failed ($s): $r"
    case BridgeFault(e) => s"native bridge fault (${e.code}): ${e.reason}"

final case class NativeReply(
    json: String,
    blobs: Vector[IArray[Byte]]
) derives CanEqual

final case class ProjectionInvoke(
    invokeId: Long,
    txId: Long,
    kind: Int,
    json: String,
    blobs: Vector[IArray[Byte]]
) derives CanEqual

private[runtime] final case class RawNativeEvent(
    sessionId: Long,
    reqId: Long,
    auxId: Long,
    kind: Int,
    jsonBytes: Array[Byte],
    blobs: Vector[IArray[Byte]]
)

object StrictUtf8:
  def encode(text: String): Either[NativeRuntimeError, Array[Byte]] =
    val encoder = StandardCharsets.UTF_8
      .newEncoder()
      .onMalformedInput(CodingErrorAction.REPORT)
      .onUnmappableCharacter(CodingErrorAction.REPORT)
    try
      val buf = encoder.encode(CharBuffer.wrap(text))
      val out = new Array[Byte](buf.remaining())
      buf.get(out)
      Right(out)
    catch
      case err: CharacterCodingException =>
        Left(
          NativeRuntimeError.InvalidUtf8(
            Option(err.getMessage).filter(_.nonEmpty).getOrElse("malformed UTF-16 sequence")
          )
        )

  def decode(bytes: Array[Byte]): Either[NativeRuntimeError, String] =
    val decoder = StandardCharsets.UTF_8
      .newDecoder()
      .onMalformedInput(CodingErrorAction.REPORT)
      .onUnmappableCharacter(CodingErrorAction.REPORT)
    try Right(decoder.decode(ByteBuffer.wrap(bytes)).toString)
    catch
      case err: CharacterCodingException =>
        Left(
          NativeRuntimeError.InvalidUtf8(
            Option(err.getMessage).filter(_.nonEmpty).getOrElse("malformed UTF-8 sequence")
          )
        )

/** Shared handle ownership cell referenced by a parent database/store/pool and all of its derived
  * views so automatic cleanup only releases the native handle after every live reference is
  * unreachable.
  */
final class NativeHandleOwner private[runtime] (
    val session: NativeBridgeSession,
    val handleId: Long
):
  private val closedFlag = new AtomicBoolean(false)
  private[runtime] val cleanupToken: AutoCloseable =
    PlatformRuntimeSupport.registerHandleCleanup(this, session, handleId, closedFlag)

  def isMarkedClosed: Boolean = closedFlag.get()

  def markClosed(): Boolean = closedFlag.compareAndSet(false, true)

  def closeAsync(): scala.concurrent.Future[Either[NativeRuntimeError, NativeReply]] =
    if closedFlag.compareAndSet(false, true) then
      try cleanupToken.close()
      catch case _: Throwable => ()
      session.request(NativeOpCodes.OpHandleClose, handleId, "{}")
    else scala.concurrent.Future.successful(Right(NativeReply("""{"ok":null}""", Vector.empty)))
