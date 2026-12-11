# `eventing-postgres`

Scala 3 (`JVM` JDK 22+ Panama FFM, `Scala Native 0.5`) PostgreSQL adapter for `io.github.moonrockz.eventing`.

## Setup

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-postgres" % "0.5.0"
```

- **JVM (JDK 22+):** Pass `--enable-native-access=ALL-UNNAMED`.
- **Scala Native (`0.5.x`):** Enable `multithreading = true` and link `libeventing_native.a` (see `eventing-native-runtime/README.md`).

Includes `PgPool`, `PgSchemaBootstrap`, `PgEventStore` (with `archiveStream`, `isStreamArchived`, `withTransaction`, and async `PgInlineProjection`), `PgCheckpointStore`, `PgSnapshotStore`, FIFO-serialized `PgTx`, `PgNotificationListener` (`LISTEN`/`NOTIFY`), `PgLeaderCoordinator`/`PgLeaderLease`, and `GapAwareCatchUp` (`SequenceGapTracker`).
