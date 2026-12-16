# moonrockz/eventing-tests

Acceptance tests, property-based laws, and EventStore conformance suites for `moonrockz/eventing`.
This module is a workspace member and is private (`private = true`); it is never published.

## Suite layout

| Folder | Purpose | Targets |
| --- | --- | --- |
| `smoke` | Workspace wiring check for `moonrockz/eventing` | All four |
| `core-laws` | Property-based parser, monotonicity, immutability, `Decider`/`View`/`Reactor` algebraic, codec, and upcaster laws using `moonrockz/expect` | All four |
| `core-acceptance` | Gherkin acceptance scenarios for core capabilities using `moonrockz/moonspec` and `moonrockz/expect` | All four |
| `event-store-conformance` | Reusable backend-agnostic `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against `InMemoryEventStore` in Phase 1 and reused by SQLite and PostgreSQL adapters | All four |
| `sqlite-conformance` | Shared Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against `moonrockz/eventing-sqlite` (`:memory:` on `native` and `js`, file-backed WAL on `native`) | `native`, `js` (`+native+js`) |
| `sqlite-acceptance` | Gherkin acceptance scenarios (`moonrockz/moonspec` and `moonrockz/expect`) for SQLite WAL reopen durability, inline projections, concurrent async serialization, pragmas, schema version guard, `code 2067` normalization, and `js` storage guard | `native`, `js` (`+native+js`) |
| `postgres-laws` | Four-target property-based QuickCheck laws for PostgreSQL config smart constructors, DDL identifier safety, JSONB `?` operator escaping, `PgQuery` monoid laws, structured `SQLSTATE` error normalization, and `SequenceGapTracker` invariants using `moonrockz/expect` | All four |
| `postgres-conformance` | Real PostgreSQL Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance and store integration suite using `moonrockz/testcontainers-postgres` (`// Needs a Docker Engine`) | `native` (`mise run test:docker`) |
| `postgres-acceptance` | Real PostgreSQL Gherkin acceptance scenarios (`moonrockz/moonspec` and `moonrockz/expect`) for inline transactional projections, typed `PgTx` handle, JSONB `?` operators, atomic checkpoints, concurrent race recovery, dedicated `LISTEN`/`NOTIFY`, sequence-gap catch-up, and dedicated-session advisory lock leader coordination (`// Needs a Docker Engine`) | `native` (`mise run test:docker`) |
| `git-journal-laws` | Binary proposals, retry identity, replay placement and cursor divergence | All four |
| `git-journal-conformance` | Reusable backend-agnostic `GitBackend` conformance suite (`InMemoryGitBackend`, `SplitGitBackend`, and `GitHubRemoteStore` + `FakeGitHubServer` across all four targets; reused by `CliGitBackend` and `AsyncHttpTransport`) | All four |
| `git-journal-acceptance` | Bare Git remote, two temporary clones, linked worktree, interrupted publication, incompatible trees, reconciliation, and live local HTTP `AsyncHttpTransport` + `GitHubRemoteStore` + `FileQueueStore` conformance | `native`, `wasm`, `js` (`+native+wasm+js`) |
| `stream-archives-laws` | Deterministic sealing, ordered prefix and summary identity | All four |
| `stream-archives-acceptance` | Source readback, holds, cache eviction, interruption, restore and tail replay | All four |
| `jsonl-laws` | Four-target property-based QuickCheck laws for JSONL configuration smart constructors, `SafeFileStem` cross-platform uniqueness, externally tagged JSONL wire round-trips (`Int64` + Binary), and atomic batch torn-tail scanning using `moonrockz/expect` | All four |
| `jsonl-conformance` | Shared Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against `moonrockz/eventing-jsonl/core` (`InMemoryFileSystem`) for both `SingleLog` and `PerStream` | All four |
| `jsonl-disk-conformance` | Shared Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against real OS disk files via `moonrockz/eventing-jsonl` for both `SingleLog` and `PerStream` | `native`, `wasm`, `js` (`+native+wasm+js`) |
| `jsonl-acceptance` | Gherkin acceptance scenarios (`moonrockz/moonspec` and `moonrockz/expect`) for JSONL reopen durability (`SingleLog` & `PerStream`), `manifest.json` layout/version guards, `RepairTornTail` vs. `Strict` recovery, mid-file corruption rejection, `SafeFileStem` isolation, and multi-handle tail synchronization | `native`, `wasm`, `js` (`+native+wasm+js`) |
| `indexeddb-laws` | Four-target property-based QuickCheck laws for 8-byte big-endian `Int64` key order, `IndexedDbSchemaVersion`, `IdbEventRecord`, and `CommitNotification` using `moonrockz/expect` | All four |
| `indexeddb-conformance` | Shared Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against `moonrockz/eventing-indexeddb/core` (`InMemoryIdbBackend`) plus untyped-stream coexistence | All four |
| `indexeddb-test-support` | Test-only `fake-indexeddb` loader (`EVENTING_FAKE_IDB`) and schema/blocking/BroadcastChannel helpers for `js` suites | `js` |
| `indexeddb-js-conformance` | Shared Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance suite executed against `moonrockz/eventing-indexeddb` backed by `fake-indexeddb` | `js` (`EVENTING_FAKE_IDB`) |
| `indexeddb-acceptance` | Gherkin acceptance scenarios (`moonrockz/moonspec` and `moonrockz/expect`) for IndexedDB reopen durability, open guards (`UnsupportedSchemaVersion`, `VersionTooLow`, `MissingProjectionStore`, `MissingEventingStores`, `Unavailable`, `Blocked`), sequential inline projections & rollback, idempotency, `BroadcastChannel` sync, and close lifecycle | `js` (`EVENTING_FAKE_IDB`) |
| `indexeddb-browser-harness` | Real Chromium Playwright E2E ESM harness (`run-playwright.mjs`, run via `mise run test:indexeddb:browser`) verifying reload durability, inline projections & rollback, two-tab `BroadcastChannel` sync, and cross-tab `ConcurrencyConflict` | `js` (`mise run test:indexeddb:browser`) |
| `<area>-acceptance` | Gherkin acceptance suites using `moonrockz/moonspec` | All four unless noted |
| `<area>-laws` | Property-based algebraic, codec, and domain laws using `moonrockz/expect` | All four |
| `<area>-conformance` | Shared `EventStore` conformance suites run against every store implementation | Per store |

## Docker and external-service tests

A package that requires a Docker Engine (such as Phase 3 PostgreSQL tests backed by
`moonrockz/testcontainers-postgres`) places the marker line `// Needs a Docker Engine` in its
`moon.pkg` and restricts `supported_targets = "native"`.

- `mise run test` skips packages with the Docker marker.
- Dedicated Docker test tasks run them on `native`.
- When Docker is unavailable locally, Docker tests report a skip and do not pass silently; in CI
  (`EVENTING_REQUIRE_DOCKER=true`), missing Docker fails the suite.
