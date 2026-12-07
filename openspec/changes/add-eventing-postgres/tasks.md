# Tasks

Owning Epic: `eventing-z3y`

## 1. Tracer bullet: module scaffolding, `+native+wasm` target isolation, `test:docker` script, and minimal PostgreSQL smoke path

Bead: `eventing-z3y.1`

- [x] 1.1 Create `pkgs/eventing-postgres/moon.mod` (importing `moonrockz/eventing`, `moonbitstack/moondb@0.3.3`, `moonbitstack/moonpostgres@0.7.3`, and `moonbitlang/async@0.22.11`), register `./pkgs/eventing-postgres` in `moon.work`, create four-target `pkgs/eventing-postgres/sql/moon.pkg` and `+native+wasm`-gated `pkgs/eventing-postgres/moon.pkg` (with explanatory target comments), and verify `mise run validate:packages` and `mise run validate:versions` pass.
- [x] 1.2 Add `scripts/test-docker.mbtx` and `.config/mise/tasks/test/docker` (discovering `// Needs a Docker Engine` packages, printing an explicit skip when Docker is unavailable locally, and failing when `EVENTING_REQUIRE_DOCKER=true`), add unit tests in `scripts/test-docker.mbtx`, update the `windows` CI job in `.github/workflows/ci.yml` to skip Docker-marked packages, and verify `mise run test:scripts` passes.
- [x] 1.3 Add a minimal native smoke test in `tests/postgres-conformance/` (`// Needs a Docker Engine`, `supported_targets = "native"`) connecting to `moonrockz/testcontainers-postgres@0.1.0` via `moonpostgres@0.7.3`, generate and stage `pkg.generated.mbti` files, and verify `mise run check` succeeds on `wasm`, `wasm-gc`, `js`, and `native` (proving `wasm-gc` stays isolated from `moonbitlang/async` and `moondb/apool`) and `mise run test:docker` passes against real PostgreSQL.

## 2. Pure configuration primitives, Marten-inspired DDL builder, JSONB `?` escaper, and four-target property laws

Bead: `eventing-z3y.2`

- [ ] 2.1 Implement validated immutable configuration types (`PgSchemaName`, `TablePrefix`, `PgChannelName`, `AdvisoryLockKey`, `PoolConfig`, `GapPolicy`, `PgStoreConfig`) and typed `PgConfigError` in `pkgs/eventing-postgres/sql/` with private fields, custom smart constructors, and doc comments; verify boundary unit tests cover valid and invalid inputs on both sides of every rule across all four targets.
- [ ] 2.2 Implement the pure Marten-inspired DDL generator (`streams`, `events`, `event_progression`, `snapshots`, payload CHECK constraints, indexes, and `append_events` routine), `escape_jsonb_operators` (`?`, `?|`, `?&` -> `??`, `??|`, `??&` preserving `$1`/`$2` positional placeholders, string literals, dollar-quoted blocks, and comments) plus the typed `PgQuery` fragment/parameter builder, and structured `SQLSTATE 23505` error classifier in `pkgs/eventing-postgres/sql/`; verify unit tests cover quoting, mixed JSONB-operator-and-parameter escaping (e.g., `UPDATE ... SET balance = $1 WHERE metadata ? $2`), `PgQuery` composition, and error classification on all four targets.
- [ ] 2.3 Create `tests/postgres-laws/` with four-target QuickCheck property laws (explicit seeds, case counts, and size limits) for configuration smart constructors, DDL identifier safety, JSONB `?` operator escaping with preserved positional bind placeholders, and `SQLSTATE` error normalization; refresh `pkg.generated.mbti` and verify `mise run check` passes with non-zero tests on `wasm`, `wasm-gc`, `js`, and `native`.

## 3. Idempotent schema bootstrap and durable `PgEventStore`

Bead: `eventing-z3y.3`

- [ ] 3.1 Implement `PgSchemaBootstrap::ensure_schema` (guarded by `pg_advisory_xact_lock`) and `PgEventStore` (`append`, `read_stream`, `read_all`, `stream_version`, and `archive_stream`) in `pkgs/eventing-postgres/` using the single-roundtrip `append_events` routine (with `PERFORM pg_current_xact_id()` before `BIGSERIAL` allocation, `INSERT ... ON CONFLICT DO NOTHING` + `SELECT ... FOR UPDATE` for both `ExpectedVersion::Any` and `ExpectedVersion::NoStream` stream creation, `ExpectedVersion` enforcement, `RETURNING seq_id, stream_version`, pre-flight duplicate `EventId` detection, and idempotent retry resolution), structured `SQLSTATE 23505` (`DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, `code == None`) race normalization with transaction/savepoint recovery (avoiding `25P02`, including `Any` retry) without message parsing, lossless JSONB / `'json_raw'` (`\u0000`) / binary payload and `EventMetadata` round-trips, and explicit `Clock` timestamps; verify `mise run lint` passes with zero warnings.
- [ ] 3.2 Add real-PostgreSQL integration tests covering idempotent repeated bootstrap, concurrent `NoStream`, `Exact(v)`, and `ExpectedVersion::Any` first-append races (proving both `Any` batches persist atomically with consecutive versions and zero `ConcurrencyConflict` errors), `EventId` idempotent retry and duplicate rejection, `Payload::Json` strings containing `\u0000` round-tripping losslessly via `'json_raw'`, JSONB `?` / `?|` / `?&` metadata queries, and stream archiving (`EventStoreError::InvalidStream` on append with readable history); refresh `pkg.generated.mbti` and verify `mise run check` and `mise run test:docker` pass.

## 4. PostgreSQL `CheckpointStore`, `SnapshotStore`, and full Phase 1 `EventStore` Conformance Suite

Bead: `eventing-z3y.4`

- [ ] 4.1 Implement `PgCheckpointStore` (atomic upsert against `event_progression`) and `PgSnapshotStore` (atomic upsert against `snapshots` enforcing the 3-way `payload_kind` `'jsonb' | 'json_raw' | 'binary'` CHECK invariant) implementing Phase 1's async `CheckpointStore` and `SnapshotStore` traits with doc comments; verify unit and integration tests cover absent keys, overwrite upserts, cross-key isolation, and `Payload::Json` snapshots containing `\u0000`.
- [ ] 4.2 Wire `PgEventStore`, `PgCheckpointStore`, and `PgSnapshotStore` into the shared Phase 1 `tests/event-store-conformance/` harness inside `tests/postgres-conformance/` using `moonrockz/testcontainers-postgres@0.1.0` with per-case `PgSchemaName` isolation and Ryuk cleanup; refresh `pkg.generated.mbti` and verify all seven conformance domains pass via `mise run test:docker` and `mise run check`.

## 5. Inline transactional projection hooks (`PgInlineProjection`) and typed `PgTx` handle

Bead: `eventing-z3y.5`

- [ ] 5.1 Implement typed `PgTx` (accepting `$1`/`$2` parameterized SQL via `escape_jsonb_operators` or typed `PgQuery` values and exposing `save_checkpoint`), open async `PgInlineProjection` trait, `store.with_inline_projection(...)`, and `store.with_transaction(...)` (using `SAVEPOINT` recovery for `append_in_tx` and full `ROLLBACK` recovery for store-owned inline transactions on `SQLSTATE 23505`) in `pkgs/eventing-postgres/`, executing registered inline projections in registration order inside the `append` transaction, deferring `pg_notify` until inline hooks succeed, rolling back atomically on failure, and skipping inline hooks on idempotent retry or empty batches; verify `mise run lint` passes.
- [ ] 5.2 Add Gherkin acceptance scenarios in `tests/postgres-acceptance/` (`// Needs a Docker Engine`, `supported_targets = "native"`, `moonrockz/moonspec`) verifying single-transaction commit visibility, deterministic multi-projection ordering, full rollback of events and earlier read-model writes on failure, concurrent first-append races (`NoStream` and `Any`) with inline projections enabled and inside `with_transaction` without `SQLSTATE 25P02` errors, skip-on-idempotent-retry, mixed `$1`/`$2` bind parameters with JSONB `?` operators executed through `PgTx`, and atomic catch-up read-model + checkpoint writes via `PgTx`; refresh `pkg.generated.mbti` and verify `mise run check` and `mise run test:docker` pass.

## 6. Dedicated-connection `LISTEN`/`NOTIFY` listener and sequence-gap-aware catch-up watermark

Bead: `eventing-z3y.6`

- [ ] 6.1 Implement the pure four-target `SequenceGapTracker` state machine in `pkgs/eventing-postgres/sql/` (contiguous prefix delivery, `PendingGap` tracking with `observed_at` from injected `Clock` and `observed_xmax`, gap fill ordering, strict retention while `xmin < observed_xmax` with `WaitingForActiveWriters` stall warning after `stall_warning_threshold`, and permanent gap advancement only once `xmin >= observed_xmax` proves transaction completion) and add QuickCheck property laws in `tests/postgres-laws/` including delayed commits exceeding `stall_warning_threshold`; verify `mise run check` passes across all four targets.
- [ ] 6.2 Implement `PgNotificationListener` (`EventNotification`, `NotificationPollResult`, dedicated private `PgConn` never multiplexed with `apool`, `LISTEN` handshake, compact JSON notification parsing, and `moonbitlang/async` timeout/cancellation clean shutdown) and `GapAwareCatchUp` (combining `read_all`, `pg_current_snapshot()`, `SequenceGapTracker`, and `CheckpointStore`) in `pkgs/eventing-postgres/`; verify `mise run lint` passes.
- [ ] 6.3 Add real-PostgreSQL Gherkin acceptance scenarios in `tests/postgres-acceptance/` proving zero dropped `'A'` frames during concurrent query-pool traffic, no notification on rolled-back appends, clean `TimedOut` and `Closed` shutdown, delayed concurrent `BIGSERIAL` commits exceeding `stall_warning_threshold` delivered in strict order without skipping, and permanent rolled-back gap recovery once `pg_snapshot_xmin >= observed_xmax`; refresh `pkg.generated.mbti` and verify `mise run test:docker` and `mise run check` pass.

## 7. Dedicated-session advisory lock leader coordination, package docs, and CI `test-docker` `ci-ok` gate

Bead: `eventing-z3y.7`

- [ ] 7.1 Implement `PgLeaderCoordinator` and typestate `PgLeaderLease` (`LeaseAcquisition`, dedicated session `PgConn` executing `pg_try_advisory_lock`, `verify_held`, and `pg_advisory_unlock` + close) in `pkgs/eventing-postgres/`, and add real-PostgreSQL acceptance scenarios in `tests/postgres-acceptance/` verifying single-leader exclusivity, clean release handoff, and automatic failover after leader session disconnect; verify `mise run test:docker` passes.
- [ ] 7.2 Add runnable `mbt check` examples in `pkgs/eventing-postgres/sql/README.mbt.md` and `pkgs/eventing-postgres/README.mbt.md`, wire the `test-docker` job (`EVENTING_REQUIRE_DOCKER=true`, running `mise run test:docker`) into `.github/workflows/ci.yml` and add `test-docker` to `needs` of `ci-ok`, refresh all `pkg.generated.mbti` files, and verify full Strict checks (`mise run check`, `mise run test:scripts`, and `mise run test:docker`) pass with non-zero tests on every target.

## Workflow follow-up

- Run read-only code review (`.agents/skills/code-review/SKILL.md`) before opening each implementation pull request.
- Archive `add-eventing-postgres` via `openspec-archive-change` in the pull request that lands Task Group 7.
- Close each child story bead with its merged PR number and merge SHA, close epic `eventing-z3y` once all child stories are closed, and run `bd dolt pull && bd dolt push`.
