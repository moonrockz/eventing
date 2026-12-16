# Test catalog and commands

This catalog tracks every test suite in `moonrockz/eventing`, its target matrix, and the exact
commands to run it. Update this file and `tests/README.md` whenever a new suite is added.

## Core commands

| Goal | Command |
| --- | --- |
| Full `Strict` local gate | `mise run check` |
| Task script tests (all or one) | `mise run test:scripts` / `mise run test:scripts -- versions.mbtx` |
| Workspace tests (all four targets) | `mise run test` |
| Workspace tests (one target) | `mise run test -- wasm` (or `wasm-gc`, `js`, `native`) |
| Docker/testcontainers tests (real PostgreSQL) | `mise run test:docker` (set `EVENTING_REQUIRE_DOCKER=true` in CI) |
| Real Chromium Playwright IndexedDB browser tests | `mise run test:indexeddb:browser` |
| TypeScript SDK build, lint, test, and tarball check | `mise run build:ts && mise run lint:ts && mise run test:ts && mise run pack:ts` |
| Single package check + test | `mise exec -- moon check <path> --deny-warn --target all && mise exec -- moon test <path> --target <target>` |
| Lint (YAML, fmt, check, `.mbti`) | `mise run lint` |
| Validate (packages, versions, OpenSpec, contracts) | `mise run validate` |
| Build all four targets | `mise run build` |
| Format MoonBit + scripts | `mise run format` |

## Current suites (`0.0.0` scaffold)

| Suite / Path | Scope | Targets | Notes |
| --- | --- | --- | --- |
| `pkgs/eventing` | Pure core module unit tests + `README.mbt.md` doc checks | `wasm`, `wasm-gc`, `js`, `native` | Zero external dependencies |
| `pkgs/eventing-sqlite` | Embedded SQLite adapter unit tests + `README.mbt.md` doc checks (`moondb` + `moonsqlite`) | `native`, `js` (`+native+js`) | Isolated from `wasm` and `wasm-gc`; `js` uses `MOONSQLITE_ENGINE` |
| `pkgs/eventing-postgres/sql` | Pure PostgreSQL SQL, config, and sequence-gap subpackage unit tests + `README.mbt.md` doc checks | `wasm`, `wasm-gc`, `js`, `native` | Imports `moonrockz/eventing` only |
| `pkgs/eventing-postgres` | PostgreSQL adapter driver, listener, catch-up, and leader unit tests + `README.mbt.md` doc checks | `native`, `wasm` (`+native+wasm`) | Isolated from `wasm-gc` and `js` |
| `pkgs/eventing-git/core` | Canonical batch, payload size, cursor, `MemoryQueueStore`, and portable `Journal` checks | All four | Portable journal model |
| `pkgs/eventing-git/github` | Pure GitHub Git Data REST `GitRemoteStore`, `HttpTransport`, and redacted config checks | All four | Zero `moonbitlang/async` dependency |
| `pkgs/eventing-git/github_http` | `AsyncHttpTransport` over `moonbitlang/async/http` (TLS sockets on native/wasm, Web `fetch` on js) | `native`, `wasm`, `js` (`+native+wasm+js`) | Zero `node:*` imports on `js` |
| `pkgs/eventing-git` | `CliGitBackend`, `FileQueueStore`, `Journal::github`, and documentation checks | `native`, `wasm`, `js` (`+native+wasm+js`) | Server CLI + zero-CLI GitHub + file queue |
| `pkgs/eventing/{archives,digest}` | Archive constructors, verified cache, documentation and SHA-256 vectors | All four | Pure core |
| `pkgs/eventing-jsonl/core` | Pure four-target JSONL engine, codecs, scanner, and `InMemoryFileSystem` unit tests | `wasm`, `wasm-gc`, `js`, `native` | Imports `moonrockz/eventing` only |
| `pkgs/eventing-jsonl` | OS filesystem JSONL adapter unit tests (`native`, `wasm`, `js`) + `README.mbt.md` doc checks | `native`, `wasm`, `js` (`+native+wasm+js`) | Isolated from `wasm-gc` |
| `pkgs/eventing-indexeddb/core` | Pure four-target IndexedDB config, 64-bit key codecs, DTOs, `IdbTransactionProgram`, sequential inline projections, and `InMemoryIdbBackend` unit tests | `wasm`, `wasm-gc`, `js`, `native` | Imports `moonrockz/eventing` only |
| `pkgs/eventing-indexeddb` | Browser / Web Platform IndexedDB `BrowserIdbBackend`, `IndexedDbStore`, and `BroadcastChannel` sync + `README.mbt.md` doc checks | `js` (`supported_targets = "js"`, `preferred_target = "js"`) | Zero Node/env imports; injectable `IdbEnvironment` |
| `tests/smoke` | Workspace import and version wiring check | `wasm`, `wasm-gc`, `js`, `native` | Private test module (`moonrockz/eventing-tests`) |
| `tests/core-laws` | Property-based parser, monotonicity, immutability, `Decider`/`View`/`Reactor` algebraic, codec, and upcaster laws (`moonrockz/expect` `for_all`) | `wasm`, `wasm-gc`, `js`, `native` | Fixed seeds, case counts, and size limits |
| `tests/core-acceptance` | Gherkin acceptance scenarios (`moonrockz/moonspec` sync runner + `moonrockz/expect`) | `wasm`, `wasm-gc`, `js`, `native` | Portable embedded Gherkin features running across all four targets |
| `tests/event-store-conformance` | Shared backend-agnostic `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite (`ConformanceHarness` / `run_all_conformance_checks`) executed against `InMemoryEventStore` | `wasm`, `wasm-gc`, `js`, `native` | Reused verbatim by Phase 2 SQLite and Phase 3 PostgreSQL adapters |
| `tests/sqlite-conformance` | Shared Phase 1 `EventStore` conformance suite wired to `SqliteEventStore`, `SqliteCheckpointStore`, and `SqliteSnapshotStore` (`:memory:` on `native` and `js`, file-backed WAL on `native`) | `native`, `js` (`+native+js`) | Isolated from `wasm` and `wasm-gc`; verifies parity with `InMemoryEventStore` |
| `tests/sqlite-acceptance` | SQLite Gherkin acceptance scenarios (`moonrockz/moonspec` + `moonrockz/expect`) covering WAL durability, inline projections, concurrent async serialization, pragmas, schema version guard, `code 2067` normalization, and `js` file-path rejection | `native`, `js` (`+native+js`) | Isolated from `wasm` and `wasm-gc` |
| `tests/postgres-laws` | Four-target property-based QuickCheck laws for PostgreSQL config smart constructors, DDL identifier safety, JSONB `?` escaping, `PgQuery`, `SQLSTATE` error normalization, and `SequenceGapTracker` invariants | `wasm`, `wasm-gc`, `js`, `native` | Fixed seeds, case counts, and size limits |
| `tests/postgres-conformance` | Real PostgreSQL Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance and store integration suite (`moonrockz/testcontainers-postgres` + `moonpostgres`) | `native` (`mise run test:docker`) | Marked `// Needs a Docker Engine`; skips explicitly when Docker is unavailable locally, fails under `EVENTING_REQUIRE_DOCKER=true` |
| `tests/postgres-acceptance` | Real PostgreSQL Gherkin acceptance scenarios (`moonrockz/moonspec` + `moonrockz/expect`) for inline transactional projections, typed `PgTx` handle, JSONB `?` operators, atomic checkpoints, concurrent race recovery, dedicated `LISTEN`/`NOTIFY`, sequence-gap catch-up, and dedicated-session advisory lock leader coordination | `native` (`mise run test:docker`) | Marked `// Needs a Docker Engine`; skips explicitly when Docker is unavailable locally, fails under `EVENTING_REQUIRE_DOCKER=true` |
| `tests/git-journal-laws` | Binary proposals, identity, replay and cursor laws | All four | Seeded QuickCheck |
| `tests/git-journal-conformance` | Shared `GitBackend` conformance suite (`InMemoryGitBackend`, `SplitGitBackend`, and `GitHubRemoteStore` + `FakeGitHubServer` on all four targets; reused by `CliGitBackend` and `AsyncHttpTransport`) | All four | Portable async conformance |
| `tests/git-journal-acceptance` | Two-clone reconciliation, contention, invalid tree, interrupted write, `CliGitBackend` conformance, and live local HTTP `AsyncHttpTransport` + `FileQueueStore` conformance | `native`, `wasm`, `js` (`+native+wasm+js`) | Temporary bare origin + local HTTP mock server |
| `tests/stream-archives-laws` | Seal, prefix and summary identity laws | All four | Seeded QuickCheck |
| `tests/stream-archives-acceptance` | Restore, holds, report comparison, eviction and tail replay | All four | In-memory history |
| `tests/jsonl-laws` | Four-target property-based QuickCheck laws for JSONL config, `SafeFileStem`, codecs, and scanner | `wasm`, `wasm-gc`, `js`, `native` | Fixed seeds, case counts, and size limits |
| `tests/jsonl-conformance` | Shared Phase 1 `EventStore` conformance suite on `InMemoryFileSystem` (`SingleLog` and `PerStream`) | `wasm`, `wasm-gc`, `js`, `native` | Four-target parity verification |
| `tests/jsonl-acceptance` | JSONL Gherkin acceptance scenarios on real OS filesystems | `native`, `wasm`, `js` (`+native+wasm+js`) | Covers reopen durability, manifest guards, torn-tail repair, and locking |
| `tests/indexeddb-laws` | Four-target property-based QuickCheck laws for 64-bit big-endian key order, `IndexedDbSchemaVersion`, `IdbEventRecord`, and `CommitNotification` | `wasm`, `wasm-gc`, `js`, `native` | Fixed seeds, case counts, and size limits |
| `tests/indexeddb-conformance` | Shared Phase 1 `EventStore` conformance suite on `InMemoryIdbBackend` plus untyped-stream coexistence | `wasm`, `wasm-gc`, `js`, `native` | Verifies identical `IdbTransactionProgram` across all four targets |
| `tests/indexeddb-js-conformance` | Shared Phase 1 `EventStore` conformance suite on real `IndexedDbStore` backed by `fake-indexeddb` | `js` (`EVENTING_FAKE_IDB`) | Fails loudly when `EVENTING_FAKE_IDB` is unset |
| `tests/indexeddb-acceptance` | IndexedDB Gherkin acceptance scenarios on `fake-indexeddb` covering reopen durability, open guards, sequential inline projections & rollback, idempotency, `BroadcastChannel` sync, and close lifecycle | `js` (`EVENTING_FAKE_IDB`) | Uses `moonrockz/moonspec` + `moonrockz/expect` |
| `tests/indexeddb-browser-harness` | Real Chromium Playwright E2E harness (`run-playwright.mjs` + `scripts/test-indexeddb-browser.mbtx`) | `js` (`mise run test:indexeddb:browser`) | Verifies native Chromium `indexedDB` reload durability, inline projections, two-tab `BroadcastChannel`, and cross-tab `ConcurrencyConflict` |
| `tests/ts-bridge-laws` | Four-target MoonBit wire round-trip, boundary, and golden-vector laws for `bindings/js/wire` | `wasm`, `wasm-gc`, `js`, `native` | Reads `@wire.golden_vectors_json` in memory |
| `bindings/js/*` | Private JS `foreign_library` bridges and wire codecs (`wire`, `core_bridge`, `indexeddb_wire`, `indexeddb`, `jsonl_wire`, `jsonl`, `sqlite_wire`, `sqlite`) | `wire` / `indexeddb_wire` / `jsonl_wire`: 4 targets; `sqlite_wire`: `+native+js`; bridges: `js` | `private = true`; never imported by `pkgs/*` |
| `sdks/ts/tests` | TypeScript SDK unit, `core-acceptance` parity, 4-store `EventStore` conformance, Node.js JSONL/SQLite adapter, and real Chromium Playwright IndexedDB tests | Node.js + Chromium (`mise run test:ts`) | Packed tarball verification via `mise run pack:ts` |
| `scripts/*.mbtx` | Task script unit and Gherkin feature tests (`toolchain`, `lint-moonbit`, `test`, `test-docker`, `test-indexeddb-browser`, `test-scripts`, `validate-contracts`, `validate-packages`, `versions`, `ts`, `credentials`, `release`, `publish`) | `wasm` (via `moonx` / `test:scripts`) | Run with `mise run test:scripts` |

## Planned suites by roadmap phase

Add concrete rows to the "Current suites" table as each phase lands:

- **Phase 1 (`moonrockz/eventing`):**
  - `tests/core-acceptance` — Gherkin acceptance suites for Decider, View, Reactor, streams, codecs,
    upcasters, projections, snapshots, and BDD kit (all four targets)
  - `tests/core-laws` — Property-based algebraic, codec, and parser laws with fixed seeds (all four
    targets)
  - `tests/eventstore-conformance` — Shared `EventStore` conformance suite run against the
    in-memory store (all four targets)
- **Phase 2 (`moonrockz/eventing-sqlite`):**
  - `tests/sqlite-conformance` & `tests/sqlite-acceptance` — Shared `EventStore` conformance suite
    and SQLite-specific persistence tests (target-gated per adapter)
- **Phase 3 (`moonrockz/eventing-postgres`):**
  - `tests/postgres-conformance` & `tests/postgres-acceptance` — Shared `EventStore` conformance
    suite and Marten-inspired PostgreSQL tests using `moonrockz/testcontainers-postgres` (`native`
    only, marked `// Needs a Docker Engine`)

## Adding a new suite

1. Place it under `tests/` inside the private `moonrockz/eventing-tests` module.
2. Add a row to both `tests/README.md` and this file.
3. If the suite restricts `supported_targets` in `moon.pkg`, add a comment stating why.
4. If the suite requires Docker, add `// Needs a Docker Engine` in `moon.pkg` and follow the Docker
   skip rules in `references/non-negotiables.md`.
5. Verify nonzero test counts on every supported target before shipping.
