package io.github.moonrockz.eventing.runtime

object NativeRuntime:
  lazy val shared: Either[NativeRuntimeError, NativeBridgeSession] =
    NativeBridgeSession.open(ScalaNativeTransport)

  def openNewSession(): Either[NativeRuntimeError, NativeBridgeSession] =
    NativeBridgeSession.open(ScalaNativeTransport)
