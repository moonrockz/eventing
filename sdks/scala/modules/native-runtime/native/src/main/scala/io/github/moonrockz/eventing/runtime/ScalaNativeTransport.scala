package io.github.moonrockz.eventing.runtime

import scala.scalanative.unsafe.*
import scala.scalanative.unsigned.*

private[runtime] object EventingNativeTypes:
  type EventingEvent = CStruct10[
    ULong, // session_id @ 0 (uint64_t)
    ULong, // req_id @ 8 (uint64_t)
    ULong, // aux_id @ 16 (uint64_t)
    UInt, // kind @ 24 (uint32_t)
    CInt, // json_len @ 28
    Ptr[Byte], // json_ptr @ 32
    CInt, // blob_count @ 40
    CInt, // _pad0 @ 44
    Ptr[Ptr[Byte]], // blob_ptrs @ 48
    Ptr[CInt] // blob_lens @ 56
  ]

@link("eventing_native")
@extern
private[runtime] object EventingNativeFFI:
  def eventing_native_wire_version(): CInt = extern
  def eventing_native_open_session(): ULong = extern
  def eventing_native_close_session(session_id: ULong): CInt = extern
  def eventing_native_submit(
      session_id: ULong,
      req_id: ULong,
      op: UInt,
      handle_id: ULong,
      json_ptr: Ptr[Byte],
      json_len: CInt,
      blob_count: CInt,
      blob_ptrs: Ptr[Ptr[Byte]],
      blob_lens: Ptr[CInt]
  ): CInt = extern
  @blocking
  def eventing_native_next_event(
      session_id: ULong,
      out_event: Ptr[EventingNativeTypes.EventingEvent]
  ): CInt = extern
  def eventing_native_event_free(event: Ptr[EventingNativeTypes.EventingEvent]): Unit = extern

object ScalaNativeTransport extends NativeBridgeTransport:
  override def wireVersion(): Int =
    EventingNativeFFI.eventing_native_wire_version()

  override def openSession(): Long =
    EventingNativeFFI.eventing_native_open_session().toLong

  override def closeSession(sessionId: Long): Int =
    EventingNativeFFI.eventing_native_close_session(sessionId.toULong)

  override def submit(
      sessionId: Long,
      reqId: Long,
      op: Int,
      handleId: Long,
      jsonUtf8: Array[Byte],
      blobs: Vector[IArray[Byte]]
  ): Int =
    Zone.acquire { implicit z =>
      val jsonPtr: Ptr[Byte] =
        if jsonUtf8.isEmpty then null
        else
          val p = alloc[Byte](jsonUtf8.length)
          var i = 0
          while i < jsonUtf8.length do
            p(i) = jsonUtf8(i)
            i += 1
          p

      val blobCount = blobs.length
      val blobArrays: (Ptr[Ptr[Byte]], Ptr[CInt]) =
        if blobCount == 0 then (null, null)
        else
          val ptrs = alloc[Ptr[Byte]](blobCount)
          val lens = alloc[CInt](blobCount)
          var i = 0
          while i < blobCount do
            val b = blobs(i)
            lens(i) = b.length
            if b.isEmpty then ptrs(i) = null
            else
              val bp = alloc[Byte](b.length)
              var j = 0
              while j < b.length do
                bp(j) = b(j)
                j += 1
              ptrs(i) = bp
            i += 1
          (ptrs, lens)
      val blobPtrs = blobArrays._1
      val blobLens = blobArrays._2

      EventingNativeFFI.eventing_native_submit(
        sessionId.toULong,
        reqId.toULong,
        op.toUInt,
        handleId.toULong,
        jsonPtr,
        jsonUtf8.length,
        blobCount,
        blobPtrs,
        blobLens
      )
    }

  override def nextEvent(sessionId: Long): Either[NativeRuntimeError, RawNativeEvent] =
    Zone.acquire { implicit z =>
      val ev = alloc[EventingNativeTypes.EventingEvent]()
      val status = EventingNativeFFI.eventing_native_next_event(sessionId.toULong, ev)
      if status != NativeOpCodes.StatusOk then
        Left(
          NativeRuntimeError.SessionClosed(s"eventing_native_next_event returned status $status")
        )
      else
        try
          val sid = ev._1.toLong
          val reqId = ev._2.toLong
          val auxId = ev._3.toLong
          val kind = ev._4.toInt
          val jsonLen = ev._5
          val jsonPtr = ev._6
          val blobCount = ev._7
          val blobPtrs = ev._9
          val blobLens = ev._10

          val jsonBytes =
            if jsonLen <= 0 || jsonPtr == null then Array.emptyByteArray
            else
              val arr = new Array[Byte](jsonLen)
              var i = 0
              while i < jsonLen do
                arr(i) = jsonPtr(i)
                i += 1
              arr

          val blobs =
            if blobCount <= 0 || blobPtrs == null || blobLens == null then Vector.empty
            else
              val out = Vector.newBuilder[IArray[Byte]]
              var i = 0
              while i < blobCount do
                val blen = blobLens(i)
                val bptr = blobPtrs(i)
                if blen <= 0 || bptr == null then out += IArray.empty[Byte]
                else
                  val arr = new Array[Byte](blen)
                  var j = 0
                  while j < blen do
                    arr(j) = bptr(j)
                    j += 1
                  out += IArray.unsafeFromArray(arr)
                i += 1
              out.result()

          Right(RawNativeEvent(sid, reqId, auxId, kind, jsonBytes, blobs))
        finally EventingNativeFFI.eventing_native_event_free(ev)
    }
