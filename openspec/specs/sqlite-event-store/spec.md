# sqlite-event-store Specification

## Purpose

Defines the durable SQLite `EventStore`, `CheckpointStore`, and `SnapshotStore` behavior implementing the Phase 1 storage contracts, including write-serialized transactions, unique-constraint error normalization, payload and metadata fidelity, crash-safe file durability, and shared conformance verification.

## Requirements

### Requirement: Write-serialized atomic append with ExpectedVersion enforcement
When `append` writes a batch of `ProposedEvent` values to the SQLite event store, the system SHALL execute the precondition check and inserts inside an explicit `BEGIN IMMEDIATE` transaction, SHALL assign consecutive `StreamVersion` values and strictly monotonic `GlobalPosition` values, and SHALL commit all events atomically or roll back the entire batch.

#### Scenario: Concurrent or stale append rolls back atomically on version mismatch
- **WHEN** stream `"account-42"` is at version `2` and `append` supplies `ExpectedVersion::Exact(1)` with two new events
- **THEN** the transaction rolls back with zero rows inserted and raises `EventStoreError::ConcurrencyConflict` carrying `stream_id`, `expected`, and `actual = Some(2)`

#### Scenario: Empty append validates ExpectedVersion without writing rows
- **WHEN** `append` receives an empty event batch with `ExpectedVersion::NoStream` on an existing stream
- **THEN** it raises `EventStoreError::ConcurrencyConflict`, whereas with a matching `ExpectedVersion` it returns an `AppendResult` with empty `recorded_events` and unchanged stream coordinates

#### Scenario: Global positions remain strictly monotonic across streams and rollbacks
- **WHEN** events are appended to stream A, then a conflicting append to stream B rolls back, then a valid append to stream B commits
- **THEN** every committed event has a strictly greater `GlobalPosition` than all earlier committed events and never reuses a previous position

### Requirement: Unique-constraint normalization without message parsing
When a SQLite unique-constraint integrity violation occurs during `append`, the system SHALL classify the failure from structured database error metadata and committed stream state—never by parsing error message text—raising `EventStoreError::ConcurrencyConflict` for stream-version collisions and `EventStoreError::DuplicateEventId` for conflicting event identifier reuse.

#### Scenario: Conflicting duplicate EventId within one batch is rejected before commit
- **WHEN** a single `append` call contains two `ProposedEvent` items with the same `EventId`
- **THEN** the store persists zero events and raises `EventStoreError::DuplicateEventId` carrying `stream_id` and `event_id`

#### Scenario: Reusing an existing EventId outside an idempotent retry raises DuplicateEventId
- **WHEN** a caller appends a new event carrying an `EventId` that already exists on the same stream at a different position or on another stream
- **THEN** the transaction rolls back and raises `EventStoreError::DuplicateEventId`

### Requirement: Idempotent append retry by EventId sequence
When `append` receives `ExpectedVersion::NoStream` or `ExpectedVersion::Exact(v)` against a stream that already committed the exact same ordered `EventId` sequence starting at version `1` or `v + 1`, the SQLite event store SHALL return the original committed `AppendResult` without inserting duplicate rows.

#### Scenario: Retrying an already committed batch returns original coordinates
- **WHEN** a caller appends `[e1, e2]` to `"account-42"` with `ExpectedVersion::NoStream` and repeats the identical call with the same `EventId` sequence
- **THEN** the second call succeeds with the original `StreamVersion` and `GlobalPosition` values and the table still contains only two rows

#### Scenario: Same pre-append ExpectedVersion with different EventIds fails as conflict
- **WHEN** a caller retries `ExpectedVersion::NoStream` on `"account-42"` with a different `EventId` sequence than what was committed at version `1`
- **THEN** the store raises `EventStoreError::ConcurrencyConflict` without modifying the stream

### Requirement: Lossless stream reads, global reads, and payload fidelity
The SQLite event store SHALL execute `read_stream` (ordered by `StreamVersion`, supporting `Forward` and `Backward` directions, optional starting version, and `BatchSize`), `read_all` (strictly ordered by `GlobalPosition` with optional `StreamType` filter and `BatchSize`), and `stream_version`, preserving exact `Payload::Json`, `Payload::Binary` with `ContentType`, `EventMetadata`, `SchemaVersion`, and `Timestamp` values.

#### Scenario: JSON and binary payloads with metadata round-trip losslessly
- **WHEN** a caller appends one event carrying `Payload::Json` and another carrying `Payload::Binary` with a validated `ContentType`, `CorrelationId`, `CausationId`, and custom metadata entries
- **THEN** reading the stream returns identical `StoredEvent[Payload]` values with preserved types, bytes, content type, and immutable metadata

#### Scenario: StreamType filter on read_all excludes unrelated categories
- **WHEN** events exist on streams of `StreamType` `"account"` and `"ledger"` and `read_all` filters by `StreamType` `"account"`
- **THEN** only `"account"` events are returned in strictly increasing `GlobalPosition` order with pagination resuming cleanly via `after_position`

#### Scenario: Backward stream read respects starting version and batch size
- **WHEN** a stream contains versions `1..=5` and `read_stream` requests `ReadDirection::Backward` with `from_version = Some(4)` and `batch_size = Some(2)`
- **THEN** it returns versions `[4, 3]` in descending order

### Requirement: Durable CheckpointStore and SnapshotStore persistence
The SQLite adapter SHALL implement `CheckpointStore` and `SnapshotStore` with atomic upsert semantics in `STRICT` tables, returning `None` for absent projections or streams and preserving stored checkpoints and snapshots across database reopens.

#### Scenario: Checkpoint upsert overwrites prior position for the same projection
- **WHEN** a projection saves `GlobalPosition` `5`, then saves `GlobalPosition` `12` under the same `ProjectionName`, and the file-backed database is reopened
- **THEN** `load` returns `Some(GlobalPosition(12))` and another unknown `ProjectionName` returns `None`

#### Scenario: Snapshot upsert stores both JSON and binary payloads across reopen
- **WHEN** a `Snapshot` at `StreamVersion` `10` is saved for `"account-42"`, then replaced with a `Snapshot` at `StreamVersion` `20`, and the file-backed database is reopened
- **THEN** `load` returns the `Snapshot` at `StreamVersion` `20` with identical `SchemaVersion`, `Payload`, and `Timestamp`

### Requirement: Shared Phase 1 EventStore Conformance Suite compliance
The SQLite `EventStore`, `CheckpointStore`, and `SnapshotStore` implementations SHALL execute and pass the identical shared Phase 1 `EventStore` Conformance Suite on `native` (both in-memory and file-backed WAL modes) and on `js` (in-memory mode) with non-zero executed tests on every supported target.

#### Scenario: SQLite passes every shared conformance check on native and js
- **WHEN** the shared conformance suite executes against the SQLite factories for `native` in-memory, `native` file-backed WAL, and `js` in-memory
- **THEN** all seven contract areas pass identically to `InMemoryEventStore` with non-zero executed tests on both targets
