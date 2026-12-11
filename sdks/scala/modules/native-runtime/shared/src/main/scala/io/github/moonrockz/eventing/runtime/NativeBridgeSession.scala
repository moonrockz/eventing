package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*

import java.util.concurrent.{ConcurrentHashMap, ExecutorService}
import java.util.concurrent.atomic.{AtomicBoolean, AtomicLong}
import scala.concurrent.{ExecutionContext, Future, Promise}

trait NativeBridgeTransport:
  def wireVersion(): Int
  def openSession(): Long
  def closeSession(sessionId: Long): Int
  def submit(
      sessionId: Long,
      reqId: Long,
      op: Int,
      handleId: Long,
      jsonUtf8: Array[Byte],
      blobs: Vector[IArray[Byte]]
  ): Int
  def nextEvent(sessionId: Long): Either[NativeRuntimeError, RawNativeEvent]

final class NativeBridgeSession private[runtime] (
    private val transport: NativeBridgeTransport,
    val sessionId: Long
):
  private val nextReqId = new AtomicLong(1L)
  private val closed = new AtomicBoolean(false)
  private val inFlight =
    new ConcurrentHashMap[Long, Promise[Either[NativeRuntimeError, NativeReply]]]()
  private val projectionHandlers =
    new ConcurrentHashMap[Long, ProjectionInvoke => Unit]()

  private val callbackExecutor: ExecutorService =
    PlatformRuntimeSupport.newCallbackExecutor(s"eventing-native-cb-$sessionId")
  private val projectionExecutor: ExecutorService =
    PlatformRuntimeSupport.newProjectionExecutor(s"eventing-native-proj-$sessionId")

  private val dispatcherThread: Thread =
    val t = new Thread(
      new Runnable:
        override def run(): Unit = dispatchLoop()
      ,
      s"eventing-native-dispatch-$sessionId"
    )
    t.setDaemon(true)
    t.start()
    t

  def isClosed: Boolean = closed.get()

  def ownHandle(handleId: Long): NativeHandleOwner =
    new NativeHandleOwner(this, handleId)

  def executeOnProjectionThread(task: => Unit): Unit =
    projectionExecutor.execute(
      new Runnable:
        override def run(): Unit = task
    )

  def request(
      op: Int,
      handleId: Long,
      json: String,
      blobs: Vector[IArray[Byte]] = Vector.empty
  ): Future[Either[NativeRuntimeError, NativeReply]] =
    requestWithProjectionHandler(op, handleId, json, blobs, None)

  def requestWithProjectionHandler(
      op: Int,
      handleId: Long,
      json: String,
      blobs: Vector[IArray[Byte]],
      onProjectionInvoke: Option[ProjectionInvoke => Unit]
  ): Future[Either[NativeRuntimeError, NativeReply]] =
    if closed.get() then
      Future.successful(Left(NativeRuntimeError.SessionClosed("session is closed")))
    else
      StrictUtf8.encode(json) match
        case Left(utf8Err) => Future.successful(Left(utf8Err))
        case Right(utf8Bytes) =>
          val reqId = nextReqId.getAndIncrement()
          val promise = Promise[Either[NativeRuntimeError, NativeReply]]()
          inFlight.put(reqId, promise)
          onProjectionInvoke.foreach(h => projectionHandlers.put(reqId, h))
          val status =
            try transport.submit(sessionId, reqId, op, handleId, utf8Bytes, blobs)
            catch
              case err: Throwable =>
                inFlight.remove(reqId)
                projectionHandlers.remove(reqId)
                val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
                return Future.successful(
                  Left(NativeRuntimeError.SubmitError(NativeOpCodes.ErrInvalidArg, msg))
                )
          if status != NativeOpCodes.StatusOk then
            inFlight.remove(reqId)
            projectionHandlers.remove(reqId)
            val err =
              if status == NativeOpCodes.ErrSessionClosed then
                NativeRuntimeError.SessionClosed("bridge rejected submit on closed session")
              else
                NativeRuntimeError.SubmitError(status, s"eventing_native_submit returned $status")
            Future.successful(Left(err))
          else promise.future

  def fireAndForgetHandleClose(handleId: Long): Unit =
    if !closed.get() then
      val reqId = nextReqId.getAndIncrement()
      val emptyJson = Array[Byte]('{'.toByte, '}'.toByte)
      try
        val _ = transport.submit(
          sessionId,
          reqId,
          NativeOpCodes.OpHandleClose,
          handleId,
          emptyJson,
          Vector.empty
        )
      catch case _: Throwable => ()

  @volatile private var unregisterShutdownHook: () => Unit = () => ()

  private[runtime] def setShutdownHookUnregister(fn: () => Unit): Unit =
    unregisterShutdownHook = fn

  def close(): Unit =
    if closed.compareAndSet(false, true) then
      unregisterShutdownHook()
      unregisterShutdownHook = () => ()
      try
        val _ = transport.closeSession(sessionId)
      catch case _: Throwable => ()
      try dispatcherThread.join(5000L)
      catch case _: Throwable => ()
      failAllInFlight(NativeRuntimeError.SessionClosed("session closed"))
      projectionHandlers.clear()
      callbackExecutor.shutdown()
      projectionExecutor.shutdown()

  private def failAllInFlight(err: NativeRuntimeError): Unit =
    val it = inFlight.entrySet().iterator()
    while it.hasNext do
      val entry = it.next()
      val p = inFlight.remove(entry.getKey)
      if p != null then completeOffDispatcher(p, Left(err))

  private def completeOffDispatcher(
      promise: Promise[Either[NativeRuntimeError, NativeReply]],
      result: Either[NativeRuntimeError, NativeReply]
  ): Unit =
    try
      callbackExecutor.execute(
        new Runnable:
          override def run(): Unit =
            val _ = promise.trySuccess(result)
      )
    catch
      case _: Throwable =>
        val _ = promise.trySuccess(result)

  private def dispatchLoop(): Unit =
    var running = true
    while running do
      transport.nextEvent(sessionId) match
        case Left(err) =>
          closed.set(true)
          failAllInFlight(err)
          running = false
        case Right(ev) =>
          ev.kind match
            case NativeOpCodes.EventShutdown =>
              closed.set(true)
              failAllInFlight(NativeRuntimeError.SessionClosed("bridge emitted shutdown"))
              running = false
            case NativeOpCodes.EventResponse =>
              projectionHandlers.remove(ev.reqId)
              val promise = inFlight.remove(ev.reqId)
              if promise != null then
                val decoded = StrictUtf8.decode(ev.jsonBytes).map(NativeReply(_, ev.blobs))
                completeOffDispatcher(promise, decoded)
            case NativeOpCodes.EventSqliteProjInvoke | NativeOpCodes.EventPgProjInvoke =>
              StrictUtf8.decode(ev.jsonBytes) match
                case Left(utf8Err) =>
                  val failOp =
                    if ev.kind == NativeOpCodes.EventSqliteProjInvoke then
                      NativeOpCodes.OpSqliteProjComplete
                    else NativeOpCodes.OpPgProjComplete
                  val errJson = JsonValue.stringify(
                    JsonValue.obj(
                      "err" -> WireCodec.encodeEventStoreError(
                        EventStoreError.StorageError(utf8Err.message)
                      )
                    )
                  )
                  val _ = request(failOp, ev.auxId, errJson)
                case Right(jsonStr) =>
                  val invoke = ProjectionInvoke(ev.reqId, ev.auxId, ev.kind, jsonStr, ev.blobs)
                  val parentReqIdOpt = JsonValue
                    .parse(jsonStr)
                    .toOption
                    .flatMap(_.field("parentReqId"))
                    .flatMap(_.asString)
                    .flatMap(_.toLongOption)
                  val handler = parentReqIdOpt.flatMap(id => Option(projectionHandlers.get(id)))
                  handler match
                    case Some(fn) =>
                      executeOnProjectionThread {
                        try fn(invoke)
                        catch
                          case err: Throwable =>
                            val failOp =
                              if ev.kind == NativeOpCodes.EventSqliteProjInvoke then
                                NativeOpCodes.OpSqliteProjComplete
                              else NativeOpCodes.OpPgProjComplete
                            val msg = Option(err.getMessage)
                              .filter(_.nonEmpty)
                              .getOrElse(err.getClass.getName)
                            val errJson = JsonValue.stringify(
                              JsonValue.obj(
                                "err" -> WireCodec.encodeEventStoreError(
                                  EventStoreError.StorageError(s"projection handler crashed: $msg")
                                )
                              )
                            )
                            val _ = request(failOp, ev.auxId, errJson)
                      }
                    case None =>
                      val failOp =
                        if ev.kind == NativeOpCodes.EventSqliteProjInvoke then
                          NativeOpCodes.OpSqliteProjComplete
                        else NativeOpCodes.OpPgProjComplete
                      val errJson = JsonValue.stringify(
                        JsonValue.obj(
                          "err" -> WireCodec.encodeEventStoreError(
                            EventStoreError.StorageError(
                              s"no projection handler registered for tx ${ev.auxId} (parentReqId=$parentReqIdOpt)"
                            )
                          )
                        )
                      )
                      val _ = request(failOp, ev.auxId, errJson)
            case _ => ()

object NativeBridgeSession:
  def open(transport: NativeBridgeTransport): Either[NativeRuntimeError, NativeBridgeSession] =
    try
      val ver = transport.wireVersion()
      if ver != NativeOpCodes.WireVersion then
        Left(NativeRuntimeError.WireVersionMismatch(NativeOpCodes.WireVersion, ver))
      else
        val sid = transport.openSession()
        if sid == 0L then
          Left(
            NativeRuntimeError.LibraryLoadError(
              "eventing_native_open_session returned 0 (init failed)"
            )
          )
        else
          val session = new NativeBridgeSession(transport, sid)
          session.setShutdownHookUnregister(PlatformRuntimeSupport.registerShutdownHook(session))
          Right(session)
    catch
      case err: Throwable =>
        val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
        Left(NativeRuntimeError.BridgeFault(BridgeError(BridgeErrorCode.Internal, msg)))

  /** Parse a `NativeReply` envelope into `Ok`, domain `Err`, or `BridgeFault`. */
  def parseReply[A, E](
      reply: NativeReply,
      decodeOk: (JsonValue, Vector[IArray[Byte]]) => Either[WireCodecError, A],
      decodeErr: JsonValue => Either[WireCodecError, E]
  ): Either[Either[NativeRuntimeError, E], A] =
    JsonValue.parse(reply.json) match
      case Left(parseErr) =>
        Left(
          Left(
            NativeRuntimeError.BridgeFault(
              BridgeError(BridgeErrorCode.Internal, s"invalid bridge reply JSON: $parseErr")
            )
          )
        )
      case Right(doc) =>
        WireCodec.decodeEnvelope(doc, decodeOk(_, reply.blobs), decodeErr) match
          case Left(werr) =>
            Left(
              Left(
                NativeRuntimeError.BridgeFault(BridgeError(BridgeErrorCode.Internal, werr.reason))
              )
            )
          case Right(WireReply.Ok(a)) => Right(a)
          case Right(WireReply.Err(e)) => Left(Right(e))
          case Right(WireReply.BridgeFailure(b)) => Left(Left(NativeRuntimeError.BridgeFault(b)))

  /** Validate a core primitive against MoonBit via `OP_CORE_VALIDATE_PRIMITIVE`. */
  def validatePrimitive(
      session: NativeBridgeSession,
      kind: String,
      valueJson: JsonValue
  )(using ExecutionContext): Future[Either[NativeRuntimeError, JsonValue]] =
    val req = JsonValue.obj("kind" -> JsonValue.Str(kind), "value" -> valueJson)
    session.request(NativeOpCodes.OpCoreValidatePrimitive, 0L, JsonValue.stringify(req)).map {
      case Left(err) => Left(err)
      case Right(reply) =>
        JsonValue.parse(reply.json) match
          case Left(e) =>
            Left(NativeRuntimeError.BridgeFault(BridgeError(BridgeErrorCode.Internal, e.toString)))
          case Right(doc) => Right(doc)
    }
