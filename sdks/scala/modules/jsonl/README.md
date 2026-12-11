# `eventing-jsonl`

Cross-platform Scala 3 (`JVM`, `Scala.js` Node.js `>= 22.12`, `Scala Native 0.5`) JSONL filesystem adapter for `io.github.moonrockz.eventing`.

## Setup

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-jsonl" % "0.5.0"
```

- **Scala.js (Node.js >= 22.12):** Configure `ModuleKind.ESModule` and install `@moonrockz/eventing-jsonl@0.5.0`:
  ```bash
  npm install @moonrockz/eventing-jsonl@0.5.0
  ```
- **JVM (JDK 22+ Panama FFM):** Pass `--enable-native-access=ALL-UNNAMED`.
- **Scala Native (`0.5.x`):** Enable `multithreading = true` and link `libeventing_native.a` (see `eventing-native-runtime/README.md`).
