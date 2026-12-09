# Proposal

## Why

Browser, Web Worker, Service Worker, Electron, and Tauri applications written in MoonBit on the `js` target currently have no native browser-durable `EventStore` adapter: `eventing-sqlite` relies on `@sqlite.org/sqlite-wasm`, `eventing-postgres` targets server databases (`+native+wasm`), and `eventing-jsonl` relies on `node:fs/promises` on `js`. Adding an opt-in `moonrockz/eventing-indexeddb` module gives local-first and browser-hosted MoonBit applications transactional event persistence, inline read-model projections, and cross-tab catch-up wakeups directly on the Web Platform `indexedDB` API with zero Node or WASM-SQLite dependencies.

## What Changes

- Add a new publishable opt-in workspace module `pkgs/eventing-indexeddb/` (`moonrockz/eventing-indexeddb`, `preferred_target = "js"` in `moon.mod`) split into:
  - **`moonrockz/eventing-indexeddb/core` (pure, all four targets: `wasm`, `wasm-gc`, `js`, `native`):** Validated configuration and schema domain types (`IndexedDbName`, `ObjectStoreName`, `IndexedDbSchemaVersion`, `BroadcastChannelName`, `ProjectionStoreSpec`, `IdbDurability`, `IndexedDbConfig` with explicit `Clock`), lossless 8-byte big-endian `Int64` key encoding (`encode_int64_key` / `decode_int64_key`), externally tagged record DTOs, declarative inline projection types (`IdbProjectionKey`, `IdbProjectionValue`, `IdbProjectionSnapshot`, `IdbProjectionOp`, `IndexedDbInlineProjection`), `CommitNotification` / `IndexedDbCloseReason` types, a pure synchronous transaction state machine (`IdbTransactionProgram` / `IdbTxStep`) shared by all backends, the open `IdbBackend` port, generic `IndexedDbEventStore` / `IndexedDbCheckpointStore` / `IndexedDbSnapshotStore` implementations over `IdbBackend`, and a deterministic `InMemoryIdbBackend`.
  - **`moonrockz/eventing-indexeddb` (root package, `supported_targets = "js"` in `moon.pkg`):** Browser/Web-Platform `IndexedDbStore` runtime and `BrowserIdbBackend` over injected or `globalThis.indexedDB` via `@js_async.Promise`, interpreting the exact same `IdbTransactionProgram` inside a single callback-driven `IDBTransaction`, plus optional `BroadcastChannel` cross-tab and same-tab commit notifications.
- Add full test coverage across five layers under `tests/`:
  - `tests/indexeddb-laws/` (four-target QuickCheck property laws for config smart constructors, lossless 64-bit `Int64` key ordering, externally tagged record round-trips, and projection op execution).
  - `tests/indexeddb-conformance/` (four-target shared Phase 1 `EventStore` conformance suite executing against `core` + `InMemoryIdbBackend`).
  - `tests/indexeddb-js-conformance/` (`supported_targets = "js"`, shared Phase 1 `EventStore` conformance suite executing against `IndexedDbStore` + `fake-indexeddb`).
  - `tests/indexeddb-acceptance/` (`supported_targets = "js"`, Gherkin acceptance scenarios for reopen durability, schema version and open-error guards, sequential inline projections and atomic rollback, `BroadcastChannel` wakeups, and close lifecycle).
  - `tests/indexeddb-browser-harness/` + Playwright Chromium runner (`mise run test:indexeddb:browser`) verifying real browser `indexedDB` persistence across page reloads, inline projection commits/rollbacks, and multi-tab `BroadcastChannel` + cross-tab write serialization in two Chromium pages.
- Wire `fake-indexeddb` caching into `.github/workflows/ci.yml` and `.github/workflows/release.yml`, add the `test-indexeddb-browser` job to `ci-ok`, register `pkgs/eventing-indexeddb` in `moon.work`, `tests/moon.mod`, `scripts/publish.mbtx`, `scripts/release.mbtx`, `site/site.json`, and update documentation and the test-director catalog.

### Out of Scope

- Native (`native`) or companion `WebAssembly.instantiate` JS host-import bindings for `wasm`/`wasm-gc` (`core/` compiles and tests on all four targets so Wasm apps with a custom JS host loader can implement `IdbBackend`; first-class `wasm`/`wasm-gc` host shims and TypeScript/Scala multi-host SDKs are deferred to a dedicated follow-up change).
- Arbitrary async callbacks inside an active `IDBTransaction` (IndexedDB auto-commits when the microtask queue drains; inline projections use pure `keys_to_read` + synchronous `project` interpreted inside one `readwrite` transaction).
- Automatic historical backfill when registering a new inline projection on an existing database (newly added projections receive events appended after registration; use `CatchUpRunner` over `read_all` for historical backfills).
- Firefox and WebKit Playwright CI legs (CI verifies `fake-indexeddb` on Node and native Blink/LevelDB IndexedDB on Chromium; IndexedDB 2.0 binary-key behavior follows the W3C specification).
- Remote server synchronization or CRDT replication over HTTP/WebSockets.

## Capabilities

### New Capabilities
- `indexeddb-schema-and-config`: Pure four-target IndexedDB configuration, validated domain types, lossless 64-bit `Int64` key encoding, externally tagged record DTOs, schema bootstrap and open-error guards, pure synchronous `IdbTransactionProgram`, and pluggable `IdbBackend` port.
- `indexeddb-event-store`: Transactional `IndexedDbEventStore`, `IndexedDbCheckpointStore`, and `IndexedDbSnapshotStore` implementing the Phase 1 `EventStore` contract on `InMemoryIdbBackend` (all four targets) and browser `indexedDB` / `fake-indexeddb` (`js`), including configurable durability, native `Uint8Array` binary payloads, multi-tab `versionchange` handling, and close lifecycle with close reason.
- `indexeddb-inline-projections-and-sync`: Sequential declarative transactional inline projections (`keys_to_read` + synchronous `project`) executed inside the same `readwrite` `IDBTransaction` as `append`, optional `BroadcastChannel` same-tab and cross-tab commit notifications, and real Chromium Playwright browser verification.

### Modified Capabilities
- `docs-site`: Expand the site package and API reference requirement from four to five published modules (`eventing`, `eventing-sqlite`, `eventing-postgres`, `eventing-jsonl`, and `eventing-indexeddb`).

## Tracking

- Owning Beads epic: `eventing-d22` (`IndexedDB Event Store (add-indexeddb-event-store)`), with five chained child story beads (`eventing-d22.1` through `eventing-d22.5`) linked in `tasks.md`.

## Impact

- **Affected modules:**
  - `pkgs/eventing-indexeddb` (`moonrockz/eventing-indexeddb`, new opt-in module; `preferred_target = "js"`, root `moon.pkg` sets `supported_targets = "js"`, `core/` is four-target).
  - `tests` (`moonrockz/eventing-tests`, `tests/moon.mod` adds `moonrockz/eventing-indexeddb@0.3.0`; adds `indexeddb-laws`, `indexeddb-conformance`, `indexeddb-js-conformance`, `indexeddb-acceptance`, and `indexeddb-browser-harness`).
  - `moon.work`, `scripts/publish.mbtx`, `scripts/release.mbtx`, `scripts/test-indexeddb-browser.mbtx`, `.config/mise/tasks/test/indexeddb-browser`, `.github/workflows/ci.yml`, `.github/workflows/release.yml`.
  - `site/site.json`, `site/pages/index.html`, `docs/guides/storage-adapters.md`, `docs/design/overview.md`, `README.md`, `tests/README.md`, `.agents/skills/test-director/references/test-catalog-and-commands.md`.
- **Zero-dependency core preserved:** `pkgs/eventing/` (`moonrockz/eventing`) is NOT modified and retains zero external dependencies across all four targets (`wasm`, `wasm-gc`, `js`, `native`).
