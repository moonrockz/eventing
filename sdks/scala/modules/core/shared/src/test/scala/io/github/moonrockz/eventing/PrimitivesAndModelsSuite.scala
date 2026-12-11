package io.github.moonrockz.eventing

import munit.ScalaCheckSuite
import org.scalacheck.Prop.*

class PrimitivesAndModelsSuite extends ScalaCheckSuite:
  test("identifier primitives match MoonBit Unicode White_Space and ASCII control rules") {
    assertEquals(StreamId(""), Left(StreamIdError.Empty("")))
    assertEquals(StreamId("   \t\n\r"), Left(StreamIdError.Empty("   \t\n\r")))
    assertEquals(StreamId("\u00A0\u202F\u0085"), Left(StreamIdError.Empty("\u00A0\u202F\u0085")))

    assertEquals(
      StreamId("\u00A0order-1"),
      Left(StreamIdError.SurroundingWhitespace("\u00A0order-1"))
    )
    assertEquals(
      StreamId("order-1\u202F"),
      Left(StreamIdError.SurroundingWhitespace("order-1\u202F"))
    )
    assertEquals(
      StreamId("\u0085order-1"),
      Left(StreamIdError.SurroundingWhitespace("\u0085order-1"))
    )
    // U+001C..U+001F are ASCII control characters, NOT whitespace in MoonBit
    assertEquals(
      StreamId("\u001Corder-1"),
      Left(StreamIdError.ControlCharacter("\u001Corder-1"))
    )
    assertEquals(
      StreamId("order\u00001"),
      Left(StreamIdError.ControlCharacter("order\u00001"))
    )
    assertEquals(
      StreamId("order\u007F1"),
      Left(StreamIdError.ControlCharacter("order\u007F1"))
    )

    val ok256 = "a" * 256
    assertEquals(StreamId(ok256).map(_.asString), Right(ok256))
    val bad257 = "a" * 257
    assertEquals(StreamId(bad257), Left(StreamIdError.TooLong(bad257, 256, 257)))

    assert(StreamType("account").isRight)
    assert(EventId("evt-1").isRight)
    assert(EventType("Deposited").isRight)
    assert(CorrelationId("corr-1").isRight)
    assert(CausationId("cause-1").isRight)
    assert(ProjectionName("balances").isRight)
  }

  test("ContentType enforces type/subtype with no Unicode whitespace") {
    assertEquals(
      ContentType("application/octet-stream").map(_.asString),
      Right("application/octet-stream")
    )
    assertEquals(ContentType("application"), Left(ContentTypeError.InvalidFormat("application")))
    assertEquals(ContentType("a/b/c"), Left(ContentTypeError.InvalidFormat("a/b/c")))
    assertEquals(ContentType("/json"), Left(ContentTypeError.InvalidFormat("/json")))
    assertEquals(ContentType("text/"), Left(ContentTypeError.InvalidFormat("text/")))
    assertEquals(
      ContentType("text/\u00A0plain"),
      Left(ContentTypeError.InvalidFormat("text/\u00A0plain"))
    )
  }

  test("64-bit and 32-bit numeric primitives preserve precision and guard overflow") {
    val big = 9007199254740993L
    assertEquals(StreamVersion(0L), Left(StreamVersionError.NonPositive(0L)))
    assertEquals(StreamVersion(-5L), Left(StreamVersionError.NonPositive(-5L)))
    assertEquals(StreamVersion(big).map(_.toLong), Right(big))
    assertEquals(
      StreamVersion(Long.MaxValue).flatMap(_.next.left.map(identity)),
      Left(OverflowError.MaxValueExceeded("StreamVersion"))
    )

    assertEquals(GlobalPosition(0L), Left(GlobalPositionError.NonPositive(0L)))
    assertEquals(GlobalPosition(big).map(_.toLong), Right(big))
    assertEquals(
      GlobalPosition(Long.MaxValue).flatMap(_.next.left.map(identity)),
      Left(OverflowError.MaxValueExceeded("GlobalPosition"))
    )

    assertEquals(SnapshotVersion(0L), Left(SnapshotVersionError.NonPositive(0L)))
    assertEquals(SnapshotVersion(Long.MaxValue).map(_.toLong), Right(Long.MaxValue))
    assertEquals(
      SnapshotVersion(Long.MaxValue).flatMap(_.next.left.map(identity)),
      Left(OverflowError.MaxValueExceeded("SnapshotVersion"))
    )

    assertEquals(SchemaVersion(0), Left(SchemaVersionError.NonPositive(0)))
    assertEquals(
      SchemaVersion(Int.MaxValue).flatMap(_.next.left.map(identity)),
      Left(OverflowError.MaxValueExceeded("SchemaVersion"))
    )

    assertEquals(BatchSize(0), Left(BatchSizeError.NonPositive(0)))
    assertEquals(
      BatchSize(Int.MaxValue).flatMap(_.next.left.map(identity)),
      Left(OverflowError.MaxValueExceeded("BatchSize"))
    )

    assertEquals(RetryPolicy(0), Left(RetryPolicyError.NonPositiveMaxAttempts(0)))
    assertEquals(RetryPolicy.default.maxAttempts, 3)
    assertEquals(RetryPolicy.noRetry.maxAttempts, 1)

    assertEquals(Timestamp(-1L), Left(TimestampError.Negative(-1L)))
    assertEquals(Timestamp.zero.epochMillis, 0L)
    assertEquals(
      Timestamp(Long.MaxValue).flatMap(_.addMillis(1L)),
      Left(TimestampError.Overflow(Long.MaxValue, 1L))
    )
    assertEquals(
      Timestamp.zero.addMillis(-1L),
      Left(TimestampError.Negative(-1L))
    )
  }

  test("BinaryPayload isolates ingress and egress byte arrays") {
    val ct = ContentType("application/octet-stream").toOption.get
    val raw = Array[Byte](1, 2, 3, 4)
    val bin = BinaryPayload.fromBytes(raw, ct)
    raw(0) = 99
    assertEquals(bin.toByteArray.toVector, Vector[Byte](1, 2, 3, 4))

    val out = bin.toByteArray
    out(1) = 88
    assertEquals(bin.toByteArray.toVector, Vector[Byte](1, 2, 3, 4))
  }

  test("EventMetadata preserves insertion order past 4 entries and safely handles __proto__") {
    val meta = EventMetadata.empty
      .withCustom("__proto__", "safe")
      .withCustom("k1", "v1")
      .withCustom("k2", "v2")
      .withCustom("k3", "v3")
      .withCustom("k4", "v4")
      .withCustom("k5", "v5")
    assertEquals(
      meta.entries,
      Vector(
        "__proto__" -> "safe",
        "k1" -> "v1",
        "k2" -> "v2",
        "k3" -> "v3",
        "k4" -> "v4",
        "k5" -> "v5"
      )
    )
  }

  test("JsonValue preserves raw large-integer and high-precision numeric repr losslessly") {
    val doc =
      """{"big":900719925474099312345,"dec":12345.6789000001,"negZero":-0,"arr":[true,false,null,"hi\n\"\\"]}"""
    val parsed = JsonValue.parse(doc)
    assert(parsed.isRight, s"parse failed: $parsed")
    assertEquals(JsonValue.stringify(parsed.toOption.get), doc)
    assert(JsonValue.number(Double.NaN).isLeft)
    assert(JsonValue.number(Double.PositiveInfinity).isLeft)
    assertEquals(JsonValue.formatFiniteDouble(1.0), "1")
    assertEquals(JsonValue.formatFiniteDouble(-0.0), "0")
    assertEquals(JsonValue.formatFiniteDouble(3.5), "3.5")
  }

  property("Int64 wire codec round-trips every Long and rejects non-canonical strings") {
    assert(WireCodec.parseInt64Decimal("-0").isLeft)
    assert(WireCodec.parseInt64Decimal("01").isLeft)
    assert(WireCodec.parseInt64Decimal("-01").isLeft)
    assert(WireCodec.parseInt64Decimal("+1").isLeft)
    forAll { (n: Long) =>
      WireCodec.decodeInt64(WireCodec.encodeInt64(n)) == Right(n)
    }
  }
