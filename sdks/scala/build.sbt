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

lazy val core = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/core"))
  .settings(commonSettings)
  .settings(
    name := "eventing-core",
    description := "Zero-dependency pure functional Event Sourcing, Decider, View, Reactor, and EventStore core for Scala 3",
    Test / sourceGenerators += Def.task {
      val repoRoot = (ThisBuild / baseDirectory).value.getParentFile.getParentFile
      val vectorsFile = repoRoot / "bindings" / "js" / "wire" / "vectors.json"
      val outFile =
        (Test / sourceManaged).value / "io" / "github" / "moonrockz" / "eventing" / "GoldenVectorsData.scala"
      val raw = IO.read(vectorsFile, java.nio.charset.StandardCharsets.UTF_8)
      val chunks = raw.grouped(16000).map { chunk =>
        val escaped = chunk
          .replace("\\", "\\\\")
          .replace("\"", "\\\"")
          .replace("\n", "\\n")
          .replace("\r", "\\r")
        "\"" + escaped + "\""
      }.mkString(" +\n    ")
      val content =
        s"""package io.github.moonrockz.eventing
           |
           |private[eventing] object GoldenVectorsData:
           |  val vectorsJson: String =
           |    $chunks
           |""".stripMargin
      IO.write(outFile, content, java.nio.charset.StandardCharsets.UTF_8)
      Seq(outFile)
    }.taskValue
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

lazy val jsonl = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/jsonl"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-jsonl",
    description := "JSONL filesystem EventStore, CheckpointStore, and SnapshotStore adapter for moonrockz/eventing"
  )
  .jvmSettings(jvm17Settings)
  .jsSettings(jsTestSettings)
  .nativeSettings(nativeBaseSettings)

lazy val sqlite = crossProject(JVMPlatform, JSPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/sqlite"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-sqlite",
    description := "SQLite EventStore, CheckpointStore, SnapshotStore, and transactional inline projection adapter for moonrockz/eventing"
  )
  .jvmSettings(jvm17Settings)
  .jsSettings(jsTestSettings)
  .nativeSettings(nativeBaseSettings)

lazy val postgres = crossProject(JVMPlatform, NativePlatform)
  .crossType(CrossType.Full)
  .in(file("modules/postgres"))
  .dependsOn(core)
  .settings(commonSettings)
  .settings(
    name := "eventing-postgres",
    description := "PostgreSQL EventStore, CheckpointStore, SnapshotStore, LISTEN/NOTIFY, leader leases, and gap-aware catch-up adapter for moonrockz/eventing"
  )
  .jvmSettings(jvm17Settings)
  .nativeSettings(nativeBaseSettings)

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
  .jvmSettings(jvm17Settings)
  .jsConfigure(_.dependsOn(indexeddb))
  .jsSettings(jsTestSettings)
  .nativeSettings(nativeBaseSettings)
