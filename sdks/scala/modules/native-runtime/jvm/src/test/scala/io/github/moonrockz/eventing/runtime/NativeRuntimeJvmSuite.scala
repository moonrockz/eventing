package io.github.moonrockz.eventing.runtime

import io.github.moonrockz.eventing.*
import munit.FunSuite

import java.io.{BufferedReader, InputStreamReader}
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import scala.concurrent.{Await, ExecutionContext}
import scala.concurrent.duration.*

object SigtermProbeMain:
  def main(args: Array[String]): Unit =
    val session = NativeRuntime.shared.fold(
      e => {
        System.err.println(s"init failed: $e")
        System.exit(2)
        throw new IllegalStateException()
      },
      identity
    )
    val openCfg = JsonValue.stringify(
      JsonValue.obj(
        "storage" -> WireCodec.unitVariant("memory"),
        "clockMode" -> JsonValue.Str("system"),
        "initialMillis" -> JsonValue.Str("0")
      )
    )
    val opened = Await.result(session.request(NativeOpCodes.OpSqliteOpen, 0L, openCfg), 10.seconds)
    if opened.isLeft then System.exit(3)
    println("READY")
    System.out.flush()
    Thread.sleep(60000L)

class NativeRuntimeJvmSuite extends FunSuite:
  given ExecutionContext = ExecutionContext.global

  test(
    "NativeLibraryLoader extracts bundled library into custom tmpdir with SHA-256 verification and returns LibraryLoadError for missing override"
  ) {
    val customTmp = Files.createTempDirectory("eventing-native-tmpdir-test-")
    try
      val p1 = NativeLibraryLoader
        .resolveLibraryPath(explicitTmpDirOverride = Some(customTmp.toString))
        .fold(e => fail(s"resolve failed: $e"), identity)
      assert(p1.startsWith(customTmp), s"expected extraction inside $customTmp, got $p1")
      assert(Files.isRegularFile(p1))
      // Second call reuses the verified cached file
      val p2 = NativeLibraryLoader
        .resolveLibraryPath(explicitTmpDirOverride = Some(customTmp.toString))
        .fold(e => fail(s"second resolve failed: $e"), identity)
      assertEquals(p1, p2)

      // Missing explicit override fails with typed LibraryLoadError
      val bad = NativeLibraryLoader.resolveLibraryPath(
        explicitLibOverride = Some(customTmp.resolve("does-not-exist.so").toString)
      )
      assert(bad.left.exists(_.isInstanceOf[NativeRuntimeError.LibraryLoadError]))
    finally
      val _ = Files
        .walk(customTmp)
        .sorted(java.util.Comparator.reverseOrder())
        .forEach { p =>
          val _ = Files.deleteIfExists(p)
        }
  }

  test(
    "NativeHandleOwner Cleaner keeps handle open while derived view is reachable and closes it once all references are GC'd"
  ) {
    val s = NativeRuntime.openNewSession().fold(e => fail(s"open session failed: $e"), identity)
    try
      val openCfg = JsonValue.stringify(
        JsonValue.obj(
          "storage" -> WireCodec.unitVariant("memory"),
          "clockMode" -> JsonValue.Str("system"),
          "initialMillis" -> JsonValue.Str("0")
        )
      )
      val opened = Await.result(s.request(NativeOpCodes.OpSqliteOpen, 0L, openCfg), 5.seconds)
      val hid = JsonValue
        .parse(opened.toOption.get.json)
        .toOption
        .get
        .field("ok")
        .flatMap(_.field("handleId"))
        .flatMap(_.asString)
        .get
        .toLong

      final class Parent(val owner: NativeHandleOwner)
      final class DerivedView(val owner: NativeHandleOwner)

      var parent: Parent | Null = new Parent(s.ownHandle(hid))
      var derived: DerivedView | Null = new DerivedView(parent.owner)

      // Drop parent while keeping derived view live
      parent = null
      for _ <- 1 to 4 do
        System.gc()
        Thread.sleep(25L)

      val stillOpen = Await.result(s.request(NativeOpCodes.OpSqliteIsClosed, hid, "{}"), 5.seconds)
      assert(derived != null && derived.owner.handleId == hid)
      java.lang.ref.Reference.reachabilityFence(derived)
      assertEquals(
        JsonValue.parse(stillOpen.toOption.get.json).toOption.flatMap(_.field("ok")),
        Some(JsonValue.Bool(false))
      )

      // Now drop derived view too; Cleaner should release handle
      derived = null
      var closedByCleaner = false
      var attempt = 0
      while !closedByCleaner && attempt < 40 do
        System.gc()
        Thread.sleep(50L)
        val probe = Await.result(s.request(NativeOpCodes.OpSqliteIsClosed, hid, "{}"), 5.seconds)
        val doc = JsonValue.parse(probe.toOption.get.json).toOption
        val isClosedOk = doc.flatMap(_.field("ok")).contains(JsonValue.Bool(true))
        val isClosedErr = doc.flatMap(_.field("bridgeErr")).isDefined
        if isClosedOk || isClosedErr then closedByCleaner = true
        attempt += 1
      assert(
        closedByCleaner,
        "expected Cleaner to close native handle after parent and derived views became unreachable"
      )
    finally s.close()
  }

  test(
    "JVM subprocess exits promptly on SIGTERM after loading native bridge under --enable-native-access=ALL-UNNAMED"
  ) {
    val javaBin = java.nio.file.Paths.get(System.getProperty("java.home"), "bin", "java").toString
    val cp = System.getProperty("java.class.path")
    val pb = new ProcessBuilder(
      javaBin,
      "--enable-native-access=ALL-UNNAMED",
      "-cp",
      cp,
      "io.github.moonrockz.eventing.runtime.SigtermProbeMain"
    )
    pb.redirectErrorStream(true)
    val proc = pb.start()
    try
      val reader = new BufferedReader(new InputStreamReader(proc.getInputStream))
      var ready = false
      val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
      while !ready && System.nanoTime() < deadline do
        val line = reader.readLine()
        if line == null then fail("SigtermProbeMain exited before printing READY")
        if line.trim == "READY" then ready = true
      assert(ready, "SigtermProbeMain did not report READY")

      // Send SIGTERM (Process.destroy sends SIGTERM on POSIX)
      proc.destroy()
      val exited = proc.waitFor(10, TimeUnit.SECONDS)
      assert(exited, "JVM subprocess hung on SIGTERM (native bridge may have hijacked SIGTERM)")
      assertNotEquals(proc.exitValue(), 0)
    finally if proc.isAlive then proc.destroyForcibly()
  }
