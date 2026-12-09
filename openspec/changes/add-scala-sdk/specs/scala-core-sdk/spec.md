# scala-core-sdk Specification

## Purpose

Defines the cross-compiled zero-dependency Scala 3 core (`eventing-core`) and BDD testing (`eventing-testing`) artifacts under Maven group `io.github.moonrockz.eventing` (`JVMPlatform`, `JSPlatform`, `NativePlatform`), providing `opaque type` smart constructors returning `Either[E, T]`, Scala 3 `enum` ADTs, immutable `IArray[Byte]` payloads, zero-dependency RFC 8259 JSON and `WIRE_VERSION = 1` wire codecs, pure functional Event Sourcing abstractions, `scala.concurrent.Future` store traits, in-memory stores, and the Given-When-Then testing kit.

## ADDED Requirements

### Requirement: Cross-compiled zero-dependency Scala 3 core and testing artifacts
`io.github.moonrockz.eventing %%% "eventing-core"` and `io.github.moonrockz.eventing %%% "eventing-testing"` SHALL compile with Scala 3 (`3.3.x` LTS) across `JVMPlatform` (bytecode `--release 17`), `JSPlatform` (`ModuleKind.ESModule`), and `NativePlatform` (Scala Native `0.5.x`) using `sbt` and `sbt-crossproject`. `eventing-core` SHALL declare zero third-party runtime dependencies, and `eventing-testing` SHALL depend only on `eventing-core`.

#### Scenario: Core and testing artifacts build and run across JVM, Scala.js, and Scala Native without native binaries
- **WHEN** a Scala 3 project depends on `eventing-core` and `eventing-testing` on JVM, Scala.js, or Scala Native without installing any native library or npm bridge package
- **THEN** compilation and execution succeed with zero third-party runtime dependencies and without `--enable-native-access`

### Requirement: Opaque domain types with smart constructors returning Either
`eventing-core` SHALL model all 15 identity, version, position, batch, retry, and timestamp primitives as Scala 3 `opaque type` definitions with smart constructors returning `Either[E, T]` (`StreamId`, `StreamType`, `EventId`, `EventType`, `ContentType`, `CorrelationId`, `CausationId`, `ProjectionName`, `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `SchemaVersion`, `BatchSize`, `RetryPolicy`, `Timestamp`). All validation rules SHALL match `pkgs/eventing/` identically.

#### Scenario: Smart constructors reject every boundary violation and preserve 64-bit Long precision
- **WHEN** a caller constructs any of the 15 primitives with empty strings, surrounding whitespace, control characters, oversized strings, non-positive values, or `Long.MaxValue` overflow on `next`/`addMillis`, or constructs `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, and `Timestamp` with `9007199254740993L` and `Long.MaxValue`
- **THEN** invalid inputs return `Left(<typed-error-enum>)` matching MoonBit rules exactly, and 64-bit values round-trip without precision loss across JVM, Scala.js, and Scala Native

### Requirement: Immutable Scala 3 enum ADTs, IArray binary payloads, and Map metadata
`eventing-core` SHALL represent discriminated unions and errors as Scala 3 `enum` ADTs (`ExpectedVersion`, `Payload`, `PayloadKind`, `ReadDirection`, `CommandOutcome`, `CodecError`, `EventStoreError`, `OverflowError`, `JsonValue`). `BinaryPayload` SHALL wrap immutable `IArray[Byte]` with defensive copy on ingress from `Array[Byte]` and copy-on-read `toByteArray`, `JsonValue` SHALL be deeply immutable, and `EventMetadata` SHALL store custom entries in an immutable `Map[String, String]`.

#### Scenario: Mutating caller byte arrays never mutates constructed binary payloads or stored events
- **WHEN** a caller mutates an `Array[Byte]` passed into `BinaryPayload` or returned from `toByteArray`, or inserts `"__proto__"` as an `EventMetadata` custom key
- **THEN** previously constructed `BinaryPayload`, `Payload`, `ProposedEvent`, `StoredEvent`, and `Snapshot` values remain unchanged across JVM, Scala.js, and Scala Native

### Requirement: Zero-dependency RFC 8259 JSON and canonical WIRE_VERSION 1 codecs
`eventing-core` SHALL include a zero-dependency RFC 8259 JSON parser and serializer for `JsonValue` and canonical externally tagged camelCase wire codecs (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success; decimal strings for `Int64`; `"NaN"`/`"Infinity"`/`"-Infinity"` for non-finite `Double`) matching `WIRE_VERSION = 1`.

#### Scenario: Scala wire codecs match every committed golden vector across all three platforms
- **WHEN** `eventing-core` wire tests run on JVM, Scala.js, and Scala Native against `bindings/js/wire/vectors.json`
- **THEN** every domain value, payload, option, result, error, and adapter DTO round-trips byte-equivalently to the canonical JSON wire format

### Requirement: Pure functional abstractions, Future store traits, and MoonBit behavioral parity
`eventing-core` SHALL provide `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `SnapshotConfig`, `SnapshotSource`, `Clock`, `IdGenerator`, `EventStore`, `CheckpointStore`, `SnapshotStore` (returning `scala.concurrent.Future[Either[EventStoreError, A]]`), `DeciderRunner`, `CatchUpRunner`, `projectStream`, and thread-safe cross-platform `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore`.

#### Scenario: DeciderRunner, CatchUpRunner, and InMemoryEventStore match MoonBit core-acceptance parity
- **WHEN** the Scala parity suite executes `DeciderRunner` concurrency retry, `NoOp`/`Rejected` append skipping, snapshot interval saving, `Upcaster` pipelines, and `CatchUpRunner` checkpoint pagination across JVM, Scala.js, and Scala Native
- **THEN** observable outcomes match `tests/core-acceptance/` and `InMemoryEventStore` passes every case of the shared Scala `EventStore` conformance suite

### Requirement: Given-When-Then BDD specification kit in eventing-testing
`eventing-testing` SHALL expose `given(decider, history).when(command)` assertions (`thenEvents`, `thenNoEvents`, `thenRejected`) returning `Either[BddAssertionError, Unit]`, along with deterministic `FakeClock` and `SequentialIdGenerator` helpers.

#### Scenario: Given-When-Then specification reports matching and mismatching decider outcomes
- **WHEN** a test runs `given(decider, history).when(command)` and asserts with `thenEvents`, `thenNoEvents`, or `thenRejected` on JVM, Scala.js, or Scala Native
- **THEN** matching outcomes return `Right(())` and mismatches return `Left(<BddAssertionError>)` describing expected and actual values
