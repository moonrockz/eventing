# event-store-contract Specification

## Purpose

Defines the backend-agnostic async `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts, typed `EventStoreError` failures, `DeciderRunner` command execution with optimistic-concurrency retries, and Live and Checkpointed catch-up projection runners.

## Requirements

### Requirement: Async EventStore contract without external runtime dependency
The system SHALL define an open `EventStore` trait exposing `async fn` operations for `append`, `read_stream`, `read_all`, and `stream_version` using MoonBit core only, with no external async runtime or database dependency.

#### Scenario: Backend implements EventStore without core changes
- **WHEN** a storage backend in `moonrockz/eventing` or a separate adapter module implements `EventStore`
- **THEN** callers can execute `append`, `read_stream`, `read_all`, and `stream_version` polymorphically against the trait across supported targets

### Requirement: Atomic append and optimistic concurrency enforcement
When `append` writes a non-empty batch of `ProposedEvent` values to a stream with an `ExpectedVersion`, the store SHALL check the precondition and persist all events atomically with consecutive `StreamVersion` values and strictly increasing `GlobalPosition` values, or persist none and raise `EventStoreError::ConcurrencyConflict`.

#### Scenario: NoStream succeeds on absent stream and fails on existing stream
- **WHEN** `append` targets a new stream with `ExpectedVersion::NoStream`
- **THEN** the batch is persisted starting at `StreamVersion` `1`, and a subsequent `append` with `ExpectedVersion::NoStream` and different `EventId` values raises `EventStoreError::ConcurrencyConflict` without writing events

#### Scenario: Exact version mismatch rejects the entire batch
- **WHEN** a stream is at version `2` and `append` supplies `ExpectedVersion::Exact(1)` with two new events
- **THEN** `append` raises `EventStoreError::ConcurrencyConflict` carrying the stream, expected version, and actual version, and the stream remains at version `2`

#### Scenario: StreamExists fails on absent stream and succeeds on existing stream
- **WHEN** `append` supplies `ExpectedVersion::StreamExists`
- **THEN** it raises `EventStoreError::ConcurrencyConflict` on an absent stream and appends sequentially on a stream with at least one event

### Requirement: Idempotent append retry by EventId
When `append` is retried on the same stream with the exact same `EventId` sequence and pre-append `ExpectedVersion` as an already-committed batch at that position, the store SHALL treat the retry as idempotent and return the existing commit result without duplicating events.

#### Scenario: Retrying an already committed batch does not duplicate events
- **WHEN** a batch `[e1, e2]` is appended with `ExpectedVersion::NoStream` and the exact same call is issued a second time
- **THEN** the second call succeeds with the original committed version and positions and the stream still contains only `[e1, e2]`

#### Scenario: Duplicate EventId within one batch is rejected
- **WHEN** a single `append` call includes two `ProposedEvent` items carrying the same `EventId`
- **THEN** the store rejects the batch with a typed `EventStoreError` and persists zero events

### Requirement: Stream and global log reading semantics
The `EventStore` contract SHALL support reading a single stream via `read_stream` (ordered by `StreamVersion`, supporting `Forward` and `Backward` directions, optional starting version, and `BatchSize`), reading the global log via `read_all` (strictly ordered by `GlobalPosition` with optional `StreamType` filter and `BatchSize`), and querying `stream_version`.

#### Scenario: Reading an absent stream returns an empty result
- **WHEN** `read_stream` or `stream_version` is called for a stream that has no events
- **THEN** `read_stream` returns an empty sequence and `stream_version` returns `None`

#### Scenario: Global log preserves cross-stream append order
- **WHEN** events are appended to stream A, then stream B, then stream A
- **THEN** `read_all` returns all three events in strictly increasing `GlobalPosition` order matching their commit sequence

#### Scenario: Batch pagination resumes without gaps or duplicates
- **WHEN** a caller reads a stream or global log in pages of `BatchSize` `2` starting after the last seen version or `GlobalPosition`
- **THEN** concatenating all pages yields every event exactly once in order

### Requirement: Typed EventStoreError hierarchy
The system SHALL model storage failures as a typed `EventStoreError` `suberror` distinguishing at least `ConcurrencyConflict`, `DuplicateEventId`, `CodecError`, `InvalidStream`, and `StorageError`, so every backend maps storage-specific failures to uniform semantic variants.

#### Scenario: Callers match on typed concurrency conflict without parsing messages
- **WHEN** an optimistic concurrency failure occurs in any `EventStore` implementation
- **THEN** callers handle it via exhaustive pattern matching on `EventStoreError::ConcurrencyConflict` without inspecting error message text

### Requirement: Async CheckpointStore and SnapshotStore contracts
The system SHALL define open async `CheckpointStore` (`load`, `save` keyed by `ProjectionName` and `GlobalPosition`) and `SnapshotStore` (`load`, `save` keyed by `StreamId` with `StreamVersion`, `SchemaVersion`, `Payload`, and `Timestamp`) traits with zero external dependencies.

#### Scenario: Checkpoint round-trips per projection name
- **WHEN** a projection saves `GlobalPosition` `5` under its `ProjectionName` and later loads it
- **THEN** `load` returns `Some(GlobalPosition(5))` while an unknown `ProjectionName` returns `None`

#### Scenario: Snapshot stores latest folded state with exact StreamVersion
- **WHEN** a `Snapshot` is saved for a `StreamId` at `StreamVersion` `10`
- **THEN** loading that `StreamId` returns the `Snapshot` carrying `StreamVersion` `10`, and saving a newer `Snapshot` at version `20` replaces it

### Requirement: DeciderRunner command execution and conflict retry
The system SHALL provide a `DeciderRunner` that loads stream history (optionally starting from a `Snapshot` and folding only tail events after the snapshot version), applies upcasters and `EventCodec`, folds state, evaluates `Decider::decide`, appends emitted events using optimistic concurrency, and retries on `ConcurrencyConflict` up to a configured retry policy.

#### Scenario: Accepted idempotent no-op skips store append
- **WHEN** `Decider::decide` returns `Ok([])` during `DeciderRunner` execution
- **THEN** `DeciderRunner` returns an accepted no-op outcome and does not call `EventStore::append`

#### Scenario: Domain rejection skips store append
- **WHEN** `Decider::decide` returns `Err(rejection)` during `DeciderRunner` execution
- **THEN** `DeciderRunner` returns the typed domain rejection and leaves the event store unchanged

#### Scenario: Concurrency conflict retries up to configured limit
- **WHEN** `EventStore::append` raises `ConcurrencyConflict` on the first attempt and `RetryPolicy` allows retries
- **THEN** `DeciderRunner` reloads the latest stream events, re-runs `decide`, and succeeds if the retry appends cleanly or raises `ConcurrencyConflict` once retries are exhausted

#### Scenario: Snapshot accelerates reload without changing folded state
- **WHEN** a `Snapshot` exists at version `5` and the stream holds events `1..=8`
- **THEN** `DeciderRunner` loads the snapshot and reads only events `6..=8` to produce the exact state equivalent to folding events `1..=8` from `initial`

### Requirement: Live and Checkpointed catch-up projection runners
The system SHALL provide a Live projection runner that folds a pure `View` from `initial` (or from a persisted `Snapshot` carrying both state and `StreamVersion`) without reading a position-only checkpoint, and a Checkpointed catch-up runner (`CatchUpRunner`) that drives a durable projection handler owning its read-model state and advances `CheckpointStore` only after each batch succeeds.

#### Scenario: Live projection computes current read state without checkpointing
- **WHEN** a Live projection runner executes a `View` over a stream with three events
- **THEN** it folds from `initial` across all three events and returns the complete read state without reading or writing `CheckpointStore`

#### Scenario: Live projection resumes from a Snapshot carrying state and version
- **WHEN** a Live projection runner loads a `Snapshot` at version `3` for a stream containing five events
- **THEN** it restores the snapshot state and folds only events `4..=5`, producing the exact state equivalent to folding events `1..=5` from `initial`

#### Scenario: Catch-up projection resumes strictly after its saved checkpoint with durable handler state
- **WHEN** a Checkpointed catch-up projection handler persists read-model updates for events `1..=3`, advances checkpoint `3`, and restarts after events `4..=5` are appended
- **THEN** the next run loads checkpoint `3`, delivers only events `4..=5` to the durable handler, preserves prior read-model state through event `3`, and updates the checkpoint to `5`

#### Scenario: Failed catch-up batch does not advance checkpoint
- **WHEN** a durable projection handler fails while processing a batch of events `4..=5`
- **THEN** `CheckpointStore` remains at checkpoint `3` so the subsequent run retries events `4..=5`
