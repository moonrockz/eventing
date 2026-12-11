package io.github.moonrockz.eventing.runtime

import java.nio.file.Path

object NativeRuntime:
  private lazy val defaultTransport: Either[NativeRuntimeError, PanamaNativeTransport] =
    NativeLibraryLoader.resolveLibraryPath().flatMap(PanamaNativeTransport.load)

  lazy val shared: Either[NativeRuntimeError, NativeBridgeSession] =
    defaultTransport.flatMap(NativeBridgeSession.open)

  def openNewSession(): Either[NativeRuntimeError, NativeBridgeSession] =
    defaultTransport.flatMap(NativeBridgeSession.open)

  def openSessionFromLibrary(libraryPath: Path): Either[NativeRuntimeError, NativeBridgeSession] =
    PanamaNativeTransport.load(libraryPath).flatMap(NativeBridgeSession.open)
