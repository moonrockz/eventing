package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*

final case class PrimitiveCase(
    kind: String,
    inputJson: String,
    scalaResult: Either[String, String]
)

object PrimitiveParityVectors:
  private val unicodeWsSamples: Vector[String] = Vector(
    "",
    " ",
    "\t",
    "\n",
    "\r",
    "\u000b",
    "\u000c",
    "\u0085",
    "\u00a0",
    "\u1680",
    "\u2000",
    "\u200a",
    "\u2028",
    "\u2029",
    "\u202f",
    "\u205f",
    "\u3000",
    " leading",
    "trailing ",
    "\u00a0nbsp-lead",
    "nbsp-trail\u00a0",
    "\u3000ideographic",
    "bad\u0000nul",
    "bad\u001fctrl",
    "bad\u007fdel",
    "mid space",
    "valid-123",
    "a" * 256,
    "a" * 257,
    "a" * 1024,
    "a" * 1025
  )

  private val contentTypeSamples: Vector[String] = Vector(
    "",
    " ",
    "application/json",
    "application/octet-stream",
    "text/plain; charset=utf-8",
    "noslash",
    "/leading",
    "trailing/",
    "a/b/c",
    "bad\u0000/type",
    " bad/type",
    "bad/type\u00a0",
    "a/" + ("b" * 256)
  )

  private val int64Samples: Vector[Long] = Vector(
    Long.MinValue,
    -1000L,
    -1L,
    0L,
    1L,
    42L,
    9007199254740991L,
    9007199254740992L,
    Long.MaxValue
  )

  private val int32Samples: Vector[Int] = Vector(
    Int.MinValue,
    -1,
    0,
    1,
    100,
    10000,
    10001,
    100000,
    Int.MaxValue
  )

  private def okOrErr[E, A](res: Either[E, A], renderOk: A => String): Either[String, String] =
    res.fold(e => Left(e.toString), a => Right(renderOk(a)))

  val allCases: Vector[PrimitiveCase] =
    val b = Vector.newBuilder[PrimitiveCase]
    for s <- unicodeWsSamples do
      val js = JsonValue.stringify(JsonValue.Str(s))
      b += PrimitiveCase("streamId", js, okOrErr(StreamId(s), _.asString))
      b += PrimitiveCase("streamType", js, okOrErr(StreamType(s), _.asString))
      b += PrimitiveCase("eventId", js, okOrErr(EventId(s), _.asString))
      b += PrimitiveCase("eventType", js, okOrErr(EventType(s), _.asString))
      b += PrimitiveCase("correlationId", js, okOrErr(CorrelationId(s), _.asString))
      b += PrimitiveCase("causationId", js, okOrErr(CausationId(s), _.asString))
      b += PrimitiveCase("projectionName", js, okOrErr(ProjectionName(s), _.asString))

    for s <- contentTypeSamples do
      val js = JsonValue.stringify(JsonValue.Str(s))
      b += PrimitiveCase("contentType", js, okOrErr(ContentType(s), _.asString))

    for n <- int64Samples do
      val js = JsonValue.stringify(JsonValue.Str(n.toString))
      b += PrimitiveCase("streamVersion", js, okOrErr(StreamVersion(n), _.toLong.toString))
      b += PrimitiveCase("globalPosition", js, okOrErr(GlobalPosition(n), _.toLong.toString))
      b += PrimitiveCase("snapshotVersion", js, okOrErr(SnapshotVersion(n), _.toLong.toString))
      b += PrimitiveCase("timestamp", js, okOrErr(Timestamp(n), _.epochMillis.toString))

    for n <- int32Samples do
      val js = n.toString
      b += PrimitiveCase("schemaVersion", js, okOrErr(SchemaVersion(n), _.toInt.toString))
      b += PrimitiveCase("batchSize", js, okOrErr(BatchSize(n), _.toInt.toString))
      b += PrimitiveCase("retryPolicy", js, okOrErr(RetryPolicy(n), _.maxAttempts.toString))

    b.result()
