# Proposal

## Why

Phase 1 (`add-eventing-core`) defines the pure functional Event Sourcing core and `InMemoryEventStore`, but production systems require a durable, multi-process, ACID-compliant event store with real concurrency control, transactional read-model updates, and cross-node projection coordination. MoonBit developers who deploy services against PostgreSQL need an opt-in, Marten-inspired PostgreSQL backend (`moonrockz/eventing-postgres`) that implements the exact Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts without adding any external or native dependencies to the four-target core library (`moonrockz/eventing`).

For example, the `BankAccount` `Decider` defined in `moonrockz/eventing` can run unit specifications on `wasm`, `wasm-gc`, `js`, and `native` against `InMemoryEventStore`, and then run unchanged in production against PostgreSQL with single-roundtrip atomic appends, inline transactional balance updates, and multi-node catch-up projections coordinated via dedicated-connection `LISTEN`/`NOTIFY` and PostgreSQL advisory locks.

## What Changes

Introduce Phase 3 of `moonrockz/eventing` as the opt-in module `moonrockz/eventing-postgres` (`pkgs/eventing-postgres/`) across five cohesive capabilities:

- **PostgreSQL schema, configuration, and target isolation:** Add validated configuration domain types (`PgStoreConfig`, `PgSchemaName`, `TablePrefix`, `PgChannelName`, `AdvisoryLockKey`, `PoolConfig`), pure four-target Marten-inspired schema DDL generation (`streams`, `events`, `event_progression`, `snapshots`, and an atomic append routine), JSONB `?` / `?|` / `?&` operator escaping (`??` / `??|` / `??&` for `moonpostgres`), and explicit `supported_targets = "+native+wasm"` driver isolation so the workspace `wasm-gc` target never imports `moonbitlang/async@0.22.11` or `moondb/apool`.
- **PostgreSQL EventStore, CheckpointStore, and SnapshotStore:** Implement the Phase 1 async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits over `moonbitstack/moondb@0.3.3` and `moonbitstack/moonpostgres@0.7.3` with single-roundtrip atomic append (`ExpectedVersion` enforcement and `RETURNING` assigned `seq_id` and `stream_version`), `EventId` idempotent retry and duplicate rejection, structured normalization of PostgreSQL `SQLSTATE 23505` (`DbError::Server` with `kind == Integrity`, `sqlstate == Some("23505")`, `code == None`) into `EventStoreError::ConcurrencyConflict` or `EventStoreError::DuplicateEventId`, lossless JSONB and binary payload storage, and stream archiving.
- **Inline transactional projections:** Add typed `PgInlineProjection` hooks and a transaction handle (`PgTx`) that execute read-model updates inside the exact same PostgreSQL transaction as `append`, rolling back both events and read-model writes on failure and skipping re-execution on idempotent retries.
- **Async projection notification and coordination:** Add a dedicated-connection `LISTEN`/`NOTIFY` listener (`PgNotificationListener` never multiplexed with query connections and wrapped in cancellation/timeout for clean shutdown), sequence-gap-aware catch-up watermark tracking (`PgHighWaterMark` and `GapAwareCatchUp`) for concurrent `BIGSERIAL` writers, and dedicated-session PostgreSQL advisory lock leader coordination (`PgLeaderCoordinator` and `PgLeaderLease` via `pg_try_advisory_lock`) for multi-node async projection daemons.
- **Real PostgreSQL conformance testing and CI automation:** Add native-gated Docker/testcontainers suites (`moonrockz/testcontainers@0.1.0` and `moonrockz/testcontainers-postgres@0.1.0`) executing the full Phase 1 `EventStore` Conformance Suite and PostgreSQL-specific acceptance suites against real PostgreSQL, a cross-platform `mise run test:docker` `.mbtx` task script honoring `EVENTING_REQUIRE_DOCKER=true`, and a `test-docker` CI job wired into `ci-ok`.

### Out of Scope

The following items are explicitly excluded from Phase 3 and deferred to other changes or repositories:

- Marten-style Document DB storage, document sessions, and LINQ-style document querying.
- `moonrockz/eventing-sqlite` (Phase 2 embedded SQLite adapter).
- `moonrockz/moon-lander-eventing` (Phase 4 actor, mediator, and hosting integration in `moonrockz/moon-lander`).
- Any breaking changes or new external dependencies on `moonrockz/eventing` (`pkgs/eventing/`).

## Capabilities

### New Capabilities

- `postgres-schema-and-config`: Validated PostgreSQL adapter configuration primitives, pure Marten-inspired schema DDL generation and idempotent bootstrap, JSONB `?` / `?|` / `?&` operator escaping, and `+native+wasm` driver target isolation.
- `postgres-event-store`: Durable PostgreSQL implementations of the Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` async traits with single-roundtrip atomic append, `ExpectedVersion` optimistic concurrency, `EventId` idempotency, structured `SQLSTATE 23505` error normalization, and stream archiving.
- `postgres-inline-projections`: Transactional inline projection hooks (`PgInlineProjection`) and typed transaction handle (`PgTx`) executing atomically inside the `append` PostgreSQL transaction.
- `postgres-async-coordination`: Dedicated-connection `LISTEN`/`NOTIFY` listener with clean cancellation/timeout shutdown, sequence-gap-aware catch-up watermark tracking, and dedicated-session PostgreSQL advisory lock leader coordination (`pg_try_advisory_lock`).
- `postgres-conformance-testing`: Native-gated Docker/testcontainers integration and acceptance suites running the full Phase 1 `EventStore` Conformance Suite against real PostgreSQL, `mise run test:docker` automation, and CI `test-docker` integration into `ci-ok`.

### Modified Capabilities

<!-- None. This change implements the Phase 1 storage contracts without altering Phase 1 requirements. -->

## Tracking

- **Owning Epic:** `eventing-z3y`
- **Stories:** `eventing-z3y.1` through `eventing-z3y.7` (linked per task group in [tasks.md](tasks.md))

## Impact

- **Affected modules:**
  - `moonrockz/eventing-postgres` (`pkgs/eventing-postgres/`, new workspace member in `moon.work`): Adds the opt-in PostgreSQL adapter depending on `moonrockz/eventing`, `moonbitstack/moondb@0.3.3`, `moonbitstack/moonpostgres@0.7.3`, and `moonbitlang/async@0.22.11`. Pure SQL, schema DDL, config, error-mapping, and gap-tracking subpackages stay four-target (`wasm`, `wasm-gc`, `js`, `native`); driver, pool, listener, and advisory-lock packages declare `supported_targets = "+native+wasm"` so `wasm-gc` remains strictly isolated from `moonbitlang/async@0.22.11` and `moondb/apool`.
  - `moonrockz/eventing-tests` (`tests/`): Adds four-target property-based laws (`tests/postgres-laws/`) and native-gated Docker test packages (`tests/postgres-conformance/` and `tests/postgres-acceptance/`) importing `moonrockz/eventing-postgres`, `moonrockz/testcontainers@0.1.0`, and `moonrockz/testcontainers-postgres@0.1.0`, marked with `// Needs a Docker Engine` and `supported_targets = "native"`.
  - Workspace automation and CI (`moon.work`, `scripts/test-docker.mbtx`, `.config/mise/tasks/test/docker`, `.github/workflows/ci.yml`): Registers `pkgs/eventing-postgres` in `moon.work`, adds `mise run test:docker` with script tests, and wires `test-docker` (`EVENTING_REQUIRE_DOCKER=true`) into `ci-ok`.
- **Preserved zero-dependency core:**
  - `moonrockz/eventing` (`pkgs/eventing/`): **Unchanged. Zero external dependencies on `moonrockz/eventing` is preserved.** `pkgs/eventing/moon.mod` continues to depend on MoonBit core only and compiles and tests on `wasm`, `wasm-gc`, `js`, and `native`.
