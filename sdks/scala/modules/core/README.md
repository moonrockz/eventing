# `eventing-core`

Zero-dependency, cross-compiled Scala 3 (`3.3.x` LTS) Event Sourcing, Decider, View, Reactor, and EventStore core for JVM (`--release 17`), Scala.js, and Scala Native (`0.5.x`).

## Dependency

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-core" % "0.5.0"
```

- **Zero third-party runtime dependencies** (`scala3-library` only).
- **No native libraries or `--enable-native-access` required** for pure domain modeling and in-memory stores.

## Key Features

- **15 `opaque type` primitives** with smart constructors returning `Either[E, T]` (`StreamId`, `StreamType`, `EventId`, `EventType`, `ContentType`, `CorrelationId`, `CausationId`, `ProjectionName`, `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `SchemaVersion`, `BatchSize`, `RetryPolicy`, `Timestamp`) matching `moonrockz/eventing`'s exact Unicode `White_Space` and 64-bit `Long` rules.
- **Immutable ADTs & payloads**: Scala 3 `enum` sum types (`ExpectedVersion`, `Payload`, `ReadDirection`, `CommandOutcome`, `CodecError`, `EventStoreError`, `JsonValue`), `IArray[Byte]`-backed `BinaryPayload` (copy-on-ingress and copy-on-read), lossless `JsonValue.Num(value, repr)` RFC 8259 parser/serializer, and insertion-ordered `ListMap` `EventMetadata`.
- **Canonical `WIRE_VERSION = 1` wire codecs** shared with MoonBit and TypeScript.
- **Pure functional Event Sourcing**: `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `DeciderRunner`, `CatchUpRunner`, `Projections.projectStream`, and thread-safe `InMemoryEventStore` / `InMemoryCheckpointStore` / `InMemorySnapshotStore`.
