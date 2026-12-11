# `eventing-sqlite`

Cross-platform Scala 3 (`JVM`, `Scala.js` Node.js `>= 22.12`, `Scala Native 0.5`) SQLite adapter for `io.github.moonrockz.eventing`.

## Setup

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-sqlite" % "0.5.0"
```

- **Scala.js (Node.js >= 22.12, in-memory only):** Configure `ModuleKind.ESModule` and install `@moonrockz/eventing-sqlite@0.5.0` plus `@sqlite.org/sqlite-wasm@3.54.1-build1`:
  ```bash
  npm install @moonrockz/eventing-sqlite@0.5.0 @sqlite.org/sqlite-wasm@3.54.1-build1
  ```
- **JVM (JDK 22+ Panama FFM, memory & file WAL/Delete):** Pass `--enable-native-access=ALL-UNNAMED`.
- **Scala Native (`0.5.x`, memory & file WAL/Delete):** Enable `multithreading = true` and link `libeventing_native.a` (see `eventing-native-runtime/README.md`).
