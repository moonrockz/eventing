package io.github.moonrockz.eventing.runtime;

import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.file.Path;

final class PanamaBindings {
  private final MethodHandle wireVersionHandle;
  private final MethodHandle openSessionHandle;
  private final MethodHandle closeSessionHandle;
  private final MethodHandle submitHandle;
  private final MethodHandle nextEventHandle;
  private final MethodHandle eventFreeHandle;

  PanamaBindings(Path libraryPath) {
    Linker linker = Linker.nativeLinker();
    SymbolLookup lookup = SymbolLookup.libraryLookup(libraryPath, Arena.global());

    this.wireVersionHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_wire_version",
            FunctionDescriptor.of(ValueLayout.JAVA_INT));
    this.openSessionHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_open_session",
            FunctionDescriptor.of(ValueLayout.JAVA_LONG));
    this.closeSessionHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_close_session",
            FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.JAVA_LONG));
    this.submitHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_submit",
            FunctionDescriptor.of(
                ValueLayout.JAVA_INT,
                ValueLayout.JAVA_LONG,
                ValueLayout.JAVA_LONG,
                ValueLayout.JAVA_INT,
                ValueLayout.JAVA_LONG,
                ValueLayout.ADDRESS,
                ValueLayout.JAVA_INT,
                ValueLayout.JAVA_INT,
                ValueLayout.ADDRESS,
                ValueLayout.ADDRESS));
    this.nextEventHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_next_event",
            FunctionDescriptor.of(
                ValueLayout.JAVA_INT,
                ValueLayout.JAVA_LONG,
                ValueLayout.ADDRESS));
    this.eventFreeHandle =
        downcall(linker, lookup, libraryPath, "eventing_native_event_free",
            FunctionDescriptor.ofVoid(ValueLayout.ADDRESS));
  }

  private static MethodHandle downcall(
      Linker linker,
      SymbolLookup lookup,
      Path libraryPath,
      String name,
      FunctionDescriptor desc) {
    MemorySegment sym =
        lookup
            .find(name)
            .orElseThrow(
                () -> new UnsatisfiedLinkError("Missing symbol '" + name + "' in " + libraryPath));
    return linker.downcallHandle(sym, desc);
  }

  int wireVersion() throws Throwable {
    return (int) wireVersionHandle.invokeExact();
  }

  long openSession() throws Throwable {
    return (long) openSessionHandle.invokeExact();
  }

  int closeSession(long sessionId) throws Throwable {
    return (int) closeSessionHandle.invokeExact(sessionId);
  }

  int submit(
      long sessionId,
      long reqId,
      int op,
      long handleId,
      MemorySegment jsonPtr,
      int jsonLen,
      int blobCount,
      MemorySegment blobPtrs,
      MemorySegment blobLens)
      throws Throwable {
    return (int)
        submitHandle.invokeExact(
            sessionId, reqId, op, handleId, jsonPtr, jsonLen, blobCount, blobPtrs, blobLens);
  }

  int nextEvent(long sessionId, MemorySegment outEvent) throws Throwable {
    return (int) nextEventHandle.invokeExact(sessionId, outEvent);
  }

  void eventFree(MemorySegment event) throws Throwable {
    eventFreeHandle.invokeExact(event);
  }
}
