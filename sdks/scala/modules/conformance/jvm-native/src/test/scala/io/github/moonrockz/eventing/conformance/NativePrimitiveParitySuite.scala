package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.runtime.*
import munit.FunSuite

import scala.concurrent.{ExecutionContext, Future}

class NativePrimitiveParitySuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  test(
    "all 15 Scala 3 core primitive smart constructors match MoonBit OP_CORE_VALIDATE_PRIMITIVE"
  ) {
    val session = NativeRuntime.shared.fold(e => fail(s"NativeRuntime.shared failed: $e"), identity)
    val checks = PrimitiveParityVectors.allCases.map { c =>
      val valueJson = JsonValue
        .parse(c.inputJson)
        .fold(e => fail(s"invalid test input JSON ${c.inputJson}: $e"), identity)
      NativeBridgeSession.validatePrimitive(session, c.kind, valueJson).map { res =>
        val doc = res.fold(e => fail(s"bridge error on ${c.kind}(${c.inputJson}): $e"), identity)
        val moonOk: Option[String] = doc.field("ok").map {
          case JsonValue.Str(s) => s
          case JsonValue.Num(d, repr) => repr.getOrElse(JsonValue.formatFiniteDouble(d))
          case other => JsonValue.stringify(other)
        }
        (c.scalaResult, moonOk) match
          case (Right(scalaVal), Some(moonVal)) =>
            assertEquals(scalaVal, moonVal, s"value mismatch for ${c.kind}(${c.inputJson})")
          case (Left(_), None) =>
            assert(
              doc.field("err").isDefined,
              s"expected err envelope from MoonBit for ${c.kind}(${c.inputJson}), got $doc"
            )
          case (scalaRes, moonRes) =>
            fail(
              s"accept/reject mismatch for ${c.kind}(${c.inputJson}): Scala=$scalaRes vs MoonBit=$moonRes (raw=$doc)"
            )
      }
    }
    Future.sequence(checks).map { done =>
      assert(done.length > 250, s"expected >250 parity cases, checked ${done.length}")
    }
  }
