package io.github.moonrockz.eventing.runtime

import java.lang.ref.Cleaner
import java.util.concurrent.{ExecutorService, Executors, ThreadFactory}
import java.util.concurrent.atomic.{AtomicBoolean, AtomicInteger}

private[runtime] object PlatformRuntimeSupport:
  private val cleaner: Cleaner = Cleaner.create()

  private final class HandleCloseAction(
      session: NativeBridgeSession,
      handleId: Long,
      closedFlag: AtomicBoolean
  ) extends Runnable:
    override def run(): Unit =
      if closedFlag.compareAndSet(false, true) then session.fireAndForgetHandleClose(handleId)

  def registerHandleCleanup(
      owner: NativeHandleOwner,
      session: NativeBridgeSession,
      handleId: Long,
      closedFlag: AtomicBoolean
  ): AutoCloseable =
    val cleanable = cleaner.register(owner, new HandleCloseAction(session, handleId, closedFlag))
    new AutoCloseable:
      override def close(): Unit = cleanable.clean()

  def newCallbackExecutor(prefix: String): ExecutorService =
    val counter = new AtomicInteger(1)
    Executors.newCachedThreadPool(
      new ThreadFactory:
        override def newThread(r: Runnable): Thread =
          val t = new Thread(r, s"$prefix-${counter.getAndIncrement()}")
          t.setDaemon(true)
          t
    )

  def newProjectionExecutor(prefix: String): ExecutorService =
    val _ = prefix
    Executors.newVirtualThreadPerTaskExecutor()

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
