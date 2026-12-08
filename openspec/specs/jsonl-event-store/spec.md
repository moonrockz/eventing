# jsonl-event-store Specification

## Purpose

Defines the append-only JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore` engine supporting both `SingleLog` and canonical `PerStream` directory layouts, manifest layout/version verification, shared lazy byte-offset indexing, optimistic concurrency, global `EventId` idempotency, and per-key atomic checkpoints and snapshots.

## Requirements

### Requirement: Store initialization and manifest layout/version guard
When a JSONL store opens a root directory, the system SHALL create the directory structure and write `manifest.json` (`{"format_version":1,"layout":"single_log"|"per_stream"}`) atomically if absent, and SHALL reject reopening an existing directory whose manifest records an unsupported format version or a different layout.

#### Scenario: Opening an empty directory writes manifest.json
- **WHEN** a JSONL store opens a new directory configured with `JsonlLayout::PerStream`
- **THEN** the directory is initialized with `manifest.json` recording `format_version: 1` and `layout: "per_stream"`

#### Scenario: Reopening with a mismatched layout fails fast
- **WHEN** a directory previously initialized with `JsonlLayout::PerStream` is opened with `JsonlLayout::SingleLog`
- **THEN** opening fails with a typed `LayoutMismatch` error without modifying any file on disk

#### Scenario: Reopening a newer unsupported format version fails cleanly
- **WHEN** a directory contains a `manifest.json` with `format_version` greater than `1`
- **THEN** opening fails with a typed `UnsupportedFormatVersion` error without modifying any file on disk

### Requirement: Dual canonical on-disk layouts over one shared lazy index
The JSONL event store SHALL support both `JsonlLayout::SingleLog` (persisting all events in `<root>/events.jsonl`) and `JsonlLayout::PerStream` (persisting each stream's events in `<root>/streams/<SafeFileStem>.jsonl` with no separate redundant global index file on disk), and SHALL maintain a shared incremental in-memory byte-offset index so payloads are loaded lazily from disk only for requested read slices.

#### Scenario: SingleLog appends events into events.jsonl in global order
- **WHEN** events are appended across multiple streams to a `SingleLog` store
- **THEN** all events are persisted in `<root>/events.jsonl` in strictly ascending `GlobalPosition` order and `read_all` returns them in exact commit order

#### Scenario: PerStream isolates each stream into its own canonical JSONL file
- **WHEN** events are appended to stream `"session-1"` and stream `"session-2"` in a `PerStream` store
- **THEN** each stream is written only to its own `<root>/streams/<SafeFileStem>.jsonl` file in a single append operation, no separate global index file is created, and `read_all` returns all events across both streams in strictly ascending `GlobalPosition` order

#### Scenario: Lazy byte-offset reads preserve full payload fidelity
- **WHEN** a store indexes committed events and serves `read_stream` or `read_all` with a `BatchSize` limit
- **THEN** the store reads only the byte ranges of the matching records and returns freshly isolated `StoredEvent[Payload]` values

### Requirement: Atomic append, optimistic concurrency, and StreamType consistency
When `append` executes against a JSONL event store, the system SHALL check `ExpectedVersion` (`Any`, `NoStream`, `StreamExists`, `Exact(v)`), enforce immutable `StreamType` consistency per stream, serialize the entire batch into a single append buffer with `batch` framing when `events.length() > 1`, and persist all events atomically or persist zero events on failure.

#### Scenario: Optimistic concurrency mismatch rejects the entire batch atomically
- **WHEN** a stream is at version `2` and `append` supplies `ExpectedVersion::Exact(1)` with two new events
- **THEN** `append` writes zero bytes to disk and raises `EventStoreError::ConcurrencyConflict` carrying `stream_id`, `expected`, and `actual = Some(2)`

#### Scenario: Empty batch validates preconditions without creating absent streams
- **WHEN** `append` receives an empty event array on an absent stream with `ExpectedVersion::NoStream`
- **THEN** `append` succeeds with `next_expected_version = None`, `recorded_events = []`, and creates no stream file or event line

#### Scenario: Conflicting StreamType on an existing stream raises InvalidStream
- **WHEN** a stream already exists with `StreamType("session")` and `append` supplies `StreamType("ledger")`
- **THEN** `append` writes zero bytes and raises `EventStoreError::InvalidStream`

### Requirement: Global EventId uniqueness and idempotent append retry
The JSONL event store SHALL enforce global `EventId` uniqueness across all streams in both `SingleLog` and `PerStream` layouts, SHALL reject intra-batch duplicates and conflicting `EventId` reuse atomically with `EventStoreError::DuplicateEventId`, and SHALL treat a retry with the exact committed `EventId` sequence at the original pre-append `NoStream` or `Exact(v)` position as idempotent.

#### Scenario: Retrying a committed batch returns the original AppendResult without duplicating lines
- **WHEN** a caller appends `[e1, e2]` at `ExpectedVersion::NoStream` (or `Exact(v)`), appends a later batch `[e3]`, and then retries `[e1, e2]` at the original `NoStream` (or `Exact(v)`)
- **THEN** the retry writes zero bytes and returns the exact original `AppendResult` with original `StreamVersion` and `GlobalPosition` coordinates

#### Scenario: Reusing an EventId on another stream fails atomically
- **WHEN** a caller appends an event to stream B using an `EventId` already committed on stream A
- **THEN** the store writes zero bytes, leaves stream B unmodified, and raises `EventStoreError::DuplicateEventId`

### Requirement: Stream reads, global reads, and stream_version semantics
The JSONL event store SHALL implement `read_stream` (`Forward` and `Backward`, optional inclusive `from_version`, optional `BatchSize`), `read_all` (ascending `GlobalPosition`, optional exclusive `after_position`, optional `StreamType` filter, optional `BatchSize`), and `stream_version` identically across `SingleLog` and `PerStream`.

#### Scenario: Backward stream read respects inclusive from_version and batch size
- **WHEN** a stream contains versions `1..=5` and `read_stream` requests `ReadDirection::Backward`, `from_version = Some(4)`, and `batch_size = Some(2)`
- **THEN** it returns versions `[4, 3]` in descending order

#### Scenario: Global read with StreamType filter and after_position paginates without gaps or duplicates
- **WHEN** events from multiple typed and untyped streams are interleaved and `read_all` paginates with `StreamType("session")`, `BatchSize(2)`, and `after_position`
- **THEN** concatenating all pages yields every `"session"` event exactly once in ascending `GlobalPosition` order

### Requirement: Per-key atomic CheckpointStore and SnapshotStore persistence
The JSONL adapter SHALL implement `CheckpointStore` (storing `<root>/checkpoints/<SafeFileStem>.json`) and `SnapshotStore` (storing `<root>/snapshots/<SafeFileStem>.json`) using atomic write-and-replace semantics under lock, returning `None` for absent keys and surviving store reopens across both layouts.

#### Scenario: Checkpoint save replaces prior position atomically without affecting other projections
- **WHEN** projection `"proj-a"` saves `GlobalPosition(5)` and then `GlobalPosition(12)` while `"proj-b"` saves `GlobalPosition(3)` and the store is reopened
- **THEN** loading `"proj-a"` returns `Some(GlobalPosition(12))`, loading `"proj-b"` returns `Some(GlobalPosition(3))`, and an unknown projection returns `None`

#### Scenario: Snapshot save preserves JSON and binary payloads across reopen
- **WHEN** a `Snapshot` carrying `Payload::Json` is saved for `"session-42"`, later overwritten with a `Snapshot` carrying `Payload::Binary`, and the store is reopened
- **THEN** loading `"session-42"` returns the latest `Snapshot` with identical `StreamVersion`, `SchemaVersion`, `Payload`, and `Timestamp`

### Requirement: Store close lifecycle
When a caller closes a `JsonlStore`, the system SHALL wait for any in-flight operation holding the store gate to finish, SHALL mark the store closed idempotently, and SHALL reject any subsequent `EventStore`, `CheckpointStore`, or `SnapshotStore` operation with `EventStoreError::StorageError`.

#### Scenario: Operations after close fail with typed StorageError
- **WHEN** a caller closes a `JsonlStore` and then invokes `append`, `read_stream`, `checkpoint.load`, or `snapshot.save` on its store handles
- **THEN** `is_closed()` reports `true`, repeated `close()` calls succeed idempotently, and every store operation raises `EventStoreError::StorageError`
