# postgres-conformance-testing Specification

## Purpose

Defines the real-PostgreSQL conformance, acceptance, and property-law testing contract for `moonrockz/eventing-postgres`, including native-gated `testcontainers-postgres` execution, `mise run test:docker`, and CI `ci-ok` enforcement.

## Requirements

### Requirement: Full Phase 1 EventStore Conformance Suite against real PostgreSQL
The workspace SHALL execute the complete Phase 1 `EventStore` Conformance Suite (`tests/event-store-conformance/`) against `PgEventStore`, `PgCheckpointStore`, and `PgSnapshotStore` backed by a real PostgreSQL container started via `moonrockz/testcontainers@0.1.0` and `moonrockz/testcontainers-postgres@0.1.0` with automatic Ryuk cleanup.

#### Scenario: PostgreSQL passes every Phase 1 conformance check
- **WHEN** `tests/postgres-conformance/` executes against a real PostgreSQL container
- **THEN** all seven Phase 1 conformance areas (optimistic concurrency, stream ordering and pagination, idempotent append retry and duplicate rejection, `read_all` ordering and `StreamType` filtering, read-time upcasting, checkpoint resumption, and snapshot reload equivalence) pass with non-zero executed tests

### Requirement: PostgreSQL-specific acceptance and four-target law suites
The workspace SHALL provide four-target property-based laws in `tests/postgres-laws/` (covering configuration parsers, DDL builders, JSONB operator escaping, `SQLSTATE 23505` normalization, and sequence-gap tracking without Docker) and native Docker acceptance suites in `tests/postgres-acceptance/` verifying inline projections, `LISTEN`/`NOTIFY`, sequence gaps, archiving, and advisory locks against real PostgreSQL.

#### Scenario: Pure PostgreSQL laws run on all four targets without Docker
- **WHEN** `mise run test` executes across `wasm`, `wasm-gc`, `js`, and `native` without a Docker Engine
- **THEN** `tests/postgres-laws/` compiles and passes with non-zero executed tests on every target

#### Scenario: Docker acceptance suite verifies Postgres-specific behaviors end to end
- **WHEN** `mise run test:docker` executes `tests/postgres-acceptance/` against a real PostgreSQL container
- **THEN** Gherkin scenarios verify inline projection atomicity and rollback, dedicated-connection `LISTEN`/`NOTIFY` delivery and clean shutdown, concurrent sequence-gap catch-up, stream archiving, JSONB `?` queries, and advisory lock leader failover

### Requirement: Native target gate and explicit Docker availability handling
Every package starting real PostgreSQL containers SHALL declare `// Needs a Docker Engine` and `supported_targets = "native"` in its `moon.pkg`; when Docker is unavailable locally, the suite SHALL print an explicit skip notice rather than passing silently, and when `EVENTING_REQUIRE_DOCKER=true` is set, the suite SHALL fail with a non-zero exit code.

#### Scenario: Default workspace test run skips Docker-marked packages
- **WHEN** `mise run test` runs across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** packages marked `// Needs a Docker Engine` are skipped by `mise run test` and do not pull container dependencies into non-native targets

#### Scenario: Missing Docker Engine skips explicitly locally and fails in CI mode
- **WHEN** `mise run test:docker` runs on a machine without an accessible Docker Engine
- **THEN** it prints an explicit skip notice when `EVENTING_REQUIRE_DOCKER` is unset or false, and exits with a non-zero failure code when `EVENTING_REQUIRE_DOCKER=true`

### Requirement: Dedicated test:docker task script and CI ci-ok gate
The workspace SHALL provide a cross-platform MoonBit task script (`scripts/test-docker.mbtx` exposed as `.config/mise/tasks/test/docker`) covered by `mise run test:scripts`, and SHALL run a `test-docker` job with `EVENTING_REQUIRE_DOCKER=true` in `.github/workflows/ci.yml` listed in `needs` of `ci-ok`.

#### Scenario: CI blocks merge when real PostgreSQL tests fail
- **WHEN** a pull request runs GitHub Actions CI
- **THEN** the `test-docker` job executes `mise run test:docker` with `EVENTING_REQUIRE_DOCKER=true` against real PostgreSQL, and `ci-ok` passes only if `test-docker` and all other required jobs succeed
