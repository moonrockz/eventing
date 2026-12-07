# event-primitives Specification

## Purpose

Defines the immutable domain value types, smart constructors, typed parse errors, event envelope typestate, and explicit clock and identifier inputs shared across all `moonrockz/eventing` capabilities.

## Requirements

### Requirement: Validated identifier primitives
When raw text is parsed into an identifier primitive (`StreamId`, `StreamType`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`, or `ContentType`), the system SHALL construct the immutable domain value only when the input satisfies that type's syntax rules, and SHALL raise a typed parse error naming the input and violated rule otherwise.

#### Scenario: Empty or whitespace-only identifier is rejected
- **WHEN** a caller constructs a `StreamId`, `EventId`, `EventType`, `ProjectionName`, or `ContentType` from an empty or whitespace-only string
- **THEN** the constructor raises a typed parse error identifying the empty input rule

#### Scenario: Leading or trailing whitespace or control characters are rejected
- **WHEN** a caller supplies a string with leading whitespace, trailing whitespace, or ASCII control characters to an identifier constructor
- **THEN** the constructor raises a typed parse error identifying the violated character rule without silently mutating the value

#### Scenario: Valid identifier round-trips to its canonical text
- **WHEN** a caller constructs a `StreamId` or `EventType` from a valid non-empty string within length bounds
- **THEN** the value is created with private fields and its text accessor returns the exact accepted string

### Requirement: Monotonic version, position, and limit primitives
When raw integers are parsed into `StreamVersion`, `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, or `BatchSize`, the system SHALL accept only strictly positive values (1 or greater), SHALL raise a typed parse error for zero or negative values, and SHALL provide non-failing constructors for known-valid initial values.

#### Scenario: Zero or negative version is rejected
- **WHEN** a caller constructs a `StreamVersion`, `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, or `BatchSize` from `0` or `-1`
- **THEN** the constructor raises a typed parse error naming the non-positive value

#### Scenario: Valid initial and stepped versions preserve strict order
- **WHEN** a caller creates `StreamVersion::first()` and advances it with `next()`
- **THEN** `first()` equals version `1`, `next()` yields version `2`, and comparison orders `1 < 2`

#### Scenario: Timestamp represents a non-negative instant
- **WHEN** a caller constructs a `Timestamp` from a negative epoch millisecond value
- **THEN** the constructor raises a typed parse error, while `0` and positive epoch millisecond values succeed

### Requirement: ExpectedVersion algebraic preconditions
The system SHALL represent optimistic concurrency preconditions exclusively as the algebraic enum `ExpectedVersion` with variants `Any`, `NoStream`, `StreamExists`, and `Exact(StreamVersion)`.

#### Scenario: Exact version requires a validated StreamVersion
- **WHEN** a caller constructs `ExpectedVersion::Exact(v)`
- **THEN** `v` is a validated `StreamVersion` (1 or greater), making negative or zero expected versions unrepresentable

#### Scenario: Preconditions cover all stream states exhaustively
- **WHEN** a store evaluates an `ExpectedVersion` against an absent stream or an existing stream at version `N`
- **THEN** `Any` matches any stream state, `NoStream` matches only an absent stream, `StreamExists` matches any version `>= 1`, and `Exact(V)` matches only when the stream exists at version `V`

### Requirement: Typed event payloads
The system SHALL represent serialized event payloads as the algebraic union `Payload` with variants `Json(Json)` and `Binary(Bytes, content_type~ : ContentType)`.

#### Scenario: Binary payload always carries a validated ContentType
- **WHEN** a caller constructs a binary `Payload`
- **THEN** the caller supplies a validated `ContentType`, making untyped binary payloads unrepresentable

#### Scenario: JSON payload preserves structured JSON data
- **WHEN** a caller constructs `Payload::Json(value)`
- **THEN** reading the payload returns the exact structured JSON value without lossy string re-parsing

### Requirement: Immutable EventMetadata without alias leakage
The system SHALL store tracing identifiers (`CorrelationId`, `CausationId`) and custom string attributes inside an immutable `EventMetadata` value that never leaks mutable `Array` or `Map` aliases across API boundaries.

#### Scenario: Updating metadata returns a new value
- **WHEN** a caller adds or updates a custom entry on an existing `EventMetadata` value
- **THEN** the original `EventMetadata` value remains unchanged and the returned `EventMetadata` contains the updated entry

#### Scenario: Mutating caller-owned collections cannot alter EventMetadata
- **WHEN** a caller constructs `EventMetadata` from a map or reads entries from it and mutates the external map afterward
- **THEN** the stored `EventMetadata` contents remain unaffected

### Requirement: ProposedEvent and StoredEvent typestate separation
The system SHALL distinguish unrecorded events (`ProposedEvent`) from persisted events (`StoredEvent[E]`) as separate immutable types so store-assigned coordinates (`StreamId`, optional `StreamType`, `StreamVersion`, `GlobalPosition`, and recorded `Timestamp`) exist only on `StoredEvent[E]`.

#### Scenario: ProposedEvent carries only caller-authored fields
- **WHEN** a caller constructs a `ProposedEvent`
- **THEN** it holds `EventId`, `EventType`, `SchemaVersion`, `Payload`, and `EventMetadata`, and has no `StreamVersion` or `GlobalPosition` field

#### Scenario: StoredEvent carries complete persistence coordinates
- **WHEN** an event store records or loads an event as `StoredEvent[E]`
- **THEN** the value exposes validated `EventId`, `StreamId`, optional `StreamType`, `StreamVersion`, `GlobalPosition`, `EventType`, `SchemaVersion`, recorded `Timestamp`, `EventMetadata`, and event data `E`

### Requirement: Explicit Clock and IdGenerator dependencies
When an operation requires a current timestamp or a new `EventId`, the system SHALL obtain them exclusively from caller-supplied `Clock` and `IdGenerator` values and SHALL NOT read ambient system time or global random state.

#### Scenario: Deterministic execution with injected clock and ID generator
- **WHEN** two identical executions run with the same deterministic `Clock` and `IdGenerator`
- **THEN** both executions produce identical `Timestamp` and `EventId` values across all four compilation targets
