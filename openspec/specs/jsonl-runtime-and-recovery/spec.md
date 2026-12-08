# jsonl-runtime-and-recovery Specification

## Purpose

Defines the cross-platform OS filesystem runtime (`native`, `wasm`, and Node.js `js`) with zero C stubs, two-tier in-process and cross-process locking, cross-process incremental tail synchronization, torn-tail crash recovery, and shared Phase 1 conformance, law, and acceptance test coverage.

## Requirements

### Requirement: Target-gated OS filesystem runtime without C stubs
The root `moonrockz/eventing-jsonl` package SHALL support `native`, `wasm`, and `js` (`supported_targets = "native+wasm+js"`) with zero C native-stubs, SHALL use `moonbitlang/async@0.22.11/fs` on `native` and `wasm` and a bundled `node:fs/promises` adapter on `js`, SHALL keep `pkgs/eventing-jsonl/core` strictly four-target (`wasm`, `wasm-gc`, `js`, `native`), and SHALL preserve zero external dependencies on `moonrockz/eventing`.

#### Scenario: Native and wasm targets use moonbitlang/async/fs without C stubs
- **WHEN** `moonrockz/eventing-jsonl` compiles and executes tests on `native` and `wasm`
- **THEN** all filesystem operations execute through `moonbitlang/async@0.22.11/fs` with no `.c` native stubs and pass without Docker or SQLite

#### Scenario: JavaScript target runs real disk persistence through the Node.js adapter
- **WHEN** `moonrockz/eventing-jsonl` compiles and executes tests on `js` under Node.js
- **THEN** `JsonlStore::open` persists and reloads events, checkpoints, and snapshots on the local filesystem via `node:fs/promises`

#### Scenario: Workspace wasm-gc target stays isolated cleanly
- **WHEN** the workspace builds and tests on `wasm-gc`
- **THEN** `moonrockz/eventing` and `pkgs/eventing-jsonl/core` compile and pass tests on `wasm-gc`, while the OS runtime root package is cleanly excluded by `supported_targets = "native+wasm+js"`

### Requirement: Two-tier in-process and cross-process locking
The OS filesystem runtime SHALL serialize concurrent async tasks within one process via an exclusive in-process gate and SHALL coordinate concurrent processes across a root directory using bounded `LockTimeout` waits: OS advisory `File::lock` (`Shared` for reads, `Exclusive` for writes) on a persistent never-unlinked `<root>/store.lock` file on `native` and `wasm`, and an atomic exclusive (`"wx"`) lease lockfile with PID liveness and `StaleLockTtl` reclaim on `js`.

#### Scenario: Native and wasm processes share OS advisory locking without stale locks
- **WHEN** two concurrent `native` or `wasm` processes (or concurrent store handles) append to the same root directory
- **THEN** writes serialize cleanly via OS `File::lock(Exclusive)` on `<root>/store.lock` without corrupting lines or assigning duplicate `GlobalPosition` values, and the lockfile is never unlinked

#### Scenario: Node.js processes serialize via atomic wx lockfile and reclaim stale leases
- **WHEN** a `js` process encounters an existing `"wx"` lockfile belonging to a dead PID or older than `StaleLockTtl`
- **THEN** the runtime reclaims the stale lockfile cleanly and completes its operation instead of deadlocking permanently

#### Scenario: Lock contention past LockTimeout raises typed lock failure
- **WHEN** an open or store operation cannot acquire the cross-process lock within the configured `LockTimeout`
- **THEN** opening raises `JsonlOpenError::LockTimeoutExceeded`, post-open operations raise `EventStoreError::StorageError`, and no store files are modified

### Requirement: Cross-process incremental tail synchronization
When an already-open `JsonlStore` acquires the lock for a read or write, the system SHALL compare each tracked log file's current byte size (and discover newly created stream files in `PerStream` mode) against its in-memory watermarks, SHALL incrementally tail only newly appended bytes when a file grew, and SHALL reload cleanly if a file was replaced or shrank.

#### Scenario: External process appends become immediately visible to an open handle
- **WHEN** handle A opens a store and reads stream `"session-1"`, handle B appends two new events to `"session-1"`, and handle A subsequently calls `read_stream` and `append`
- **THEN** handle A detects the external appends, observes the updated `StreamVersion` and `GlobalPosition`, and enforces optimistic concurrency against handle B's committed version

### Requirement: Uniform streaming torn-tail recovery and strict corruption protection
When the store encounters a torn trailing line or incomplete trailing batch at EOF, it SHALL honor `RecoveryPolicy` (`RepairTornTail` rewrites the valid prefix atomically via chunked temp-file streaming under an exclusive lock; `Strict` fails without modifying disk), and SHALL always raise `EventStoreError::StorageError` on mid-file corruption.

#### Scenario: RepairTornTail recovers a truncated final line and incomplete batch on reopen
- **WHEN** a log file has two valid committed events followed by truncated trailing bytes or an incomplete multi-event batch at EOF and is reopened with `RecoveryPolicy::RepairTornTail`
- **THEN** the store rewrites only the valid prefix atomically via temp-file sync and rename, preserves the first two committed events intact, and accepts subsequent appends with contiguous versions and positions

#### Scenario: Strict recovery policy refuses to modify a torn file
- **WHEN** a log file with a torn trailing line is opened with `RecoveryPolicy::Strict`
- **THEN** opening fails with `JsonlOpenError::CorruptLog` (and post-open reads fail with `EventStoreError::StorageError`) while the file bytes on disk remain unchanged

#### Scenario: Mid-file corruption always fails regardless of RecoveryPolicy
- **WHEN** a log file contains a corrupt line followed by subsequent valid event lines and is opened under either `RepairTornTail` or `Strict`
- **THEN** opening fails with `JsonlOpenError::CorruptLog` (and post-open reads fail with `EventStoreError::StorageError`) without truncating or discarding committed events

### Requirement: Shared Phase 1 conformance, property laws, and acceptance verification
The workspace test suites SHALL verify `moonrockz/eventing-jsonl` with four-target property laws (`tests/jsonl-laws/`), the shared Phase 1 `EventStore` Conformance Suite (`tests/jsonl-conformance/`) on all four targets in memory and on disk across `native`, `wasm`, and `js` for both layouts, and Gherkin acceptance tests (`tests/jsonl-acceptance/`).

#### Scenario: Shared Phase 1 conformance passes on both SingleLog and PerStream across all supported targets
- **WHEN** `mise run test` executes across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** `tests/jsonl-laws` and `InMemoryFileSystem` conformance pass on all four targets, OS disk conformance and Gherkin acceptance pass for both `SingleLog` and `PerStream` on `native`, `wasm`, and `js`, and every target leg executes non-zero tests
