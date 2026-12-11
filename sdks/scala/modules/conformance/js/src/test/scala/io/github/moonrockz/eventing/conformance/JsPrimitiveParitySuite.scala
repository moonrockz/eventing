package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*
import munit.FunSuite

import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport

@js.native
private trait RawCoreReply extends js.Object:
  val wireVersion: Int = js.native
  val json: String = js.native

@js.native
@JSImport("@moonrockz/eventing/bridge", "coreBridge")
private object RawCoreBridge extends js.Object:
  val wireVersion: Int = js.native
  def parsePrimitive(kind: String, inputJson: String): RawCoreReply = js.native

class JsPrimitiveParitySuite extends FunSuite:
  test("all 15 Scala 3 core primitive smart constructors match MoonBit coreBridge.parsePrimitive") {
    assertEquals(RawCoreBridge.wireVersion, WireCodec.WireVersion)
    var checked = 0
    for c <- PrimitiveParityVectors.allCases do
      val reply = RawCoreBridge.parsePrimitive(c.kind, c.inputJson)
      val doc = JsonValue
        .parse(reply.json)
        .fold(e => fail(s"invalid bridge JSON for ${c.kind}(${c.inputJson}): $e"), identity)
      val moonOk: Option[String] = doc.field("ok").map {
        case JsonValue.Str(s) => s
        case JsonValue.Num(d, repr) => repr.getOrElse(JsonValue.formatFiniteDouble(d))
        case other => JsonValue.stringify(other)
      }
      (c.scalaResult, moonOk) match
        case (Right(scalaVal), Some(moonVal)) =>
          assertEquals(
            scalaVal,
            moonVal,
            s"value mismatch for ${c.kind}(${c.inputJson})"
          )
        case (Left(_), None) =>
          assert(
            doc.field("err").isDefined,
            s"expected err envelope from MoonBit for ${c.kind}(${c.inputJson}), got ${reply.json}"
          )
        case (scalaRes, moonRes) =>
          fail(
            s"accept/reject mismatch for ${c.kind}(${c.inputJson}): Scala=$scalaRes vs MoonBit=$moonRes (raw=${reply.json})"
          )
      checked += 1
    assert(checked > 250, s"expected >250 parity cases, checked $checked")
  }
