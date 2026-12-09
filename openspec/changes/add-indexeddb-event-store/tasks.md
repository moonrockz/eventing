# Tasks

## 1. Pure four-target core, `IdbTransactionProgram`, 64-bit key codec, and `InMemoryIdbBackend`

Bead: `eventing-d22.1`

- [x] 1.1 Register `./pkgs/eventing-indexeddb` in `moon.work` (matching workspace version `0.3.0`) and `tests/moon.mod`, create `pkgs/eventing-indexeddb/moon.mod` (`preferred_target = "js"`) and four-target `pkgs/eventing-indexeddb/core/` with smart-constructor domain types (`IndexedDbName`, `ObjectStoreName` rejecting reserved names, `IndexedDbSchemaVersion` bounded `1..=2^53-1`, `BroadcastChannelName`, `IdbDurability`, `ProjectionStoreSpec`, `IndexedDbConfig` with explicit `Clock` and duplicate-store guard), lossless 8-byte big-endian `Int64` key encoding, externally tagged event/snapshot/projection DTOs, `IdbProjectionKey` / `IdbProjectionValue` / `IdbProjectionSnapshot` / `IdbProjectionOp` / `IndexedDbInlineProjection`, `CommitNotification` / `IndexedDbCloseReason` / `IndexedDbOpenError`, pure synchronous `IdbTransactionProgram` + `IdbBackend` port, generic `IndexedDbEventStore` / `IndexedDbCheckpointStore` / `IndexedDbSnapshotStore`, and `InMemoryIdbBackend`; commit `pkg.generated.mbti` and verify `mise run validate:packages` and `mise run lint`.
- [x] 1.2 Add four-target unit tests, QuickCheck property laws in `tests/indexeddb-laws/`, and the shared Phase 1 `EventStore` conformance suite on `InMemoryIdbBackend` in `tests/indexeddb-conformance/` (including untyped streams with `StreamType`-filtered `read_all` and sequential inline projection tests); verify all pass across `wasm`, `wasm-gc`, `js`, and `native` via `mise run test`.

## 2. `js`-target `BrowserIdbBackend`, `IndexedDbStore` runtime, and `fake-indexeddb` conformance

Bead: `eventing-d22.2`

- [x] 2.1 Implement the `supported_targets = "js"` root package `pkgs/eventing-indexeddb/` (`BrowserIdbBackend` with injectable `IDBFactory` defaulting to `globalThis.indexedDB` and zero Node/env imports, `onupgradeneeded` schema bootstrap with pre-mutation `schema_format_version` guard, post-open `objectStoreNames` drift checks, full `IndexedDbOpenError` mapping, `onversionchange` / `onclose` handling with `IndexedDbCloseReason`, single-callback-chain `readwrite` `IDBTransaction` interpreter for `IdbTransactionProgram` with `ArrayBuffer` wrapping, `Bytes` copy, `ConstraintError` → `DuplicateEventId`, and `DataCloneError` abort); commit `pkg.generated.mbti` and verify `mise run lint`.
- [x] 2.2 Add a test-only `fake-indexeddb` helper under `tests/` (`EVENTING_FAKE_IDB`, failing loudly when unset) and `tests/indexeddb-js-conformance/` (`supported_targets = "js"`) running the full shared Phase 1 `EventStore` conformance suite against `IndexedDbStore` backed by `fake-indexeddb`; verify `mise run test -- js`.

## 3. Declarative inline projections on `js`, `BroadcastChannel` sync, and Gherkin acceptance suite

Bead: `eventing-d22.3`

- [x] 3.1 Wire sequential `IndexedDbInlineProjection` execution (`keys_to_read` → `project` → writes in registration order inside one `IDBTransaction`, propagating projection `EventStoreError` unchanged and raising `StorageError` on undeclared stores) and optional `BroadcastChannel` notifications (local same-tab fan-out + cross-tab `postMessage`, `channel.unref?.()` for Node, untrusted-message parsing + `database` filter, `is_broadcast_available()`, `IdbSubscription::unsubscribe()`); verify unit tests on `InMemoryIdbBackend` (4 targets) and `fake-indexeddb` (`js`).
- [x] 3.2 Add Gherkin acceptance scenarios in `tests/indexeddb-acceptance/` (`supported_targets = "js"`, `moonrockz/moonspec` + `moonrockz/expect`) covering reopen durability, `UnsupportedSchemaVersion` / `VersionTooLow` / `MissingProjectionStore` / `Unavailable` open guards, sequential multi-projection visibility and atomic rollback, idempotent retry skipping projections, same-tab + cross-tab `BroadcastChannel` filtering/malformed-drop, and `Explicit` / `VersionChange` close lifecycle; verify `mise run test -- js`.

## 4. Real Chromium Playwright browser suite, CI wiring, and release scripts

Bead: `eventing-d22.4`

- [x] 4.1 Implement `tests/indexeddb-browser-harness/` (`supported_targets = "js"`, ESM entry point verified to load in Chromium with zero Node globals), a Playwright Chromium test script (reusing `apps/site/node_modules/playwright`), and `scripts/test-indexeddb-browser.mbtx` (with unit tests) exposed via executable `.config/mise/tasks/test/indexeddb/browser`, verifying native Chromium `indexedDB` persistence across page reload, sequential inline projection commits and rollbacks, and two-tab `BroadcastChannel` wakeups + cross-tab `ConcurrencyConflict`; verify `mise run test:scripts` and `mise run test:indexeddb:browser`.
- [x] 4.2 Cache `fake-indexeddb` in `.github/workflows/ci.yml` (`Test (js)`) and `.github/workflows/release.yml` (`validate`), add `test-indexeddb-browser` to `ci.yml` and `needs` of `ci-ok`, register `moonrockz/eventing-indexeddb` in `scripts/publish.mbtx` and `scripts/release.mbtx`, and update `.agents/skills/test-director/references/test-catalog-and-commands.md`; verify `mise run lint:yaml` and `mise run test:scripts`.

## 5. Documentation, site integration, Strict verification, and Claude Opus 5.5 review

Bead: `eventing-d22.5`

- [x] 5.1 Author `pkgs/eventing-indexeddb/README.mbt.md` (with compiled `mbt check` examples), register `eventing-indexeddb` in `site/site.json`, update `site/pages/index.html`, `docs/guides/storage-adapters.md`, `docs/design/overview.md`, `README.md`, and `tests/README.md`, and verify `mise run build:site -- --main --tree next`, `mise run check:site -- --tree next`, and `mise run test:site -- --tree next`.
- [ ] 5.2 Run full Strict verification (`mise run check`, `mise run test:scripts`, `mise run test:indexeddb:browser`, and confirm `git diff origin/main -- pkgs/eventing/` is empty) and complete a read-only Claude Opus 5.5 (`effort: "high"`) code review against `.agents/skills/code-review/SKILL.md`.

## Workflow follow-up

- Owning Beads epic: `eventing-d22` (`eventing-d22.1` through `eventing-d22.5`).
- After all task groups pass Strict verification and code review, archive `add-indexeddb-event-store`, open and merge the PR once `ci-ok` passes, and close the Beads epic/tasks with the PR number and merge SHA.
