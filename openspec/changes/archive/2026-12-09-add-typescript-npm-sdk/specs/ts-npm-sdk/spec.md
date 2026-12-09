# ts-npm-sdk Specification

## Purpose

Defines the core TypeScript npm package `@moonrockz/eventing` (`sdks/ts/packages/eventing/`) and its subpath exports (`.`, `./memory`, `./testing`, `./bridge`), providing strict opaque domain types, externally tagged unions, immutable payloads and metadata, pure functional Event Sourcing abstractions, in-memory stores, the Given-When-Then BDD specification kit, and the typed `./bridge` contract for sibling adapters and Scala.js.

## ADDED Requirements

### Requirement: Zero-dependency ESM package with strict subpath exports and typed bridge
`@moonrockz/eventing` SHALL be published as a pure ESM package (`"type": "module"`, `"sideEffects": false`) with zero runtime dependencies, strict TypeScript `.d.ts` declarations, and explicit `exports` for `.`, `./memory`, `./testing`, and `./bridge`. The `./bridge` subpath SHALL export runtime `WIRE_VERSION` (`1`) and typed `BridgeReply` functions backed by a compiled TypeScript entry wrapping the staged MoonBit bundle.

#### Scenario: TypeScript consumer imports all public and bridge entry points under strict settings
- **WHEN** a TypeScript project with `"strict": true` and `"moduleResolution": "NodeNext"` imports from `@moonrockz/eventing`, `@moonrockz/eventing/memory`, `@moonrockz/eventing/testing`, and `@moonrockz/eventing/bridge`
- **THEN** `tsc --noEmit` succeeds with zero type errors and `./bridge` exposes runtime `WIRE_VERSION === 1` and typed `BridgeReply` functions matching runtime shapes

### Requirement: Opaque domain types with smart constructors returning externally tagged Result
`@moonrockz/eventing` SHALL model all 15 eventing identity, version, position, batch, retry, and timestamp primitives as opaque branded types constructed via smart constructors returning externally tagged `Result<T, E>` (`{ ok: T } | { err: E }`). `Result.isOk` SHALL check key presence (`"ok" in r`), and invalid strings, floats, `NaN`, and out-of-range `Int32`/`Int64` values SHALL return `{ err }`.

#### Scenario: Smart constructors reject invalid inputs across all 15 primitives
- **WHEN** a caller constructs any of the 15 primitives (`StreamId`, `StreamType`, `EventId`, `EventType`, `ContentType`, `CorrelationId`, `CausationId`, `ProjectionName`, `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `SchemaVersion`, `BatchSize`, `RetryPolicy`, `Timestamp`) with empty strings, surrounding whitespace, control characters, non-positive numbers, floats, `NaN`, or out-of-range `Int32`/`Int64` values (such as `2n ** 63n` or `-1n`)
- **THEN** each smart constructor returns `{ err: <typed-camelCase-error> }` without throwing or wrapping around

#### Scenario: Large 64-bit bigint values round-trip without 53-bit truncation
- **WHEN** a caller constructs `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, or `Timestamp` with `9007199254740993n` or `9223372036854775807n`
- **THEN** the returned domain value preserves the exact `bigint` value across store operations

### Requirement: Externally tagged unions, private handles, and deep value immutability
`@moonrockz/eventing` SHALL use externally tagged camelCase objects (`{"variant": {}}` for unit variants) for all discriminated unions and errors, SHALL store native handles in `#private` fields, SHALL expose binary bytes via copy-on-read `toBytes(): Uint8Array`, SHALL deep-freeze `JsonValue` payloads, and SHALL isolate `EventMetadata` custom entries from caller mutation and `__proto__` pollution.

#### Scenario: Mutating caller bytes, JSON objects, or metadata records never mutates domain values
- **WHEN** a caller mutates a source `Uint8Array`, a `toBytes()` return value, a nested JSON payload object, or a metadata record containing `"__proto__"`
- **THEN** already-constructed `Payload`, `EventMetadata`, `ProposedEvent`, `StoredEvent`, and `Snapshot` instances remain unchanged and prototype chains remain intact

### Requirement: Typed functional core abstractions, runners, and MoonBit parity
`@moonrockz/eventing` SHALL provide typed generic `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `SnapshotConfig`, `Clock`, `IdGenerator`, `DeciderRunner`, `CatchUpRunner`, and `projectStream`. Stores using `Clock.custom` SHALL serialize `append` and `checkpointStore.save` per store and pre-sample the clock before entering MoonBit so each write gets its own timestamp and throws fail closed.

#### Scenario: DeciderRunner and CatchUpRunner match MoonBit core-acceptance parity
- **WHEN** `DeciderRunner.execute` encounters a single `ConcurrencyConflict` with snapshots enabled and `CatchUpRunner.catchUpAll` runs across two batches with an `Upcaster`
- **THEN** `DeciderRunner` reloads, retries within `RetryPolicy`, saves due snapshots, and returns `{ ok: { accepted: { state, events } } }`, and `CatchUpRunner` resumes strictly after the saved checkpoint

#### Scenario: Concurrent writes under Clock.custom stamp distinct timestamps and throws fail closed
- **WHEN** two concurrent `append` calls (and a `checkpointStore.save`) run against a store configured with an incrementing `Clock.custom`, and another write runs with a throwing `Clock.custom`
- **THEN** each concurrent write records its own sampled timestamp without racing, and the throwing clock resolves to `{ err: { storageError: { reason } } }` without writing any event or leaking store state

### Requirement: In-memory stores and Given-When-Then BDD testing kit
`@moonrockz/eventing/memory` SHALL expose `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore` backed by `bindings/js/core_bridge/`, and `@moonrockz/eventing/testing` SHALL expose `given`, `FakeClock`, and `SequentialIdGenerator` with structural deep equality assertions (`thenEvents`, `thenNoEvents`, `thenRejected`) returning `Result<void, BddAssertionError>`.

#### Scenario: Given-When-Then specification asserts accepted events, no-op, and rejection
- **WHEN** a test runs `given(decider, history).when(command)` and calls `thenEvents`, `thenNoEvents`, or `thenRejected`
- **THEN** matching outcomes return `{ ok: undefined }` and mismatches return `{ err: <externally-tagged-BddAssertionError> }`
