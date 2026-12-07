# in-memory-event-store Specification

## Purpose

Defines the deterministic, zero-dependency in-memory `EventStore`, `CheckpointStore`, and `SnapshotStore` implementations that support both direct synchronous testing without an event loop and full async contract compliance across all four MoonBit targets.

## Requirements

### Requirement: Dual synchronous and async EventStore interface
The system SHALL provide `InMemoryEventStore` exposing both direct synchronous methods for zero-ceremony unit tests without an async runtime and an `EventStore` async trait implementation backed by identical storage semantics.

#### Scenario: Synchronous append and read require no event loop
- **WHEN** a unit test constructs an `InMemoryEventStore` with a deterministic `Clock` and calls its synchronous append and read methods
- **THEN** events are stored, versioned, and returned with no async runtime or coroutine wrapper

#### Scenario: Async EventStore trait calls observe identical state
- **WHEN** events are appended through the async `EventStore` trait on `InMemoryEventStore` and read through synchronous methods (or vice versa)
- **THEN** both views observe the exact same streams, versions, and global positions

### Requirement: Deterministic timestamping via explicit Clock
When `InMemoryEventStore` records an appended batch, it SHALL obtain the recorded `Timestamp` exclusively from the `Clock` supplied at store construction and SHALL assign strictly increasing `GlobalPosition` values starting from `1`.

#### Scenario: Identical inputs and clock produce identical StoredEvent records
- **WHEN** two `InMemoryEventStore` instances receive the same `Clock` and the same sequence of appends
- **THEN** every resulting `StoredEvent` has identical `StreamVersion`, `GlobalPosition`, and `Timestamp` values on `wasm`, `wasm-gc`, `js`, and `native`

### Requirement: In-memory CheckpointStore and SnapshotStore implementations
The system SHALL provide in-memory `CheckpointStore` and `SnapshotStore` implementations supporting both direct synchronous access and async trait implementations with zero external dependencies.

#### Scenario: In-memory checkpoints and snapshots isolate keys
- **WHEN** two projections save different checkpoints or two streams save different snapshots
- **THEN** each projection name and stream identifier retrieves only its own latest saved value

### Requirement: Isolation against caller mutation
`InMemoryEventStore` SHALL return immutable `ReadOnlyArray` results and immutable `StoredEvent` values so caller operations on returned data cannot alter stored history.

#### Scenario: Subsequent appends do not invalidate earlier read snapshots
- **WHEN** a caller reads a stream at version `2` and later appends a third event
- **THEN** the earlier read result still contains exactly the two events at versions `1` and `2`
