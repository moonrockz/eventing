# scala-core-sdk Specification

## Purpose

Defines the cross-compiled zero-dependency Scala 3 core (`eventing-core`) and BDD testing (`eventing-testing`) artifacts under Maven group `io.github.moonrockz.eventing` (`JVMPlatform`, `JSPlatform`, `NativePlatform`), providing `opaque type` smart constructors returning `Either[E, T]` with exact MoonBit Unicode whitespace parity, Scala 3 `enum` ADTs, immutable `IArray[Byte]` payloads, insertion-ordered `EventMetadata`, zero-dependency lossless RFC 8259 JSON and `WIRE_VERSION = 1` wire codecs, pure functional Event Sourcing abstractions, `scala.concurrent.Future` store traits, in-memory stores, and the Given-When-Then testing kit.

## ADDED Requirements

### Requirement: Cross-compiled zero-dependency Scala 3 core and testing artifacts
`io.github.moonrockz.eventing %%% "eventing-core"` and `io.github.moonrockz.eventing %%% "eventing-testing"` SHALL compile with Scala 3 (`3.3.x` LTS) across `JVMPlatform` (bytecode `--release 17`), `JSPlatform`, and `NativePlatform` (Scala Native `0.5.x`) using `sbt` with `sbt-scalajs-crossproject` and `sbt-scala-native-crossproject`. `eventing-core` SHALL declare zero third-party runtime dependencies, and `eventing-testing` SHALL depend only on `eventing-core`.

#### Scenario: Core and testing artifacts build and run across JVM, Scala.js, and Scala Native without native binaries
- **WHEN** a Scala 3 project depends on `eventing-core` and `eventing-testing` on JVM, Scala.js, or Scala Native without installing any native library or npm bridge package
- **THEN** compilation and execution succeed with zero third-party runtime dependencies and without `--enable-native-access`

### Requirement: Opaque domain types with smart constructors matching MoonBit validation
`eventing-core` SHALL model all 15 primitives as Scala 3 `opaque type` values with `Either[E, T]` smart constructors (`StreamId`, `StreamType`, `EventId`, `EventType`, `ContentType`, `CorrelationId`, `CausationId`, `ProjectionName`, `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `SchemaVersion`, `BatchSize`, `RetryPolicy`, `Timestamp`). All validation rules, including Unicode `White_Space`, SHALL match `pkgs/eventing/` identically.

#### Scenario: Smart constructors match MoonBit across every boundary violation, Unicode whitespace, and 64-bit Long extreme
- **WHEN** the cross-implementation parity test invokes both Scala `eventing-core` smart constructors and MoonBit (`OP_CORE_VALIDATE_PRIMITIVE` on JVM/Native; `@moonrockz/eventing/bridge` on JS) on empty strings, ASCII whitespace, Unicode `White_Space` (`U+0085`, `U+00A0`, `U+202F`), non-whitespace control characters (`U+001C`–`U+001F`), oversized strings, non-positive values, `Long.MaxValue` overflow on `next`/`addMillis`, and 64-bit values `9007199254740993L` and `Long.MaxValue`
- **THEN** Scala and MoonBit return identical `Right`/`Left(<typed-error-enum>)` outcomes and preserve full 64-bit precision across JVM, Scala.js, and Scala Native

### Requirement: Immutable Scala 3 enum ADTs, IArray binary payloads, and ordered metadata
`eventing-core` SHALL model discriminated unions and errors as Scala 3 `enum` ADTs (`ExpectedVersion`, `Payload`, `PayloadKind`, `ReadDirection`, `CommandOutcome`, `CodecError`, `EventStoreError`, `OverflowError`, `JsonValue`). `BinaryPayload` SHALL wrap immutable `IArray[Byte]` with copy-on-ingress and copy-on-read `toByteArray`, `JsonValue.Num` SHALL preserve raw numeric `repr: Option[String]`, and `EventMetadata` SHALL store custom entries in an immutable `ListMap[String, String]`.

#### Scenario: Mutating caller byte arrays never mutates values and metadata preserves insertion order
- **WHEN** a caller mutates an `Array[Byte]` passed into `BinaryPayload` or returned from `toByteArray`, parses JSON containing integers larger than `2^53`, or inserts more than four custom keys (including `"__proto__"`) into `EventMetadata`
- **THEN** previously constructed `BinaryPayload`, `Payload`, `ProposedEvent`, `StoredEvent`, and `Snapshot` values remain unchanged, large JSON numbers serialize verbatim, and `EventMetadata.entries` preserves exact insertion order across JVM, Scala.js, and Scala Native

### Requirement: Zero-dependency RFC 8259 JSON and canonical WIRE_VERSION 1 codecs
`eventing-core` SHALL include a zero-dependency RFC 8259 JSON parser and serializer for `JsonValue` (with deterministic cross-platform finite number formatting) and canonical externally tagged camelCase wire codecs (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success; decimal strings for `Int64`; `"NaN"`/`"Infinity"`/`"-Infinity"` for non-finite `Double`) matching `WIRE_VERSION = 1`.

#### Scenario: Scala wire codecs match every committed golden vector across all three platforms
- **WHEN** `eventing-core` wire tests run on JVM, Scala.js, and Scala Native iterating every vector committed in `bindings/js/wire/vectors.json`
- **THEN** every committed core and adapter vector decodes and re-encodes with canonical structural and wire equality at `wireVersion == 1`

### Requirement: Pure functional abstractions, Future store traits, and MoonBit behavioral parity
`eventing-core` SHALL provide `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `SnapshotConfig`, `SnapshotSource`, `Clock`, `IdGenerator`, `EventStore`, `CheckpointStore`, `SnapshotStore` (returning `scala.concurrent.Future[Either[EventStoreError, A]]`), `DeciderRunner`, `CatchUpRunner`, `projectStream`, and thread-safe cross-platform `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore`.

#### Scenario: DeciderRunner, CatchUpRunner, and InMemoryEventStore match MoonBit core-acceptance parity
- **WHEN** the Scala parity suite executes `DeciderRunner` concurrency retry, `NoOp`/`Rejected` append skipping, snapshot interval saving, `Upcaster` pipelines, and `CatchUpRunner` checkpoint pagination across JVM, Scala.js, and Scala Native
- **THEN** observable outcomes match `tests/core-acceptance/` and `InMemoryEventStore` passes every case of the shared Scala `EventStore` conformance suite

### Requirement: Given-When-Then BDD specification kit in eventing-testing
`eventing-testing` SHALL expose `given(decider, history).when(command)` assertions (`thenEvents`, `thenNoEvents`, `thenRejected`) returning `Either[BddAssertionError, Unit]`, along with deterministic `FakeClock` (returning `Either[FakeClockError, Unit]` on `advance`) and `SequentialIdGenerator` (returning `Either[SequentialIdGeneratorError, SequentialIdGenerator]` on custom prefix validation).

#### Scenario: Given-When-Then specification and test doubles report typed errors and mismatches
- **WHEN** a test runs `given(decider, history).when(command)` asserting with `thenEvents`, `thenNoEvents`, or `thenRejected`, or passes invalid deltas/prefixes to `FakeClock` or `SequentialIdGenerator` on JVM, Scala.js, or Scala Native
- **THEN** matching assertions return `Right(())`, mismatches return `Left(<BddAssertionError>)`, and invalid test-double inputs return `Left(<FakeClockError | SequentialIdGeneratorError>)`
