# indexeddb-event-store Specification

## Purpose

Defines the transactional `IndexedDbEventStore`, `IndexedDbCheckpointStore`, and `IndexedDbSnapshotStore` behavior driven by the shared `IdbTransactionProgram` on `InMemoryIdbBackend` (all four targets) and the Web Platform `indexedDB` runtime (`js` target, verified against `fake-indexeddb` in Node and native Chromium via Playwright).

## Requirements

### Requirement: Atomic single-transaction append, durability, and optimistic concurrency
When `append` executes on an IndexedDB event store, the system SHALL derive the stream head and global tail inside one `readwrite` `IDBTransaction` configured with `IdbDurability`, SHALL enforce `ExpectedVersion` (`Any`, `NoStream`, `StreamExists`, `Exact(v)`) and immutable `StreamType` consistency, and SHALL commit all events atomically or persist zero events on failure.

#### Scenario: Optimistic concurrency mismatch aborts the transaction cleanly
- **WHEN** stream `"account-1"` is at version `2` and `append` supplies `ExpectedVersion::Exact(1)` with two proposed events
- **THEN** `append` raises `EventStoreError::ConcurrencyConflict` with `actual = Some(2)` and persists zero new events

#### Scenario: Conflicting StreamType on an existing stream raises InvalidStream
- **WHEN** stream `"account-1"` exists with `StreamType("account")` and `append` supplies `StreamType("order")`
- **THEN** `append` raises `EventStoreError::InvalidStream` and modifies zero object stores

#### Scenario: Empty append batch validates preconditions without creating absent streams
- **WHEN** `append` receives an empty array `[]` on an absent stream with `ExpectedVersion::NoStream`
- **THEN** `append` succeeds with `next_expected_version = None`, `recorded_events = []`, and leaves the stream absent

### Requirement: Global EventId uniqueness and idempotent append retry
The IndexedDB event store SHALL enforce global `EventId` uniqueness across all streams via a unique index (normalizing `ConstraintError` to `DuplicateEventId`), SHALL reject intra-batch duplicates and conflicting `EventId` reuse atomically, and SHALL return the original `AppendResult` on an exact `EventId` sequence retry at the original `NoStream` or `Exact(v)` position.

#### Scenario: Idempotent retry returns original coordinates without duplicating events
- **WHEN** a caller commits `[e1, e2]` at `ExpectedVersion::NoStream`, appends `[e3]`, and retries `[e1, e2]` at `ExpectedVersion::NoStream`
- **THEN** the retry writes zero new records and returns the exact original `AppendResult` with original `StreamVersion` and `GlobalPosition` values

#### Scenario: Cross-stream EventId reuse fails atomically
- **WHEN** a caller appends an event to stream B reusing an `EventId` already committed on stream A
- **THEN** the transaction aborts with `EventStoreError::DuplicateEventId` and writes zero records

### Requirement: Stream reads, global reads, and Phase 1 EventStore conformance
The IndexedDB event store SHALL implement `read_stream` (`Forward` and `Backward` via reverse cursor, inclusive `from_version`, `BatchSize`), `read_all` (ascending `GlobalPosition`, exclusive `after_position`, optional `StreamType` filter handling absent `stream_type` cleanly, `BatchSize`), and `stream_version`, passing the shared Phase 1 conformance suite on `InMemoryIdbBackend` (4 targets) and `fake-indexeddb` (`js`).

#### Scenario: Shared Phase 1 conformance suite passes on both in-memory and fake-indexeddb backends
- **WHEN** `tests/indexeddb-conformance` (all four targets) and `tests/indexeddb-js-conformance` (`js` with `fake-indexeddb`) execute the shared Phase 1 conformance suite
- **THEN** every conformance check passes with zero skips, including untyped streams alongside `StreamType`-filtered `read_all` queries

### Requirement: CheckpointStore and SnapshotStore persistence across reopen
The IndexedDB adapter SHALL implement `CheckpointStore` in `eventing_checkpoints` and `SnapshotStore` in `eventing_snapshots` (copying `Bytes` into standalone `Uint8Array` instances for native binary storage on `js`), returning `None` for absent keys and surviving database close and reopen.

#### Scenario: Checkpoints and binary snapshots survive close and reopen
- **WHEN** a caller saves checkpoints and JSON/binary snapshots (including slices of a larger `Bytes` buffer), closes `IndexedDbStore`, and reopens the same database name
- **THEN** loading returns the exact latest `GlobalPosition` checkpoints and `Snapshot` records with unmodified `version`, `schema_version`, `recorded_at`, and payload bytes

### Requirement: Close lifecycle, close reason, and multi-tab versionchange handling
When a caller closes an `IndexedDbStore`, receives an IndexedDB `versionchange` event from another tab, or observes an abnormal `onclose` event, the system SHALL close the underlying `IDBDatabase` handle idempotently, record the `IndexedDbCloseReason` (`Explicit`, `VersionChange`, or `Abnormal`), and reject subsequent operations with `EventStoreError::StorageError`.

#### Scenario: Operations after close fail with typed StorageError and expose close reason
- **WHEN** a caller closes `IndexedDbStore` explicitly or triggers a `versionchange` from a second handle
- **THEN** `is_closed()` returns `true`, `close_reason()` reports `Some(Explicit)` or `Some(VersionChange)`, repeated `close()` calls succeed idempotently, and every subsequent store operation raises `EventStoreError::StorageError`
