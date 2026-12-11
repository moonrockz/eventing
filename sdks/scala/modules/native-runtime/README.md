# `eventing-native-runtime`

Native C-ABI transport runtime backing `eventing-jsonl`, `eventing-sqlite`, and `eventing-postgres` on **JVM (JDK 22+ Panama FFM)** and **Scala Native 0.5**.

## JVM Setup (JDK 22+)

Pass `--enable-native-access=ALL-UNNAMED` (or your module name) to the JVM so Panama FFM can load the bundled shared library from `META-INF/native/shared/<os>-<arch>/`:

```bash
java --enable-native-access=ALL-UNNAMED -cp ...
```

### Runtime Overrides

- `EVENTING_NATIVE_LIB` / `-Deventing.native.lib`: explicit path to `libeventing_native.{so,dylib}` or `eventing_native.dll` (skips classpath extraction).
- `EVENTING_NATIVE_TMPDIR` / `-Deventing.native.tmpdir`: custom directory for SHA-256 content-addressed library extraction (useful when `/tmp` is mounted `noexec`).

## Scala Native Setup (`0.5.x`)

1. Enable multithreading in `build.sbt`:

```scala
nativeConfig ~= (_.withMultithreading(true))
```

2. Extract the symbol-localized `libeventing_native.a` for your host platform from the `eventing-native-runtime` classpath (`META-INF/native/static/<os>-<arch>/libeventing_native.a`) or GitHub Release asset and add its directory to `linkingOptions`:

```scala
val nativeLibDir = baseDirectory.value / "native-libs" / "static" / "linux-x86_64"
nativeConfig ~= { cfg =>
  cfg
    .withMultithreading(true)
    .withLinkingOptions(cfg.linkingOptions ++ Seq(s"-L${nativeLibDir.getAbsolutePath}", "-lm", "-lpthread", "-ldl"))
}
```
