package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*

import java.lang.foreign.{Arena, MemoryLayout, MemorySegment, ValueLayout}
import java.nio.file.Path

final class PanamaNativeTransport private (
    private val bindings: PanamaBindings
) extends NativeBridgeTransport:

  override def wireVersion(): Int = bindings.wireVersion()

  override def openSession(): Long = bindings.openSession()

  override def closeSession(sessionId: Long): Int = bindings.closeSession(sessionId)

  override def submit(
      sessionId: Long,
      reqId: Long,
      op: Int,
      handleId: Long,
      jsonUtf8: Array[Byte],
      blobs: Vector[IArray[Byte]]
  ): Int =
    val arena = Arena.ofConfined()
    try
      val jsonSeg =
        if jsonUtf8.isEmpty then MemorySegment.NULL
        else
          val seg = arena.allocate(jsonUtf8.length.toLong, 1L)
          MemorySegment.copy(jsonUtf8, 0, seg, ValueLayout.JAVA_BYTE, 0L, jsonUtf8.length)
          seg

      val blobCount = blobs.length
      val (blobPtrsSeg, blobLensSeg) =
        if blobCount == 0 then (MemorySegment.NULL, MemorySegment.NULL)
        else
          val ptrs = arena.allocate(ValueLayout.ADDRESS, blobCount.toLong)
          val lens = arena.allocate(ValueLayout.JAVA_INT, blobCount.toLong)
          var i = 0
          while i < blobCount do
            val b = blobs(i)
            lens.setAtIndex(ValueLayout.JAVA_INT, i.toLong, b.length)
            if b.isEmpty then ptrs.setAtIndex(ValueLayout.ADDRESS, i.toLong, MemorySegment.NULL)
            else
              val bSeg = arena.allocate(b.length.toLong, 1L)
              val raw = IArray.genericWrapArray(b).toArray
              MemorySegment.copy(raw, 0, bSeg, ValueLayout.JAVA_BYTE, 0L, raw.length)
              ptrs.setAtIndex(ValueLayout.ADDRESS, i.toLong, bSeg)
            i += 1
          (ptrs, lens)

      bindings.submit(
        sessionId,
        reqId,
        op,
        handleId,
        jsonSeg,
        jsonUtf8.length,
        blobCount,
        blobPtrsSeg,
        blobLensSeg
      )
    finally arena.close()

  override def nextEvent(sessionId: Long): Either[NativeRuntimeError, RawNativeEvent] =
    val arena = Arena.ofConfined()
    try
      val evSeg = arena.allocate(PanamaNativeTransport.EventStructLayout)
      val status = bindings.nextEvent(sessionId, evSeg)
      if status != NativeOpCodes.StatusOk then
        Left(
          NativeRuntimeError.SessionClosed(s"eventing_native_next_event returned status $status")
        )
      else
        try
          val sid = evSeg.get(ValueLayout.JAVA_LONG, PanamaNativeTransport.OffSessionId)
          val reqId = evSeg.get(ValueLayout.JAVA_LONG, PanamaNativeTransport.OffReqId)
          val auxId = evSeg.get(ValueLayout.JAVA_LONG, PanamaNativeTransport.OffAuxId)
          val kind = evSeg.get(ValueLayout.JAVA_INT, PanamaNativeTransport.OffKind)
          val jsonLen = evSeg.get(ValueLayout.JAVA_INT, PanamaNativeTransport.OffJsonLen)
          val jsonPtr = evSeg.get(ValueLayout.ADDRESS, PanamaNativeTransport.OffJsonPtr)
          val blobCount = evSeg.get(ValueLayout.JAVA_INT, PanamaNativeTransport.OffBlobCount)
          val blobPtrsAddr = evSeg.get(ValueLayout.ADDRESS, PanamaNativeTransport.OffBlobPtrs)
          val blobLensAddr = evSeg.get(ValueLayout.ADDRESS, PanamaNativeTransport.OffBlobLens)

          val jsonBytes =
            if jsonLen <= 0 || jsonPtr == MemorySegment.NULL then Array.emptyByteArray
            else
              val sized = jsonPtr.reinterpret(jsonLen.toLong)
              val out = new Array[Byte](jsonLen)
              MemorySegment.copy(sized, ValueLayout.JAVA_BYTE, 0L, out, 0, jsonLen)
              out

          val blobs =
            if blobCount <= 0 || blobPtrsAddr == MemorySegment.NULL || blobLensAddr == MemorySegment.NULL
            then Vector.empty
            else
              val ptrs = blobPtrsAddr.reinterpret(blobCount.toLong * ValueLayout.ADDRESS.byteSize())
              val lens =
                blobLensAddr.reinterpret(blobCount.toLong * ValueLayout.JAVA_INT.byteSize())
              val out = Vector.newBuilder[IArray[Byte]]
              var i = 0
              while i < blobCount do
                val blen = lens.getAtIndex(ValueLayout.JAVA_INT, i.toLong)
                val bptr = ptrs.getAtIndex(ValueLayout.ADDRESS, i.toLong)
                if blen <= 0 || bptr == MemorySegment.NULL then out += IArray.empty[Byte]
                else
                  val sized = bptr.reinterpret(blen.toLong)
                  val arr = new Array[Byte](blen)
                  MemorySegment.copy(sized, ValueLayout.JAVA_BYTE, 0L, arr, 0, blen)
                  out += IArray.unsafeFromArray(arr)
                i += 1
              out.result()

          Right(RawNativeEvent(sid, reqId, auxId, kind, jsonBytes, blobs))
        finally bindings.eventFree(evSeg)
    catch
      case err: Throwable =>
        val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
        Left(
          NativeRuntimeError.BridgeFault(
            BridgeError(BridgeErrorCode.Internal, s"FFM nextEvent failed: $msg")
          )
        )
    finally arena.close()

object PanamaNativeTransport:
  final val OffSessionId: Long = 0L
  final val OffReqId: Long = 8L
  final val OffAuxId: Long = 16L
  final val OffKind: Long = 24L
  final val OffJsonLen: Long = 28L
  final val OffJsonPtr: Long = 32L
  final val OffBlobCount: Long = 40L
  final val OffPad0: Long = 44L
  final val OffBlobPtrs: Long = 48L
  final val OffBlobLens: Long = 56L

  val EventStructLayout: MemoryLayout = MemoryLayout.structLayout(
    ValueLayout.JAVA_LONG.withName("session_id"),
    ValueLayout.JAVA_LONG.withName("req_id"),
    ValueLayout.JAVA_LONG.withName("aux_id"),
    ValueLayout.JAVA_INT.withName("kind"),
    ValueLayout.JAVA_INT.withName("json_len"),
    ValueLayout.ADDRESS.withName("json_ptr"),
    ValueLayout.JAVA_INT.withName("blob_count"),
    ValueLayout.JAVA_INT.withName("_pad0"),
    ValueLayout.ADDRESS.withName("blob_ptrs"),
    ValueLayout.ADDRESS.withName("blob_lens")
  )

  def load(libraryPath: Path): Either[NativeRuntimeError, PanamaNativeTransport] =
    try Right(new PanamaNativeTransport(new PanamaBindings(libraryPath)))
    catch
      case err: Throwable =>
        val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
        Left(
          NativeRuntimeError.LibraryLoadError(
            s"failed to load $libraryPath via Panama FFM: $msg"
          )
        )
