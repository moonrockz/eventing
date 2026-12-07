# postgres-event-store Specification

## Purpose

Defines the durable PostgreSQL implementations of the Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts, including single-roundtrip atomic appends, structured `SQLSTATE 23505` error normalization, lossless payload persistence, and stream archiving.

## Requirements

### Requirement: Single-roundtrip atomic append with ExpectedVersion enforcement
When `append` writes a non-empty batch of `ProposedEvent` values to PostgreSQL, the store SHALL evaluate `ExpectedVersion` (`Any`, `NoStream`, `StreamExists`, or `Exact(StreamVersion)`), insert all events with consecutive `stream_version` values and monotonically increasing `BIGSERIAL` `seq_id` values, update stream metadata, and return assigned `seq_id` and `stream_version` values via `RETURNING` atomically in a single database roundtrip on the non-conflicting path.

#### Scenario: Concurrent appends on one stream enforce optimistic concurrency
- **WHEN** two concurrent callers execute `append` against the same stream with the same `ExpectedVersion::Exact(v)` and distinct `EventId` batches
- **THEN** exactly one append commits with consecutive `stream_version` values starting at `v + 1`, and the other fails with `EventStoreError::ConcurrencyConflict` without committing partial events

#### Scenario: Concurrent first appends with ExpectedVersion::Any both succeed
- **WHEN** two concurrent callers append distinct batches to an absent stream using `ExpectedVersion::Any`
- **THEN** the stream-creation race is resolved by locking the committed stream row and appending against its current version so both batches persist atomically with consecutive non-overlapping `StreamVersion` values and zero `ConcurrencyConflict` errors

#### Scenario: Empty append validates ExpectedVersion without allocating positions
- **WHEN** `append` receives an empty `ProposedEvent` array with an `ExpectedVersion`
- **THEN** the store checks `ExpectedVersion` against the current stream state, raises `EventStoreError::ConcurrencyConflict` on mismatch, and returns an empty `AppendResult` without consuming `seq_id` values on match

### Requirement: Idempotent append retry and duplicate EventId rejection
When `append` encounters duplicate `EventId` values within one batch or conflicting reuse on a stream, the store SHALL raise `EventStoreError::DuplicateEventId` without writing events; when retried with the exact committed `EventId` sequence at the pre-append `ExpectedVersion`, the store SHALL return the original `AppendResult` without duplicating rows.

#### Scenario: Duplicate EventId inside one batch fails before database write
- **WHEN** a caller supplies two `ProposedEvent` values carrying the same `EventId` in a single `append` call
- **THEN** the store rejects the batch with `EventStoreError::DuplicateEventId` and persists zero rows

#### Scenario: Retrying an already committed batch returns the original AppendResult
- **WHEN** a caller appends `[e1, e2]` with `ExpectedVersion::NoStream` and retries the identical call after commit
- **THEN** PostgreSQL returns the originally committed `StreamVersion` and `GlobalPosition` values and the stream still contains only `[e1, e2]`

### Requirement: Structured PostgreSQL unique violation normalization
When `moonpostgres` returns `DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None`, the store SHALL normalize that failure into a stream-creation retry for `ExpectedVersion::Any`, an idempotent `AppendResult`, `EventStoreError::DuplicateEventId`, or `EventStoreError::ConcurrencyConflict` using structured fields and stream state inspection without matching on error message text.

#### Scenario: SQLSTATE 23505 on ExpectedVersion::Any stream creation retries against committed row
- **WHEN** a unique violation with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None` occurs during stream creation for `ExpectedVersion::Any` with non-duplicate `EventId`s
- **THEN** the store retries by locking the now-existing stream row and appending against its current version instead of raising `EventStoreError::ConcurrencyConflict`

#### Scenario: SQLSTATE 23505 on stream version conflict maps to ConcurrencyConflict
- **WHEN** a unique violation with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None` occurs for non-matching concurrent `EventId`s
- **THEN** the store raises `EventStoreError::ConcurrencyConflict` carrying the `StreamId`, `ExpectedVersion`, and observed actual `StreamVersion`

#### Scenario: SQLSTATE 23505 on conflicting EventId maps to DuplicateEventId
- **WHEN** a unique violation with `kind == Integrity`, `sqlstate == Some("23505")`, and `code == None` occurs because an incoming `EventId` already exists outside an idempotent retry prefix
- **THEN** the store raises `EventStoreError::DuplicateEventId` carrying the `StreamId` and colliding `EventId`

### Requirement: Stream reading, global log reading, and lossless payload round-trip
The PostgreSQL `EventStore` SHALL implement `read_stream` (`Forward` and `Backward`, optional `from_version`, optional `BatchSize`), `read_all` (strictly ordered by `seq_id`, optional `after_position`, optional `StreamType`, optional `BatchSize`), and `stream_version`, preserving JSONB and binary payloads, `EventMetadata`, `SchemaVersion`, and explicit `Clock` timestamps without loss.

#### Scenario: JSONB and binary payloads round-trip with full metadata fidelity
- **WHEN** a caller appends one event carrying `Payload::Json` and one event carrying `Payload::Binary` with a `ContentType`, `CorrelationId`, `CausationId`, and custom metadata entries using an injected `Clock`
- **THEN** reading the stream returns identical `Payload`, `EventMetadata`, `SchemaVersion`, and `Timestamp` values

#### Scenario: JSON payloads containing NUL escapes round-trip losslessly as Payload::Json
- **WHEN** a caller persists an event or snapshot carrying a valid `Payload::Json` string containing `\u0000`
- **THEN** the store persists it via the `'json_raw'` fallback without PostgreSQL JSONB rejection and decodes it back as the exact `Payload::Json` value

#### Scenario: Global log read_all filters by StreamType in strict seq_id order
- **WHEN** events are appended across streams of `StreamType` `"account"` and `"ledger"` and `read_all` filters by `"account"` with a `BatchSize`
- **THEN** paginated `read_all` calls return only `"account"` events in strictly increasing `GlobalPosition` order with no duplicates

### Requirement: Stream archiving
The PostgreSQL store SHALL support marking an existing stream as archived (`is_archived = true`), rejecting subsequent appends to that stream with `EventStoreError::InvalidStream` while keeping historical events readable via `read_stream`.

#### Scenario: Appending to an archived stream fails while reads continue to work
- **WHEN** a stream with committed events is archived and a caller attempts to `append` a new event to it
- **THEN** `append` raises `EventStoreError::InvalidStream`, no event is written, and `read_stream` continues to return the stream's historical events

### Requirement: Durable PostgreSQL CheckpointStore and SnapshotStore
The system SHALL implement the Phase 1 async `CheckpointStore` trait against the `event_progression` table and the Phase 1 async `SnapshotStore` trait against the `snapshots` table with atomic upsert semantics.

#### Scenario: Checkpoint upsert persists latest GlobalPosition per ProjectionName
- **WHEN** `CheckpointStore::save` stores `GlobalPosition` `10` and later `25` for a `ProjectionName`
- **THEN** `CheckpointStore::load` returns `Some(GlobalPosition(25))` while other projection names remain unaffected

#### Scenario: Snapshot upsert replaces prior snapshot for the same StreamId
- **WHEN** `SnapshotStore::save` stores a `Snapshot` at `StreamVersion` `5` and later at `StreamVersion` `12` for the same `StreamId`
- **THEN** `SnapshotStore::load` returns the `Snapshot` at `StreamVersion` `12` with matching `SchemaVersion`, `Payload`, and `Timestamp`
