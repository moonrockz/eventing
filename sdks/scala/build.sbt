import org.scalajs.linker.interface.ModuleKind
import sbtcrossproject.CrossPlugin.autoImport.{CrossType, crossProject}

val Scala3Version = "3.3.9"
val MUnitVersion = "1.3.6"
val MUnitScalaCheckVersion = "1.3.1"

ThisBuild / organization := "io.github.moonrockz.eventing"
ThisBuild / organizationName := "moonrockz"
ThisBuild / organizationHomepage := Some(url("https://github.com/moonrockz"))
ThisBuild / homepage := Some(url("https://github.com/moonrockz/eventing"))
ThisBuild / licenses := List(License.Apache2)
ThisBuild / startYear := Some(2026)
ThisBuild / developers := List(
  Developer(
    id = "moonrockz",
    name = "moonrockz",
    email = "maintainers@moonrockz.dev",
    url = url("https://github.com/moonrockz")
  )
)
ThisBuild / scmInfo := Some(
  ScmInfo(
    url("https://github.com/moonrockz/eventing"),
    "scm:git:https://github.com/moonrockz/eventing.git",
    Some("scm:git:git@github.com:moonrockz/eventing.git")
  )
)
ThisBuild / scalaVersion := Scala3Version
ThisBuild / crossScalaVersions := Seq(Scala3Version)
ThisBuild / versionScheme := Some("early-semver")
ThisBuild / publishTo := localStaging.value
ThisBuild / dynverSonatypeSnapshots := false
Global / concurrentRestrictions += Tags.limit(Tags.Test, 2)

val commonScalacOptions = Seq(
  "-encoding",
  "UTF-8",
  "-deprecation",
  "-feature",
  "-unchecked",
  "-Wunused:all",
  "-Werror"
)

val commonSettings = Seq(
  scalaVersion := Scala3Version,
  scalacOptions ++= commonScalacOptions,
  Test / scalacOptions := (Compile / scalacOptions).value,
  libraryDependencies ++= Seq(
    "org.scalameta" %%% "munit" % MUnitVersion % Test,
    "org.scalameta" %%% "munit-scalacheck" % MUnitScalaCheckVersion % Test
  )
)

val jvm17Settings = Seq(
  scalacOptions ++= Seq("-release", "17"),
  javacOptions ++= Seq("--release", "17"),
  Test / fork := true
)

val jvm22Settings = Seq(
  scalacOptions ++= Seq("-release", "22"),
  javacOptions ++= Seq("--release", "22"),
  Test / fork := true,
  Test / javaOptions += "--enable-native-access=ALL-UNNAMED"
)

def hostNativeOsArch(): String = {
  val osName = System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT)
  val rawArch = System.getProperty("os.arch", "").toLowerCase(java.util.Locale.ROOT)
  val arch = rawArch match {
    case "amd64" | "x86_64" => "x86_64"
    case "aarch64" | "arm64" => "aarch64"
    case other => other
  }
  if (osName.contains("linux")) s"linux-$arch"
  else if (osName.contains("mac") || osName.contains("darwin")) s"osx-$arch"
  else if (osName.contains("win")) s"windows-$arch"
  else s"$osName-$arch"
}

val nativeBridgeLinkSettings = Seq(
  nativeConfig := {
    val cfg = nativeConfig.value
    val osArch = hostNativeOsArch()
    val staticDir = (ThisBuild / baseDirectory).value / "native-libs" / "static" / osArch
    val extraLibs =
      if (osArch.startsWith("linux-")) Seq("-lm", "-lpthread", "-ldl")
      else if (osArch.startsWith("osx-")) Seq("-lm", "-lpthread")
      else Seq.empty
    val linkDirOpt =
      if (staticDir.isDirectory) Seq(s"-L${staticDir.getAbsolutePath}")
      else Seq.empty
    cfg
      .withMultithreading(true)
      .withLinkingOptions(cfg.linkingOptions ++ linkDirOpt ++ extraLibs)
  }
)

val jsTestSettings = Seq(
  scalaJSLinkerConfig ~= (_.withModuleKind(ModuleKind.ESModule))
)

val nativeBaseSettings = Seq(
  nativeConfig ~= (_.withMultithreading(true))
)

lazy val root = project
  .in(file("."))
  .aggregate(
    core.jvm,
    core.js,
    core.native,
    testing.jvm,
    testing.js,
    testing.native,
    nativeRuntime.jvm,
    nativeRuntime.native,
    indexeddb,
    jsonl.jvm,
    jsonl.js,
    jsonl.native,
    sqlite.jvm,
    sqlite.js,
    sqlite.native,
    postgres.jvm,
    postgres.native,
    conformance.jvm,
    conformance.js,
    conformance.native
  )
  .settings(
    name := "eventing-scala-root",
    publish / skip := true,
    publishLocal / skip := true
  )

def goldenVectorsSourceGen(pkg: String) =
  Test / sourceGenerators += Def.task {
    val repoRoot = (ThisBuild / baseDirectory).value.getParentFile.getParentFile
    val vectorsFile = repoRoot / "bindings" / "js" / "wire" / "vectors.json"
    val relPath = pkg.split("\\.").foldLeft((Test / sourceManaged).value)(_ / _)
    val outFile = relPath / "GoldenVectorsData.scala"
    val raw = IO.read(vectorsFile, java.nio.charset.StandardCharsets.UTF_8)
    val chunks = raw.grouped(16000).map { chunk =>
      val escaped = chunk
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
      "\"" + escaped + "\""
    }.mkString(" +\n    ")
    val pkgLeaf = pkg.split("\\.").last
    val content =
      s"""package $pkg
         |
         |private[$pkgLeaf] object GoldenVectorsData:
         |  val vectorsJson: String =
         |    $chunks
         |""".stripMargin
    IO.write(outFile, content, java.nio.charset.StandardCharsets.UTF_8)
    Seq(outFile)
  }.taskValue

def stageNativeSubdir(subDir: String) =
  Compile / resourceGenerators += Def.task {
    val rootDir = (ThisBuild / baseDirectory).value
    val srcDir = rootDir / "native-libs" / subDir
    val outBase = (Compile / resourceManaged).value / "META-INF" / "native" / subDir
    val generated = scala.collection.mutable.ArrayBuffer.empty[File]
    if (srcDir.isDirectory) {
      val pairs = (srcDir ** "*").filter(_.isFile).pair(Path.relativeTo(srcDir))
      pairs.foreach { case (src, rel) =>
        val dst = outBase / rel
        IO.copyFile(src, dst)
        generated += dst
      }
    }
    generated.toSeq
  }.taskValue

lazy val core = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/core"))
  .settings(commonSettings)
  .settings(
    name := "eventing-core",
    description := "Zero-dependency pure functional Event Sourcing, Decider, View, Reactor, and EventStore core for Scala 3",
    goldenVectorsSourceGen("io.github.moonrockz.eventing")
  )
  .jvmSettings(jvm17Settings)
  .jsSettings(jsTestSettings)
  .nativeSettings(nativeBaseSettings)

lazy val testing = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/testing"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-testing",
    description := "Given-When-Then BDD specification kit, FakeClock, and SequentialIdGenerator for moonrockz/eventing"
  )
  .jvmSettings(jvm17Settings)
  .jsSettings(jsTestSettings)
  .nativeSettings(nativeBaseSettings)

lazy val nativeRuntime = crossProject(JVMPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/native-runtime"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-native-runtime",
    description := "Native C-ABI transport runtime (JDK 22+ Panama FFM and Scala Native 0.5) for moonrockz/eventing",
    goldenVectorsSourceGen("io.github.moonrockz.eventing.runtime")
  )
  .jvmSettings(jvm22Settings)
  .jvmSettings(stageNativeSubdir("shared"))
  .nativeSettings(nativeBridgeLinkSettings)
  .nativeSettings(stageNativeSubdir("static"))

lazy val indexeddb = project
  .in(file("modules/indexeddb"))
  .enablePlugins(ScalaJSPlugin)
  .dependsOn(core.js)
  .settings(commonSettings)
  .settings(jsTestSettings)
  .settings(
    name := "eventing-indexeddb",
    description := "Scala.js IndexedDB EventStore, CheckpointStore, SnapshotStore, and inline projection adapter for moonrockz/eventing"
  )

def jvmNativeSharedSources(moduleDir: String) = Seq(
  Compile / unmanagedSourceDirectories +=
    (ThisBuild / baseDirectory).value / "modules" / moduleDir / "jvm-native" / "src" / "main" / "scala",
  Test / unmanagedSourceDirectories +=
    (ThisBuild / baseDirectory).value / "modules" / moduleDir / "jvm-native" / "src" / "test" / "scala"
)

lazy val jsonl = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/jsonl"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-jsonl",
    description := "JSONL filesystem EventStore, CheckpointStore, and SnapshotStore adapter for moonrockz/eventing"
  )
  .jvmConfigure(_.dependsOn(nativeRuntime.jvm))
  .jvmSettings(jvm22Settings)
  .jvmSettings(jvmNativeSharedSources("jsonl"))
  .jsSettings(jsTestSettings)
  .nativeConfigure(_.dependsOn(nativeRuntime.native))
  .nativeSettings(nativeBridgeLinkSettings)
  .nativeSettings(jvmNativeSharedSources("jsonl"))

lazy val sqlite = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/sqlite"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-sqlite",
    description := "SQLite EventStore, CheckpointStore, SnapshotStore, and transactional inline projection adapter for moonrockz/eventing"
  )
  .jvmConfigure(_.dependsOn(nativeRuntime.jvm))
  .jvmSettings(jvm22Settings)
  .jvmSettings(jvmNativeSharedSources("sqlite"))
  .jsSettings(jsTestSettings)
  .nativeConfigure(_.dependsOn(nativeRuntime.native))
  .nativeSettings(nativeBridgeLinkSettings)
  .nativeSettings(jvmNativeSharedSources("sqlite"))

lazy val postgres = crossProject(JVMPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/postgres"))
  .dependsOn(core, nativeRuntime)
  .settings(commonSettings)
  .settings(
    name := "eventing-postgres",
    description := "PostgreSQL EventStore, CheckpointStore, SnapshotStore, LISTEN/NOTIFY, leader leases, and gap-aware catch-up adapter for moonrockz/eventing",
    goldenVectorsSourceGen("io.github.moonrockz.eventing.postgres")
  )
  .jvmSettings(jvm22Settings)
  .jvmSettings(jvmNativeSharedSources("postgres"))
  .nativeSettings(nativeBridgeLinkSettings)
  .nativeSettings(jvmNativeSharedSources("postgres"))

lazy val conformance = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/conformance"))
  .dependsOn(core, testing, jsonl, sqlite)
  .settings(commonSettings)
  .settings(
    name := "eventing-conformance",
    publish / skip := true,
    publishLocal / skip := true
  )
  .jvmConfigure(_.dependsOn(nativeRuntime.jvm, postgres.jvm))
  .jvmSettings(jvm22Settings)
  .jvmSettings(jvmNativeSharedSources("conformance"))
  .jsConfigure(_.dependsOn(indexeddb))
  .jsSettings(jsTestSettings)
  .nativeConfigure(_.dependsOn(nativeRuntime.native, postgres.native))
  .nativeSettings(nativeBridgeLinkSettings)
  .nativeSettings(jvmNativeSharedSources("conformance"))
