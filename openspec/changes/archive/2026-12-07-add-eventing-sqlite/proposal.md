# Proposal

## Why

Phase 1 (`add-eventing-core`) provides pure Event Sourcing primitives and an in-memory store, but applications that run locally, in CLI tools, at the edge, or in single-node services need durable persistence that survives process restarts without operating an external database server. Adding an embedded SQLite adapter gives MoonBit developers durable `EventStore`, `CheckpointStore`, and `SnapshotStore` persistence over the exact Phase 1 contracts while preserving zero external dependencies on the pure `moonrockz/eventing` core.

For example, a single-node service running a `BankAccount` `DeciderRunner` can persist `"account-42"` events to a local WAL-mode SQLite file on `native` (or an in-memory SQLite database on `native` and `js`), update an inline SQLite read-model table inside the same write transaction as `append`, restart cleanly from disk, and pass the identical Phase 1 `EventStore` Conformance Suite without changing any domain code.

## What Changes

Introduce Phase 2 (`moonrockz/eventing-sqlite`) as a separate opt-in workspace module under `pkgs/eventing-sqlite/` across three cohesive capabilities:

- **Typed SQLite connection lifecycle and `STRICT` schema:** Add validated configuration types (`SqliteFilePath`, `FileJournalMode`, `SqliteStorage`, `BusyTimeout`, `SqliteConfig`), target-split database opening (`native` file-backed WAL and `:memory:`, `js` `:memory:`-only by default via `@sqlite.org/sqlite-wasm`), connection pragma setup (`PRAGMA journal_mode=WAL` on file-backed native databases, `PRAGMA foreign_keys=ON`, `PRAGMA busy_timeout`), and idempotent `STRICT` table DDL (`eventing_events`, `eventing_checkpoints`, `eventing_snapshots`) using `INTEGER PRIMARY KEY AUTOINCREMENT` for monotonic `GlobalPosition` and composite `UNIQUE (stream_id, stream_version)` for optimistic concurrency.
- **Dialect-native SQLite `EventStore`, `CheckpointStore`, and `SnapshotStore`:** Implement the Phase 1 async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits over `moonbitstack/moondb@0.3.3` and `moonbitstack/moonsqlite@0.4.3` using explicit `BEGIN IMMEDIATE` transactions (never relying on `Driver::begin`), deterministic `SQLITE_CONSTRAINT_UNIQUE` (`code 2067`) normalization to `EventStoreError::ConcurrencyConflict` and `EventStoreError::DuplicateEventId`, idempotent `EventId` retry handling, full `Payload` (`Json` and `Binary` with `ContentType`) and `EventMetadata` round-trips, and durable reopen recovery.
- **Transactional inline projection hooks:** Add an open `SqliteInlineProjection` hook mechanism and scoped `SqliteTransaction` handle so callers can update SQLite read-model tables inside the exact same `BEGIN IMMEDIATE` transaction as `SqliteEventStore::append`, rolling back both events and projection writes atomically on any failure.
- **Conformance suite and CI integration:** Wire `SqliteEventStore`, `SqliteCheckpointStore`, and `SqliteSnapshotStore` into the shared Phase 1 `EventStore` Conformance Suite (`:memory:` on `native` and `js`, file-backed WAL on `native`), add SQLite-specific Gherkin acceptance tests, and configure CI to fetch and cache `@sqlite.org/sqlite-wasm` with `MOONSQLITE_ENGINE` for the `js` test leg.

### Out of Scope

The following items are explicitly excluded from Phase 2 and deferred to later changes:

- `moonrockz/eventing-postgres` (Phase 3, PostgreSQL store over `moondb@0.3.3` and `moonpostgres@0.7.3`, verified with `moonrockz/testcontainers-postgres`).
- Document DB, LINQ query layers, or ORM abstractions over SQLite.
- `moonrockz/moon-lander-eventing` bridges for `mediator`, `actors`, and `hosting` (Phase 4, developed in `moonrockz/moon-lander`).
- Custom browser/Node VFS mounts (such as OPFS) for file-backed SQLite on `js`; `js` uses `:memory:` storage by default.

## Capabilities

### New Capabilities

- `sqlite-connection-schema`: Typed SQLite storage configuration, target-gated `native` and `js` database opening, pragma initialization, `STRICT` schema bootstrap, and workspace target isolation.
- `sqlite-event-store`: Durable SQLite `EventStore`, `CheckpointStore`, and `SnapshotStore` implementations satisfying the Phase 1 contracts, `BEGIN IMMEDIATE` optimistic concurrency, `code 2067` error normalization, idempotent retry semantics, and shared conformance suite execution.
- `sqlite-inline-projections`: Transactional inline projection hooks running inside the same `BEGIN IMMEDIATE` transaction as `append`, with atomic commit and rollback semantics.

### Modified Capabilities

<!-- None. Phase 1 contracts in moonrockz/eventing remain unchanged. -->

## Tracking

- **Owning Epic:** `eventing-2sd`
- **Stories:** `eventing-2sd.1` through `eventing-2sd.5` (linked per task group in [tasks.md](tasks.md))

## Impact

- **Affected modules:**
  - `moonrockz/eventing-sqlite` (`pkgs/eventing-sqlite/`, new module): Opt-in SQLite adapter module depending on `moonrockz/eventing`, `moonbitstack/moondb@0.3.3`, and `moonbitstack/moonsqlite@0.4.3`, restricted via `supported_targets = "+native+js"` so the workspace `wasm` and `wasm-gc` targets remain strictly isolated from `moonbitlang/async@0.22.11`.
  - `moonrockz/eventing-tests` (`tests/`): Adds `tests/sqlite-conformance/` and `tests/sqlite-acceptance/` packages restricted to `supported_targets = "+native+js"` that reuse the shared Phase 1 `EventStore` Conformance Suite.
  - Workspace configuration and scripts: Adds `./pkgs/eventing-sqlite` to `moon.work`, registers `moonrockz/eventing-sqlite` in `scripts/publish.mbtx` and `scripts/release.mbtx`, and configures `@sqlite.org/sqlite-wasm` caching and `MOONSQLITE_ENGINE` in `.github/workflows/ci.yml` for the `js` test leg.
- **Zero-dependency guarantee preserved:** `moonrockz/eventing` (`pkgs/eventing/`) is completely unchanged. **Zero external dependencies on `moonrockz/eventing` is preserved**, and `pkgs/eventing/` continues to compile and test on `wasm`, `wasm-gc`, `js`, and `native` with MoonBit core only.
