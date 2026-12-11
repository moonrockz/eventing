package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*
import munit.FunSuite

import scala.concurrent.{ExecutionContext, Future}

class NativeRuntimeNativeSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  test("Scala Native concurrent multi-threaded stress and GC pressure complete cleanly") {
    val s = NativeRuntime.shared.fold(e => fail(s"NativeRuntime.shared failed: $e"), identity)
    val futs = (1 to 32).map { i =>
      Future {
        // Allocate short-lived buffers to exercise Immix GC while native calls run
        val noise = Array.fill[Byte](4096)((i & 0xff).toByte)
        assertEquals(noise.length, 4096)
      }.flatMap { _ =>
        NativeBridgeSession
          .validatePrimitive(s, "streamId", JsonValue.Str(s"native-stress-$i"))
          .map { res =>
            val doc = res.fold(e => fail(s"stress call $i failed: $e"), identity)
            assertEquals(doc.field("ok"), Some(JsonValue.Str(s"native-stress-$i")))
          }
      }
    }
    Future.sequence(futs).map(rs => assertEquals(rs.length, 32))
  }
