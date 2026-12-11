package io.github.moonrockz.eventing

import munit.FunSuite
import scala.collection.mutable.ArrayBuffer

class GoldenVectorsSuite extends FunSuite:
  private lazy val root: JsonValue =
    JsonValue.parse(GoldenVectorsData.vectorsJson) match
      case Right(v) => v
      case Left(err) => fail(s"failed to parse vectors.json: $err")

  private def req(obj: JsonValue, key: String): JsonValue =
    obj.field(key).getOrElse(fail(s"missing key '$key' in vectors.json"))

  private val sampleBlob: IArray[Byte] = IArray[Byte](1, 2, 3, 4)

  test("wireVersion and unitOk match canonical vectors.json") {
    assertEquals(req(root, "wireVersion").asInt, Some(WireCodec.WireVersion))
    val unitOk = req(root, "unitOk")
    assertEquals(unitOk, WireCodec.unitOk)
    assertEquals(
      WireCodec.decodeEnvelope(unitOk, WireCodec.decodeUnitOk, WireCodec.decodeEventStoreError),
      Right(WireReply.Ok(()))
    )
  }

  test("all expectedVersions and readDirections vectors round-trip identically") {
    val evs = req(root, "expectedVersions").asObject.getOrElse(fail("expectedVersions not object"))
    assert(evs.nonEmpty)
    evs.foreach { case (name, json) =>
      val decoded = WireCodec.decodeExpectedVersion(json).fold(e => fail(s"$name: $e"), identity)
      assertEquals(WireCodec.encodeExpectedVersion(decoded), json, s"expectedVersions.$name")
    }

    val dirs = req(root, "readDirections").asObject.getOrElse(fail("readDirections not object"))
    assert(dirs.nonEmpty)
    dirs.foreach { case (name, json) =>
      val decoded = WireCodec.decodeReadDirection(json).fold(e => fail(s"$name: $e"), identity)
      assertEquals(WireCodec.encodeReadDirection(decoded), json, s"readDirections.$name")
    }
  }

  test(
    "readStreamOptions, readAllOptions, payloads, metadata, storedEvent, appendResult, snapshot, snapshotPolicies round-trip"
  ) {
    val rsoJson = req(root, "readStreamOptions")
    val rso = WireCodec.decodeReadStreamOptions(rsoJson).fold(e => fail(e.toString), identity)
    assertEquals(WireCodec.encodeReadStreamOptions(rso), rsoJson)

    val raoJson = req(root, "readAllOptions")
    val rao = WireCodec.decodeReadAllOptions(raoJson).fold(e => fail(e.toString), identity)
    assertEquals(WireCodec.encodeReadAllOptions(rao), raoJson)

    val payloads = req(root, "payloads").asObject.getOrElse(fail("payloads not object"))
    payloads.foreach { case (name, json) =>
      val decoded =
        WireCodec.decodePayload(json, Vector(sampleBlob)).fold(e => fail(s"$name: $e"), identity)
      val blobsOut = ArrayBuffer.empty[IArray[Byte]]
      val encoded = WireCodec.encodePayload(decoded, blobsOut)
      assertEquals(encoded, json, s"payloads.$name")
    }

    val metaJson = req(root, "metadata")
    val meta = WireCodec.decodeMetadata(metaJson).fold(e => fail(e.toString), identity)
    assertEquals(WireCodec.encodeMetadata(meta), metaJson)

    val storedJson = req(root, "storedEvent")
    val stored = WireCodec
      .decodeStoredEvent(storedJson, Vector(sampleBlob))
      .fold(e => fail(e.toString), identity)
    val storedBlobs = ArrayBuffer.empty[IArray[Byte]]
    assertEquals(WireCodec.encodeStoredEvent(stored, storedBlobs), storedJson)

    val appendJson = req(root, "appendResult")
    val appendRes = WireCodec
      .decodeAppendResult(appendJson, Vector(sampleBlob))
      .fold(e => fail(e.toString), identity)
    val appendBlobs = ArrayBuffer.empty[IArray[Byte]]
    assertEquals(WireCodec.encodeAppendResult(appendRes, appendBlobs), appendJson)

    val snapJson = req(root, "snapshot")
    val snap = WireCodec
      .decodeSnapshot(snapJson, Vector(sampleBlob))
      .fold(e => fail(e.toString), identity)
    val snapBlobs = ArrayBuffer.empty[IArray[Byte]]
    assertEquals(WireCodec.encodeSnapshot(snap, snapBlobs), snapJson)
    assertEquals(snapBlobs.length, 1)

    val policies =
      req(root, "snapshotPolicies").asObject.getOrElse(fail("snapshotPolicies not object"))
    policies.foreach { case (name, json) =>
      val decoded = WireCodec.decodeSnapshotPolicy(json).fold(e => fail(s"$name: $e"), identity)
      assertEquals(WireCodec.encodeSnapshotPolicy(decoded), json, s"snapshotPolicies.$name")
    }
  }

  test("all primitiveErrors, eventStoreErrors, and codecErrors vectors round-trip identically") {
    val prims = req(root, "primitiveErrors")
    val sidErrJson = req(prims, "streamIdEmpty")
    assertEquals(
      WireCodec.decodeStreamIdError(sidErrJson).map(WireCodec.encodeStreamIdError),
      Right(sidErrJson)
    )
    val svErrJson = req(prims, "streamVersionNonPositive")
    assertEquals(
      WireCodec.decodeStreamVersionError(svErrJson).map(WireCodec.encodeStreamVersionError),
      Right(svErrJson)
    )
    val tsErrJson = req(prims, "timestampNegative")
    assertEquals(
      WireCodec.decodeTimestampError(tsErrJson).map(WireCodec.encodeTimestampError),
      Right(tsErrJson)
    )
    val bsErrJson = req(prims, "batchSizeNonPositive")
    assertEquals(
      WireCodec.decodeBatchSizeError(bsErrJson).map(WireCodec.encodeBatchSizeError),
      Right(bsErrJson)
    )

    val esErrors =
      req(root, "eventStoreErrors").asObject.getOrElse(fail("eventStoreErrors not object"))
    assert(esErrors.nonEmpty)
    esErrors.foreach { case (name, json) =>
      val decoded = WireCodec.decodeEventStoreError(json).fold(e => fail(s"$name: $e"), identity)
      assertEquals(WireCodec.encodeEventStoreError(decoded), json, s"eventStoreErrors.$name")
    }

    val codecErrors = req(root, "codecErrors").asObject.getOrElse(fail("codecErrors not object"))
    assert(codecErrors.nonEmpty)
    codecErrors.foreach { case (name, json) =>
      val decoded = WireCodec.decodeCodecError(json).fold(e => fail(s"$name: $e"), identity)
      assertEquals(WireCodec.encodeCodecError(decoded), json, s"codecErrors.$name")
    }
  }

  test("wire double handles finite, NaN, Infinity, and -Infinity") {
    val sqliteVals = req(req(root, "sqlite"), "values")
    assertEquals(
      WireCodec.decodeWireDouble(req(sqliteVals, "doubleFinite").field("double").get),
      Right(3.5)
    )
    assert(
      WireCodec
        .decodeWireDouble(req(sqliteVals, "doubleNaN").field("double").get)
        .toOption
        .get
        .isNaN
    )
    assertEquals(
      WireCodec.decodeWireDouble(req(sqliteVals, "doubleInfinity").field("double").get),
      Right(Double.PositiveInfinity)
    )
    assertEquals(
      WireCodec.decodeWireDouble(req(sqliteVals, "doubleNegInfinity").field("double").get),
      Right(Double.NegativeInfinity)
    )
    assertEquals(WireCodec.encodeWireDouble(Double.NaN), JsonValue.Str("NaN"))
    assertEquals(WireCodec.encodeWireDouble(Double.PositiveInfinity), JsonValue.Str("Infinity"))
    assertEquals(WireCodec.encodeWireDouble(Double.NegativeInfinity), JsonValue.Str("-Infinity"))
  }
