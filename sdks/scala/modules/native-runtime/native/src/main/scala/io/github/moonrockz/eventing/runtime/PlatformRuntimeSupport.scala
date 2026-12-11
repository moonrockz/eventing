package io.github.moonrockz.eventing.runtime

import java.util.concurrent.{ExecutorService, Executors, ThreadFactory}
import java.util.concurrent.atomic.{AtomicBoolean, AtomicInteger}

private[runtime] object PlatformRuntimeSupport:
  private val noopCloseable: AutoCloseable = new AutoCloseable:
    override def close(): Unit = ()

  def registerHandleCleanup(
      owner: NativeHandleOwner,
      session: NativeBridgeSession,
      handleId: Long,
      closedFlag: AtomicBoolean
  ): AutoCloseable =
    val _ = (owner, session, handleId, closedFlag)
    noopCloseable

  private def daemonCachedPool(prefix: String): ExecutorService =
    val counter = new AtomicInteger(1)
    Executors.newCachedThreadPool(
      new ThreadFactory:
        override def newThread(r: Runnable): Thread =
          val t = new Thread(r, s"$prefix-${counter.getAndIncrement()}")
          t.setDaemon(true)
          t
    )

  def newCallbackExecutor(prefix: String): ExecutorService = daemonCachedPool(prefix)

  def newProjectionExecutor(prefix: String): ExecutorService = daemonCachedPool(prefix)

  def registerShutdownHook(session: NativeBridgeSession): () => Unit =
    val hook = new Thread(
      new Runnable:
        override def run(): Unit = session.close()
      ,
      s"eventing-native-shutdown-${session.sessionId}"
    )
    try
      Runtime.getRuntime.addShutdownHook(hook)
      () =>
        if Thread.currentThread() ne hook then
          try
            val _ = Runtime.getRuntime.removeShutdownHook(hook)
          catch case _: IllegalStateException => ()
    catch case _: IllegalStateException => () => ()
