# Tasks

Owning Epic: `eventing-2sd`

## 1. Tracer bullet: module scaffold, `+native+js` target isolation, target-split open, and CI JS setup

Bead: `eventing-2sd.1`

- [x] 1.1 Create `pkgs/eventing-sqlite/` (`moon.mod` with `preferred_target = "native"` and imports for `moonrockz/eventing@0.0.0`, `moonbitstack/moondb@0.3.3`, and `moonbitstack/moonsqlite@0.4.3`; `moon.pkg` with `supported_targets = "+native+js"`, target options for `open_native.mbt` and `open_js.mbt`, and no global `-Werror` in `cc-flags`), add `./pkgs/eventing-sqlite` to `moon.work`, register `moonrockz/eventing-sqlite` in `scripts/publish.mbtx` and `scripts/release.mbtx`, and verify `mise run validate:packages`, `mise run validate:versions`, and `mise run test:scripts` pass while `pkgs/eventing/moon.mod` keeps zero external dependencies.
- [x] 1.2 Implement a thin end-to-end tracer slice (`SqliteConfig::in_memory`, target-split `open_native.mbt` / `open_js.mbt` avoiding `unused_async` on `native`, `PRAGMA foreign_keys=ON` and `PRAGMA busy_timeout`, minimal `eventing_events` `STRICT` table, and smoke `append` + `read_stream` via `BEGIN IMMEDIATE`), generate and stage `pkgs/eventing-sqlite/pkg.generated.mbti`, and verify smoke tests pass on `native` and `js` while `wasm` and `wasm-gc` stay isolated via `mise run check`.
- [x] 1.3 Configure `.github/workflows/ci.yml` (`js` test job) to install and cache pinned `@sqlite.org/sqlite-wasm` and export `MOONSQLITE_ENGINE`, document local `MOONSQLITE_ENGINE` setup in `pkgs/eventing-sqlite/README.mbt.md`, and verify `mise run lint` and `mise run test -- js` execute non-zero SQLite tests on `js`.

## 2. Typed SQLite configuration, pragma initialization, `STRICT` schema bootstrap, and close lifecycle

Bead: `eventing-2sd.2`

- [ ] 2.1 Implement `SqliteFilePath`, `FileJournalMode`, `SqliteStorage`, `BusyTimeout`, `SqliteConfig`, `SqliteConfigError`, and `SqliteOpenError` with private fields, smart constructors, and doc comments; verify boundary unit tests cover valid paths, empty/whitespace/control/reserved `":memory:"` rejections, busy-timeout bounds, and unrepresentable in-memory WAL configurations on `native` and `js`.
- [ ] 2.2 Implement full connection pragma initialization (`PRAGMA foreign_keys=ON`, `PRAGMA busy_timeout`, file-backed `PRAGMA journal_mode=WAL` or `DELETE` on `native`), idempotent `STRICT` schema DDL for `eventing_events` (with category index), `eventing_checkpoints`, and `eventing_snapshots` guarded by `PRAGMA user_version = 1`, `js` rejection of `SqliteStorage::File` with `SqliteOpenError::UnsupportedTargetStorage`, and idempotent `SqliteDatabase::close()`; verify unit tests cover active pragma values, idempotent reopen on `native`, unsupported newer `user_version` rejection, `js` file-path rejection, and post-close `EventStoreError::StorageError`.
- [ ] 2.3 Refresh `pkgs/eventing-sqlite/pkg.generated.mbti` and verify `mise run check` passes with zero warnings across all targets.

## 3. Durable `SqliteEventStore`: `BEGIN IMMEDIATE` appends, `code 2067` normalization, idempotent retry, and reads

Bead: `eventing-2sd.3`

- [ ] 3.1 Implement `SqliteDatabase`'s shared FIFO exclusive async connection gate (guarding all store wrappers, database SQL helpers, and `close()`) and internal `with_immediate_transaction` (`BEGIN IMMEDIATE`, `COMMIT`, and rollback only when `BEGIN IMMEDIATE` succeeded, never calling `Driver::begin`), boundary row DTO codecs for `Payload::Json`, `Payload::Binary(Bytes, content_type~)`, and immutable `EventMetadata`, and pure in-batch duplicate `EventId` prechecks; verify unit tests cover exclusive serialization, lossless JSON/binary/metadata round-trips, and corrupt-row `EventStoreError::StorageError` handling on `native` and `js`.
- [ ] 3.2 Implement `EventStore::append` enforcing `ExpectedVersion` (`Any`, `NoStream`, `StreamExists`, `Exact`), exact-prefix `EventId` idempotent retry returning original `AppendResult`, empty-batch precondition checks, `RETURNING global_position`, and structured `DbError::Server` (`kind == Integrity`, `code == Some(2067)`, `sqlstate == None`) normalization into `ConcurrencyConflict` and `DuplicateEventId` without error-message parsing; verify unit tests cover conflict rollback, duplicate rejection, idempotent retry, and monotonic `GlobalPosition` on `native` and `js`.
- [ ] 3.3 Implement `EventStore::read_stream` (`Forward`/`Backward`, `from_version`, `BatchSize`), `EventStore::read_all` (`after_position`, `StreamType` filter, `BatchSize`), and `EventStore::stream_version`; verify unit tests cover pagination, ordering, category filtering, and file-backed WAL close-and-reopen persistence on `native`, update `pkgs/eventing-sqlite/pkg.generated.mbti`, and verify `mise run check` passes.

## 4. Durable `SqliteCheckpointStore`, `SqliteSnapshotStore`, and transactional inline projection hooks

Bead: `eventing-2sd.4`

- [ ] 4.1 Implement `SqliteCheckpointStore` and `SqliteSnapshotStore` over the `STRICT` `eventing_checkpoints` and `eventing_snapshots` tables with `BEGIN IMMEDIATE` upsert semantics and injected `Clock` timestamps; verify unit tests cover absent-key `None`, overwrite upsert, JSON and binary snapshot fidelity, and file-backed WAL reopen durability on `native` and `js`.
- [ ] 4.2 Implement scoped `SqliteTransaction` (operating directly on the already-owned transaction connection, parameterized `execute`, `query`, and `query_one` with no transaction-control lifecycle methods and post-transaction invalidation), open `SqliteInlineProjection` trait with `SqliteInlineProjection::from_fn`, gate-serialized `SqliteDatabase` SQL helpers for caller projection tables, and ordered hook execution inside `SqliteEventStore::append`'s `BEGIN IMMEDIATE` transaction (skipped on empty batches, conflicts, and idempotent retries, with atomic rollback on any hook failure); verify unit tests cover multi-hook ordering, atomic commit, rollback of events and prior hook writes on failure, escaped-handle invalidation, non-re-execution on idempotent retry, and a same-database concurrent async regression test (append yielding in an inline hook alongside concurrent append, `read_stream`, and `CheckpointStore::save` on the same `SqliteDatabase`) on `native` and `js`.
- [ ] 4.3 Add runnable `mbt check` examples in `pkgs/eventing-sqlite/README.mbt.md` showing `DeciderRunner` over `SqliteEventStore` with inline projections, checkpoints, and snapshots, refresh `pkgs/eventing-sqlite/pkg.generated.mbti`, and verify `mise run check` passes.

## 5. Shared Phase 1 `EventStore` Conformance Suite wiring and SQLite Gherkin acceptance suite

Bead: `eventing-2sd.5`

- [ ] 5.1 Create `tests/sqlite-conformance/` (`supported_targets = "+native+js"`) wiring `SqliteEventStore`, `SqliteCheckpointStore`, and `SqliteSnapshotStore` into Phase 1's shared `tests/event-store-conformance/` (`ConformanceHarness` / `run_all_conformance_checks`) for `:memory:` on `native` and `js`, plus file-backed WAL (using isolated temporary directories) on `native`; verify every conformance check passes on both `native` and `js` with non-zero executed tests.
- [ ] 5.2 Create `tests/sqlite-acceptance/` (`supported_targets = "+native+js"`) with Gherkin scenarios (`moonrockz/moonspec` and `moonrockz/expect`) covering file-backed WAL durability across close and reopen (`native`), inline projection atomicity and rollback, idempotent retry hook skipping, same-database concurrent async call serialization (yielding projection hook + concurrent append/read/checkpoint save), pragma verification, unsupported schema version rejection, `code 2067` normalization, and `js` file-path rejection; verify all scenarios pass on `native` and `js`.
- [ ] 5.3 Run full Strict verification (`mise run check` across `wasm`, `wasm-gc`, `js`, and `native`, plus `mise run test:scripts`) confirming zero external dependencies on `moonrockz/eventing`, clean `wasm`/`wasm-gc` isolation, and non-zero executed tests on every target.

## Workflow follow-up

- Run read-only code review (`.agents/skills/code-review/SKILL.md`) before opening each implementation pull request.
- Archive `add-eventing-sqlite` via `openspec-archive-change` in the pull request that lands Task Group 5.
- Close each child story bead with its merged PR number and merge SHA, close epic `eventing-2sd` once all child stories are closed, and run `bd dolt pull && bd dolt push`.
