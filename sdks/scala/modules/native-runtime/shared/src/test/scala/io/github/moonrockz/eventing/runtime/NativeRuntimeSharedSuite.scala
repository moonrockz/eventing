package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*
import munit.FunSuite

import java.util.concurrent.{CountDownLatch, TimeUnit}
import scala.concurrent.{Await, ExecutionContext, Future}
import scala.concurrent.duration.*

class NativeRuntimeSharedSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  private def session: NativeBridgeSession =
    NativeRuntime.shared.fold(e => fail(s"NativeRuntime.shared failed: $e"), identity)

  test("wireVersion mismatch returns typed WireVersionMismatch error") {
    val badTransport = new NativeBridgeTransport:
      override def wireVersion(): Int = 999
      override def openSession(): Long = 1L
      override def closeSession(sessionId: Long): Int = 0
      override def submit(
          sessionId: Long,
          reqId: Long,
          op: Int,
          handleId: Long,
          jsonUtf8: Array[Byte],
          blobs: Vector[IArray[Byte]]
      ): Int = 0
      override def nextEvent(sessionId: Long): Either[NativeRuntimeError, RawNativeEvent] =
        Left(NativeRuntimeError.SessionClosed("fake"))

    assertEquals(
      NativeBridgeSession.open(badTransport),
      Left(NativeRuntimeError.WireVersionMismatch(NativeOpCodes.WireVersion, 999))
    )
  }

  test("strict UTF-8 rejects lone UTF-16 surrogates before crossing FFI") {
    val badStr = "\ud800"
    assert(StrictUtf8.encode(badStr).left.exists(_.isInstanceOf[NativeRuntimeError.InvalidUtf8]))
    for res <- session.request(NativeOpCodes.OpCoreValidatePrimitive, 0L, badStr)
    yield assert(res.left.exists(_.isInstanceOf[NativeRuntimeError.InvalidUtf8]))
  }

  test("concurrent multi-threaded requests and binary sidecar immutability work cleanly") {
    val s = session
    val futs = (1 to 16).map { i =>
      NativeBridgeSession
        .validatePrimitive(s, "streamId", JsonValue.Str(s"order-$i"))
        .map { res =>
          val doc = res.fold(e => fail(s"validate failed: $e"), identity)
          assertEquals(doc.field("ok"), Some(JsonValue.Str(s"order-$i")))
        }
    }

    val openCfg = JsonValue.stringify(
      JsonValue.obj(
        "storage" -> WireCodec.unitVariant("memory"),
        "clockMode" -> JsonValue.Str("fixed"),
        "initialMillis" -> JsonValue.Str("1000")
      )
    )
    for
      _ <- Future.sequence(futs)
      opened <- s.request(NativeOpCodes.OpSqliteOpen, 0L, openCfg)
      openDoc = JsonValue.parse(opened.toOption.get.json).toOption.get
      handleId = openDoc.field("ok").flatMap(_.field("handleId")).flatMap(_.asString).get.toLong
      rawBytes = Array[Byte](10, 20, 30, 40)
      ct = ContentType("application/octet-stream").toOption.get
      proposed = ProposedEvent(
        EventId("ev-bin-1").toOption.get,
        EventType("BinEvent").toOption.get,
        Payload.binary(rawBytes, ct)
      )
      _ = { rawBytes(0) = 99 }
      blobsBuf = scala.collection.mutable.ArrayBuffer.empty[IArray[Byte]]
      appendReq = JsonValue.obj(
        "streamId" -> JsonValue.Str("bin-stream"),
        "expectedVersion" -> WireCodec.encodeExpectedVersion(ExpectedVersion.NoStream),
        "events" -> JsonValue.arr(WireCodec.encodeProposedEvent(proposed, blobsBuf))
      )
      appReply <- s.request(
        NativeOpCodes.OpSqliteAppend,
        handleId,
        JsonValue.stringify(appendReq),
        blobsBuf.toVector
      )
      _ = assert(
        appReply.toOption
          .flatMap(r => JsonValue.parse(r.json).toOption)
          .flatMap(_.field("ok"))
          .isDefined,
        s"append failed: $appReply"
      )
      readReply <- s.request(
        NativeOpCodes.OpSqliteReadStream,
        handleId,
        JsonValue.stringify(JsonValue.obj("streamId" -> JsonValue.Str("bin-stream")))
      )
      r = readReply.fold(e => fail(s"read failed: $e"), identity)
      _ = assertEquals(r.blobs.length, 1)
      _ = assertEquals(r.blobs.head.toSeq, Seq[Byte](10, 20, 30, 40))
      _ <- s.request(NativeOpCodes.OpSqliteClose, handleId, "{}")
    yield ()
  }

  test("ExecutionContext.parasitic blocking callback does not stall the dispatcher thread") {
    val s = session
    val started = new CountDownLatch(1)
    val release = new CountDownLatch(1)
    @volatile var callbackThreadName = ""

    // Attach ExecutionContext.parasitic directly to s.request(...) off the test thread so
    // even if s.request completes synchronously before .map runs, the test thread stays unblocked.
    val firstPromise = scala.concurrent.Promise[Either[NativeRuntimeError, NativeReply]]()
    val rawReq = """{"kind":"streamId","value":"p-1"}"""
    val launcher = new Thread(
      new Runnable:
        override def run(): Unit =
          val f = s
            .request(NativeOpCodes.OpCoreValidatePrimitive, 0L, rawReq)
            .map { res =>
              callbackThreadName = Thread.currentThread().getName
              started.countDown()
              val awaited = release.await(5, TimeUnit.SECONDS)
              assert(awaited, "parasitic callback release timed out")
              res
            }(using ExecutionContext.parasitic)
          val _ = firstPromise.completeWith(f)
    )
    launcher.setDaemon(true)
    launcher.start()

    assert(started.await(5, TimeUnit.SECONDS), "first callback never started")
    assert(
      !callbackThreadName.startsWith("eventing-native-dispatch-"),
      s"parasitic callback ran on dispatcher thread: $callbackThreadName"
    )
    // Second request MUST complete promptly directly via the dispatcher + callbackExecutor
    // even while first parasitic callback is blocked!
    val secondReply = Await.result(
      s.request(NativeOpCodes.OpCoreValidatePrimitive, 0L, """{"kind":"streamId","value":"p-2"}"""),
      5.seconds
    )
    val secondOk =
      secondReply.toOption.flatMap(r => JsonValue.parse(r.json).toOption).flatMap(_.field("ok"))
    assertEquals(secondOk, Some(JsonValue.Str("p-2")))
    release.countDown()
    val firstRes = Await.result(firstPromise.future, 5.seconds)
    assert(firstRes.isRight, s"first request failed: $firstRes")
  }

  test(
    "invalidHandle, wrongHandleKind, and closed session return distinct BridgeFault / SessionClosed"
  ) {
    val iso = NativeRuntime.openNewSession().fold(e => fail(s"openNewSession failed: $e"), identity)
    try
      val invalidReply = Await.result(
        iso.request(NativeOpCodes.OpSqliteIsClosed, 999999L, "{}"),
        5.seconds
      )
      val invalidParsed = NativeBridgeSession.parseReply(
        invalidReply.toOption.get,
        (j, _) => Right(j),
        WireCodec.decodeEventStoreError
      )
      assert(
        invalidParsed.left.exists {
          case Left(
                NativeRuntimeError.BridgeFault(BridgeError(BridgeErrorCode.InvalidHandle, _))
              ) =>
            true
          case _ => false
        },
        s"expected BridgeFault(InvalidHandle), got $invalidParsed"
      )

      // Open SQLite handle, then call JSONL op on it -> WrongHandleKind
      val openCfg = JsonValue.stringify(
        JsonValue.obj(
          "storage" -> WireCodec.unitVariant("memory"),
          "clockMode" -> JsonValue.Str("system"),
          "initialMillis" -> JsonValue.Str("0")
        )
      )
      val opened = Await.result(iso.request(NativeOpCodes.OpSqliteOpen, 0L, openCfg), 5.seconds)
      val hid = JsonValue
        .parse(opened.toOption.get.json)
        .toOption
        .get
        .field("ok")
        .flatMap(_.field("handleId"))
        .flatMap(_.asString)
        .get
        .toLong

      val wrongReply = Await.result(
        iso.request(NativeOpCodes.OpJsonlIsClosed, hid, "{}"),
        5.seconds
      )
      val wrongParsed = NativeBridgeSession.parseReply(
        wrongReply.toOption.get,
        (j, _) => Right(j),
        WireCodec.decodeEventStoreError
      )
      assert(
        wrongParsed.left.exists {
          case Left(
                NativeRuntimeError.BridgeFault(BridgeError(BridgeErrorCode.WrongHandleKind, _))
              ) =>
            true
          case _ => false
        },
        s"expected BridgeFault(WrongHandleKind), got $wrongParsed"
      )

      iso.close()
      assertEquals(iso.isClosed, true)
      val afterClose = Await.result(
        iso.request(
          NativeOpCodes.OpCoreValidatePrimitive,
          0L,
          """{"kind":"streamId","value":"a"}"""
        ),
        5.seconds
      )
      assert(afterClose.left.exists(_.isInstanceOf[NativeRuntimeError.SessionClosed]))
    finally iso.close()
  }
