# ts-storage-adapters Specification

## Purpose

Defines the opt-in TypeScript npm storage adapter packages (`@moonrockz/eventing-git`, `@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, `@moonrockz/eventing-sqlite`), the shared TypeScript `EventStore` conformance suite across all four JS stores, real Chromium browser verification for IndexedDB, lockstep workspace versioning, and CI/release packaging workflows.

## Requirements

### Requirement: IndexedDB TypeScript adapter package with inline projections and tab sync
`@moonrockz/eventing-indexeddb` SHALL be a pure ESM package (`"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`) with zero Node.js imports. It SHALL expose typed config/value smart constructors (`IndexedDbSchemaVersion` as `bigint`), `IdbEnvironment`, `IndexedDbStore.open`, store views, immutable `withInlineProjection`, `readProjection`, `subscribe`, `close`, `isClosed`, and `closeReason`.

#### Scenario: IndexedDB TypeScript adapter runs inline projections and cross-tab sync in Chromium
- **WHEN** two browser tabs open the same database through `@moonrockz/eventing-indexeddb` in Chromium Playwright and tab A appends events with sequential inline projections
- **THEN** projection B observes projection A's writes within the same IndexedDB transaction, `readProjection` returns committed values, and tab B receives the `CommitNotification` over `BroadcastChannel`

#### Scenario: Unavailable environment and failing projection callbacks return typed errors
- **WHEN** `IndexedDbStore.open` runs with `IdbEnvironment.unavailable()`, or an inline projection callback throws or returns a thenable
- **THEN** `open` resolves to `{ err: { unavailable: { reason } } }` and `append` aborts cleanly and resolves to `{ err: { storageError: { reason } } }` leaving the store usable

### Requirement: JSONL TypeScript adapter package for Node.js
`@moonrockz/eventing-jsonl` SHALL be a pure ESM Node.js package (`engines.node >= 22.12.0`, `"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`). It SHALL expose `JsonlRootDir`, `LockTimeout`, `StaleLockTtl`, `JsonlLayout` (`singleLog`, `perStream`), `SyncPolicy` (`noSync`, `data`, `full`), `RecoveryPolicy` (`repairTornTail`, `strict`), `JsonlConfig`, `JsonlStore.open`, store views, `isClosed`, and `close`.

#### Scenario: JSONL TypeScript adapter persists across reopen in SingleLog and PerStream layouts
- **WHEN** a Node.js caller appends JSON and binary events, saves checkpoints and snapshots, closes the `JsonlStore`, and reopens the same directory
- **THEN** all events, checkpoints, and snapshots read back with identical stream versions, global positions, and payloads

### Requirement: SQLite TypeScript adapter package with automatic wasm engine resolution
`@moonrockz/eventing-sqlite` SHALL be a pure ESM Node.js package (`engines.node >= 22.12.0`, `peerDependencies` on `@moonrockz/eventing` and `@sqlite.org/sqlite-wasm@3.54.1-build1`, exports `.`, `./bridge`). It SHALL auto-resolve `@sqlite.org/sqlite-wasm` when `MOONSQLITE_ENGINE` is unset, support all 12 `@moondb.Value` variants and `SqliteRow`, enforce synchronous inline projections with re-entrancy and stale-transaction guards, and reject file-backed paths on JS.

#### Scenario: SQLite TypeScript adapter opens without MOONSQLITE_ENGINE and handles missing peer or re-entry
- **WHEN** `MOONSQLITE_ENGINE` is unset with `@sqlite.org/sqlite-wasm` installed, or when the peer package is missing in a fresh process, or when an inline projection invokes `db.execute` re-entrantly, throws, returns a thenable, or reuses `tx` after returning
- **THEN** normal open succeeds and runs atomic inline projections, missing peer resolves to `{ err: { driverError: { reason } } }`, and invalid projection behavior rolls back cleanly and resolves to `{ err: { storageError: { reason } } }` without hanging subsequent calls

### Requirement: Shared TypeScript EventStore conformance suite
The repository SHALL include a shared TypeScript `EventStore` conformance test suite under `sdks/ts/tests/` verifying append, optimistic concurrency (`Any`, `NoStream`, `StreamExists`, `Exact`), idempotent duplicate event IDs, forward and backward stream reads, global `readAll` pagination and `streamType` filtering, binary and JSON immutability, checkpoints, and snapshots across all four TypeScript stores.

#### Scenario: All four TypeScript stores pass the identical conformance contract
- **WHEN** `mise run test:ts` executes the TypeScript conformance suite
- **THEN** `InMemoryEventStore`, `IndexedDbEventStore`, `JsonlEventStore`, and `SqliteEventStore` all pass every conformance test case with zero skipped adapters

### Requirement: Git journal TypeScript adapter package for Node.js
`@moonrockz/eventing-git` SHALL be a pure ESM package (`"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`, `./github`, `./github/bridge`, `./browser`, `./browser/bridge`) exposing `GitJournal.open`, `GitJournal.github`, `GitJournal.inMemory`, typed smart constructors, and copy-on-read `Result` values. Its `./github` and `./browser` subpaths SHALL contain zero `node:*` imports and use Web `fetch`.

#### Scenario: TypeScript Git journal publishes and reconciles on an orphan branch across two clones
- **WHEN** a Node.js caller opens two `GitJournal` instances on separate clones of a bare temporary repository targeting `Branch("__mission-control__")`, appends binary batches, and reconciles concurrent writes with `sync`
- **THEN** both clones converge on the verified revision, `preview` and `scan` with encoded cursors match MoonBit acceptance behavior, and the product checkout `HEAD`, index, and working files stay unchanged

#### Scenario: Invalid branch names and replay callback failures return typed Result errors
- **WHEN** a caller constructs `Branch("__")` or `Branch("-flag")` or passes a throwing or rejecting async `replay` callback to `sync`
- **THEN** `Branch` returns `{ err: { invalidBranch: { value } } }` and `sync` resolves to a typed `{ err }` result without unhandled rejections while leaving pending proposals intact

#### Scenario: Zero-CLI TypeScript GitHub journal syncs over HTTP with in-memory and FileQueueStore queues
- **WHEN** a TypeScript caller imports `@moonrockz/eventing-git/github` (or `GitJournal.github` with `queueDir`) and synchronizes two journals against a local HTTP GitHub Git Data API server targeting `Branch("__mission-control__")`
- **THEN** both journals publish, reconcile concurrent writes, recover durable pending batches across `FileQueueStore` reopen, redact tokens in errors, and pass forbidden-Node-imports validation on the `./github` bundle without requiring a `git` binary

### Requirement: Browser IndexedDB Git journal TypeScript subpath
`@moonrockz/eventing-git/browser` SHALL be a pure ESM, zero-Node-import subpath exposing `BrowserDbName`, `BrowserChannelName`, `BrowserIdbEnv`, `QueueNotification`, `BrowserGitJournal`, `BrowserPublication`, and portable Git/GitHub smart constructors. `scripts/ts.mbtx` SHALL enforce zero forbidden Node.js tokens on `dist/browser/**`, verify clean tarball consumption, and run two-tab Chromium Playwright verification.

#### Scenario: Two Chromium tabs persist offline batches, sync over fetch, and survive offline reload
- **WHEN** two browser tabs in Chromium Playwright load `@moonrockz/eventing` and `@moonrockz/eventing-git/browser` against a local CORS-enabled GitHub Git Data API server and Tab A appends offline, reloads, syncs, and then reloads while the server is offline
- **THEN** Tab A's pending batch survives reload, Tab B receives `BroadcastChannel` notifications and observes the synced revision, and after the server stops a fresh tab serves `published()`, `pending()`, `preview()`, and `append()` offline from IndexedDB without errors

### Requirement: Lockstep workspace versioning and npm task automation
`scripts/versions.mbtx` SHALL validate and update all five `sdks/ts/packages/*/package.json` `version` fields and adapter `peerDependencies["@moonrockz/eventing"]` pins in lockstep with `moon.mod`. Windows-safe executable `mise` file tasks (`build:ts`, `lint:ts`, `test:ts`, `pack:ts`, `release:publish-npm`) SHALL delegate to tested MoonBit `.mbtx` scripts under `scripts/`.

#### Scenario: Version check detects drift and versions set updates npm manifests in lockstep
- **WHEN** `versions.mbtx check` runs against a drifted `package.json` version or `peerDependencies` pin, or `versions.mbtx set X.Y.Z` runs
- **THEN** `check` exits non-zero naming the mismatched file, and `set` updates all five `package.json` versions and sibling `@moonrockz/eventing` peer pins to `X.Y.Z`

### Requirement: CI verification and dry-run-safe npm release workflow
`.github/workflows/ci.yml` SHALL require TypeScript build, lint, conformance, Chromium browser verification, and isolated local tarball installation inside `ci-ok`. `.github/workflows/release.yml` SHALL validate and upload exact `.tgz` tarballs on every dry-run and release, and SHALL publish those validated tarballs with `--access public` only when `dry_run` is false and `publish_npm` is true.

#### Scenario: Packed npm tarballs install locally outside the workspace and dry-run publishes nothing
- **WHEN** `mise run pack:ts` packs and installs all five `@moonrockz/*` tarballs into an isolated temp directory and verifies `file:` resolution via `npm ls`, or `release.yml` runs with `dry_run=true`
- **THEN** the clean consumer resolves all five `@moonrockz/*` packages from the local tarballs, passes `tsc --noEmit` and runtime smoke checks, and dry-run validates tarballs without publishing to npm
