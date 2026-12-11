# `moonrockz/eventing` Scala 3 SDK (`io.github.moonrockz.eventing`)

Cross-compiled Scala 3 SDK (`3.3.9` LTS) for **JVM**, **Scala.js**, and **Scala Native 0.5**.

## Artifacts

| Artifact | Platforms | Notes |
| --- | --- | --- |
| `eventing-core` | JVM (JDK 17+), Scala.js, Scala Native 0.5 | Pure functional core, zero third-party runtime dependencies |
| `eventing-testing` | JVM (JDK 17+), Scala.js, Scala Native 0.5 | Given-When-Then BDD kit, `FakeClock`, `SequentialIdGenerator` |
| `eventing-native-runtime` | JVM (JDK 22+ Panama FFM), Scala Native 0.5 | Bundled native bridge transport (`META-INF/native/{shared,static}/`) |
| `eventing-indexeddb` | Scala.js | Browser IndexedDB adapter (`@moonrockz/eventing-indexeddb`) |
| `eventing-jsonl` | JVM (JDK 22+), Scala.js (Node), Scala Native 0.5 | Append-only JSONL filesystem adapter |
| `eventing-sqlite` | JVM (JDK 22+), Scala.js (Node), Scala Native 0.5 | SQLite adapter with transactional inline projections |
| `eventing-postgres` | JVM (JDK 22+), Scala Native 0.5 | PostgreSQL adapter, LISTEN/NOTIFY, leader leases, gap-aware catch-up |

## Quick Start

### JVM (JDK 22+ for native storage adapters; JDK 17+ for `eventing-core` / `eventing-testing`)

```scala
libraryDependencies ++= Seq(
  "io.github.moonrockz.eventing" %% "eventing-core"     % "0.5.0",
  "io.github.moonrockz.eventing" %% "eventing-sqlite"   % "0.5.0",
  "io.github.moonrockz.eventing" %% "eventing-postgres" % "0.5.0"
)
Compile / run / fork := true
Compile / run / javaOptions += "--enable-native-access=ALL-UNNAMED"
```

### Scala.js (`ModuleKind.ESModule`)

```scala
scalaJSLinkerConfig ~= (_.withModuleKind(org.scalajs.linker.interface.ModuleKind.ESModule))
libraryDependencies ++= Seq(
  "io.github.moonrockz.eventing" %%% "eventing-core"      % "0.5.0",
  "io.github.moonrockz.eventing" %%% "eventing-indexeddb" % "0.5.0"
)
```

Install matching npm bridge packages in your JS workspace (`@moonrockz/eventing@0.5.0`, `@moonrockz/eventing-indexeddb@0.5.0`, `@moonrockz/eventing-jsonl@0.5.0`, or `@moonrockz/eventing-sqlite@0.5.0` + `@sqlite.org/sqlite-wasm@3.54.1-build1`).

### Scala Native 0.5 (Static Bridge Linking)

Extract the host-matched `libeventing_native.a` from the `eventing-native-runtime` JAR on the classpath and pass it to `nativeConfig.linkingOptions`:

```scala
import java.util.zip.ZipFile

val extractEventingNative = taskKey[File]("Extract libeventing_native.a")
extractEventingNative := {
  val os = System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT)
  val arch = System.getProperty("os.arch", "").toLowerCase(java.util.Locale.ROOT) match {
    case "amd64" | "x86_64" => "x86_64"; case "aarch64" | "arm64" => "aarch64"; case other => other
  }
  val osArch = if (os.contains("linux")) s"linux-$arch" else if (os.contains("mac")) s"osx-$arch" else s"windows-$arch"
  val outDir = target.value / "eventing-native-static" / osArch
  IO.createDirectory(outDir)
  val rtJar = (Compile / fullClasspath).value.map(_.data).find(_.getName.contains("eventing-native-runtime")).get
  val zf = new ZipFile(rtJar)
  try IO.transfer(zf.getInputStream(zf.getEntry(s"META-INF/native/static/$osArch/libeventing_native.a")), outDir / "libeventing_native.a")
  finally zf.close()
  outDir
}

nativeConfig := {
  val dir = extractEventingNative.value
  val os = System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT)
  val sysLibs = if (os.contains("linux")) Seq("-lm", "-lpthread", "-ldl") else if (os.contains("mac")) Seq("-lm", "-lpthread") else Seq.empty
  nativeConfig.value.withMultithreading(true).withLinkingOptions(nativeConfig.value.linkingOptions ++ Seq(s"-L${dir.getAbsolutePath}") ++ sysLibs)
}
```
