# Changelog

All notable changes to Eventing for MoonBit are listed here, newest first.
Versions follow [Semantic Versioning](https://semver.org); while the version
is 0.x, a minor release can contain breaking changes.

<!-- git-cliff: end of header -->


## [0.7.0] - 2026-12-16

Adds a portable four-target Git backend seam in `moonrockz/eventing-git`, expands the CLI Git host to `native`, `wasm`, and `js`, launches the `@moonrockz/eventing-git` Node.js ESM package, and ships version-aligned `0.7.0` workspace releases with the `0.7` documentation site (`site-0.7.tar.gz`):

- **Portable four-target Git backend seam (`moonrockz/eventing-git/core`):** Moves core Git journal domain types, the `Journal` state machine, open async ports (`GitBackend`, `LocalQueueStore`, `GitRemoteStore`, `SplitGitBackend`), and the deterministic `InMemoryGitBackend` into `moonrockz/eventing-git/core` across `wasm`, `wasm-gc`, `js`, and `native` with zero `moonbitlang/async` dependency.
- **Multi-target CLI host (`moonrockz/eventing-git@0.7.0`):** Refactors `CliGitBackend` to support `+native+wasm+js` targets (`moonbitlang/async/process` on `native` and `wasm`, `node:child_process` on `js`). Preserves `Journal(directory, branch)` and adds `Journal::with_backend(branch, backend)` for custom backends.
- **TypeScript Git journal package (`@moonrockz/eventing-git@0.7.0`):** Adds the pure ESM Node.js (`>=22.12.0`) `@moonrockz/eventing-git` package (exports `.` and `./bridge`) backed by private MoonBit JS bridge codecs (`bindings/js/git_wire/`, `bindings/js/git/`) with defensive byte copying and synchronous `replay` validation.
- **Shared conformance suite (`tests/git-journal-conformance`):** Adds a shared four-target Git journal conformance suite executed against both `InMemoryGitBackend` and `CliGitBackend`, plus `+native+wasm+js` acceptance tests in `tests/git-journal-acceptance`.
- **Mission Control dictionary and knowledge bundle:** Adds the SKOS data dictionary (`.mission-control/dictionary/git-journal.ttl`) and linked OKF v0.3 knowledge bundle (`knowledge/`).
- **Version-aligned `0.7.0` workspace release:** Publishes `moonrockz/eventing@0.7.0`, `moonrockz/eventing-sqlite@0.7.0`, `moonrockz/eventing-postgres@0.7.0`, `moonrockz/eventing-jsonl@0.7.0`, `moonrockz/eventing-git@0.7.0`, `moonrockz/eventing-indexeddb@0.7.0`, and all five lockstep npm packages (`@moonrockz/eventing`, `@moonrockz/eventing-git`, `@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, `@moonrockz/eventing-sqlite`). `moonrockz/eventing` keeps zero external dependencies and four-target portability.

### 🚀 Features

- *(eventing-git)* Add portable GitBackend seam, multi-target CLI, and TS SDK ([#38](https://github.com/moonrockz/eventing/pull/38)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.6.1...v0.7.0




## [0.6.1] - 2026-12-16

Expands `moonrockz/eventing-git` branch name parsing so out-of-band orphan branches with leading underscores (such as `__mission-control__`) are accepted, and ships version-aligned `0.6.1` workspace modules:

- **`moonrockz/eventing-git@0.6.1`** — `Branch::Branch` now accepts 1 to 128 ASCII letters, digits, hyphens and underscores starting with an ASCII letter or underscore (`[A-Za-z_]`) while requiring at least one ASCII letter or digit (`[A-Za-z0-9]`). Degenerate names (`_`, `__`, `_-`), leading hyphens, leading digits, slashes, dots, spaces, and non-ASCII characters remain rejected with `GitError::InvalidBranch`. Verified end to end against a real Git remote on orphan branch `__mission-control__`.
- **`moonrockz/eventing@0.6.1`**, **`moonrockz/eventing-sqlite@0.6.1`**, **`moonrockz/eventing-postgres@0.6.1`**, **`moonrockz/eventing-jsonl@0.6.1`**, **`moonrockz/eventing-indexeddb@0.6.1`**, and lockstep **`@moonrockz/*`** TypeScript packages — Version-aligned patch release preserving zero external dependencies and four-target portability on `moonrockz/eventing`.

### 🚀 Features

- *(eventing-git)* Allow leading underscores in branch names ([#36](https://github.com/moonrockz/eventing/pull/36)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.6.0...v0.6.1




## [0.6.0] - 2026-12-15

Adds the opt-in Git journal adapter `moonrockz/eventing-git@0.6.0` and portable verifiable stream archives in `moonrockz/eventing`, seeds versioned cross-runtime `contracts/` for interoperability with [`moonrockz/eventing-scala`](https://github.com/moonrockz/eventing-scala), and ships synced `0.6.0` releases of all six MoonBit workspace modules plus lockstep `@moonrockz/*` TypeScript packages and the `0.6` versioned documentation site (`site-0.6.tar.gz`):

- **`moonrockz/eventing-git@0.6.0`** — Offline-first Git journal that queues complete event batches and publishes them to a dedicated branch on `origin` without touching the product checkout or index. Each stream keeps its own order (no global `EventStore.read_all` contract). Native Git host verifies complete revisions (8 MiB per blob / 32 MiB per tree limits); portable journal model runs on `wasm`, `wasm-gc`, `js`, and `native`. Sync reconciles concurrent writers, recovers lost acknowledgements, surfaces `Confirmed` / `Deferred` / `Conflicted` outcomes with optional domain `replay`, and scans revisions with encodeable cursors and divergence detection.
- **Verifiable stream archives (`moonrockz/eventing/archives`):** Bind a versioned summary to an exact verified stream prefix. Clients can evict disposable local detail, restore from a retained source after verification, and keep archive identity tied to prefix digests without invalidating journal positions.
- **Shared cross-runtime contracts (`contracts/` `v0.1.0`):** Checksum-verified primitive boundary vectors, externally tagged camelCase wire vectors (`wireVersion: 1`, byte-identical to `bindings/js/wire/vectors.json`), and PostgreSQL wire vectors, validated by `mise run validate:contracts` and consumable offline by sibling runtimes such as `moonrockz/eventing-scala`.
- **Scala SDK retirement from this repository:** The in-repo Scala 3 SDK and native C-ABI bridge landed briefly then moved to [`moonrockz/eventing-scala`](https://github.com/moonrockz/eventing-scala); this release does not publish Scala artifacts from `moonrockz/eventing`.
- **`moonrockz/eventing@0.6.0`**, **`moonrockz/eventing-sqlite@0.6.0`**, **`moonrockz/eventing-postgres@0.6.0`**, **`moonrockz/eventing-jsonl@0.6.0`**, **`moonrockz/eventing-indexeddb@0.6.0`**, and lockstep **`@moonrockz/eventing`**, **`@moonrockz/eventing-indexeddb`**, **`@moonrockz/eventing-jsonl`**, **`@moonrockz/eventing-sqlite`** — Version-aligned workspace release preserving zero external dependencies and four-target portability on `moonrockz/eventing`.

### 🚀 Features

- *(scala-sdk)* Add cross-compiled Scala 3 SDK and native C-ABI bridge ([#32](https://github.com/moonrockz/eventing/pull/32)) by @DamianReeves
- *(eventing)* Add a Git journal and verifiable stream archives ([#34](https://github.com/moonrockz/eventing/pull/34)) by @DamianReeves

### ⚙️ Maintenance

- Retire Scala SDK and seed shared cross-runtime contracts ([#33](https://github.com/moonrockz/eventing/pull/33)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.5.0...v0.6.0




## [0.5.0] - 2026-12-09

Launches the official TypeScript / npm SDK (`@moonrockz/eventing`, `@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, and `@moonrockz/eventing-sqlite`) backed directly by private MoonBit JavaScript `foreign_library` bridges (`bindings/js/`), alongside synced `0.5.0` releases of all five MoonBit workspace modules and the `0.5` versioned documentation site (`site-0.5.tar.gz`):

- **`@moonrockz/eventing@0.5.0`** — Zero-dependency strict ESM TypeScript core (exports `.`, `./memory`, `./testing`, and `./bridge`) backed directly by `moonrockz/eventing`: opaque branded domain primitives (`StreamId`, `StreamVersion`, `GlobalPosition`, `Timestamp`, `EventId`, `EventType`, `ExpectedVersion`, and more) with smart constructors returning externally tagged `Result<T, E>` (`{ ok } | { err }`), `bigint` 64-bit integer safety, immutable `Payload` (`JsonValue` / `BinaryPayload`) and null-safe `EventMetadata`, pure `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `DeciderRunner`, `CatchUpRunner`, `projectStream`, in-memory stores (`InMemoryEventStore`, `InMemoryCheckpointStore`, `InMemorySnapshotStore`), the Given-When-Then BDD testing kit (`given`, `FakeClock`, `SequentialIdGenerator`), and the versioned `./bridge` protocol (`WIRE_VERSION = 1`).
- **`@moonrockz/eventing-indexeddb@0.5.0`** — Pure ESM browser / Web Platform IndexedDB adapter (zero Node.js runtime imports, exports `.`, `./bridge`) wrapping `moonrockz/eventing-indexeddb` with typed configuration (`IndexedDbName`, `ObjectStoreName`, `IndexedDbSchemaVersion`, `BroadcastChannelName`, `IdbDurability`, `ProjectionStoreSpec`, `IdbEnvironment`), immutable sequential `withInlineProjection(...)`, and `BroadcastChannel` cross-tab `CommitNotification` delivery, verified on both `fake-indexeddb` and real headless Chromium Playwright browser tests.
- **`@moonrockz/eventing-jsonl@0.5.0`** — Node.js (`>=22.12.0`) filesystem append-only JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter (exports `.`, `./bridge`) wrapping `moonrockz/eventing-jsonl` with `SingleLog` and `PerStream` layouts, `SyncPolicy`, `RecoveryPolicy` (`RepairTornTail` / `Strict`), lock timeout, and stale lock TTL.
- **`@moonrockz/eventing-sqlite@0.5.0`** — Node.js (`>=22.12.0`) SQLite (`@sqlite.org/sqlite-wasm@3.54.1-build1`) `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter (exports `.`, `./bridge`) wrapping `moonrockz/eventing-sqlite` for in-memory SQLite with automatic `MOONSQLITE_ENGINE` discovery, re-entrancy protection, typed `SqliteValue` / `SqliteRow` decoding, and synchronous atomic transactional inline projections (`withInlineProjection`).
- **Private MoonBit JS bridges (`bindings/js/`, `moonrockz/eventing-js-bridge`, `private = true`):** Externally tagged camelCase wire codecs (`wire/`, `indexeddb_wire/`, `jsonl_wire/`, `sqlite_wire/`), committed golden wire vectors (`bindings/js/wire/vectors.json` + `vectors_data.mbt`), QuickCheck wire property laws (`tests/ts-bridge-laws/`, `tests/ts-sqlite-bridge-laws/`), and `js`-only `foreign_library` entry packages (`core_bridge/`, `indexeddb/`, `jsonl/`, `sqlite/`).
- **Conformance, lockstep versioning, and npm release automation:** Shared four-store TypeScript `EventStore` conformance suite (`InMemoryEventStore`, `IndexedDbEventStore`, `JsonlEventStore`, `SqliteEventStore`), `DeciderRunner` / `CatchUpRunner` parity tests, Chromium Playwright browser tests (`sdks/ts/tests/`), lockstep version management across all MoonBit `moon.mod` and `sdks/ts/packages/*/package.json` manifests (including adapter `peerDependencies["@moonrockz/eventing"]` pins), `mise run {build,lint,test,pack}:ts`, CI `ci-ok` gates, and gated `publish_npm` tarball publication in `.github/workflows/release.yml`.
- **`moonrockz/eventing@0.5.0`**, **`moonrockz/eventing-sqlite@0.5.0`**, **`moonrockz/eventing-postgres@0.5.0`**, **`moonrockz/eventing-jsonl@0.5.0`**, and **`moonrockz/eventing-indexeddb@0.5.0`** — Version-aligned MoonBit workspace release preserving zero external dependencies and four-target portability (`wasm`, `wasm-gc`, `js`, `native`) on `moonrockz/eventing`.

### 🚀 Features

- *(ts)* Add TypeScript/npm SDK and MoonBit JS bridges ([#30](https://github.com/moonrockz/eventing/pull/30)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.4.0...v0.5.0




## [0.4.0] - 2026-12-09

Adds the opt-in browser / Web Platform IndexedDB adapter `moonrockz/eventing-indexeddb@0.4.0` alongside synced `0.4.0` releases of all workspace modules and the `0.4` versioned documentation site (`site-0.4.tar.gz`):

- **`moonrockz/eventing-indexeddb@0.4.0`** — Browser-native IndexedDB `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter with sequential declarative transactional inline projections and optional same-tab plus cross-tab `BroadcastChannel` notifications, passing the shared Phase 1 `EventStore` conformance suite.
  - **Pure four-target engine (`moonrockz/eventing-indexeddb/core`, `wasm`, `wasm-gc`, `js`, `native`):** Validated smart-constructor domain types (`IndexedDbName`, `ObjectStoreName`, `IndexedDbSchemaVersion`, `BroadcastChannelName`, `IdbDurability`, `ProjectionStoreSpec`, `IndexedDbConfig` with explicit `Clock`), lossless 8-byte big-endian 64-bit `Int64` keys, externally tagged wire/storage DTOs (`json` / `binary`), pure synchronous `IdbTxStep` transaction state machine, immutable `IndexedDbEngine::with_inline_projection`, open `IdbBackend` port, and deterministic `InMemoryIdbBackend`.
  - **Browser `js` runtime (`supported_targets = "js"`, `preferred_target = "js"`):** Zero Node.js or `process.env` imports, injectable `IdbEnvironment`, single-callback-chain `IDBTransaction` interpreter (zero mid-transaction `await`s), fail-closed `onupgradeneeded` `schema_format_version` guard, post-open drift checks, `BroadcastChannel` local fan-out + `unref()` + untrusted message parsing + `database` filtering, and `Explicit` / `VersionChange` / `Abnormal` close lifecycle verified on both `fake-indexeddb` and real headless Chromium Playwright E2E tests.
- **`moonrockz/eventing@0.4.0`**, **`moonrockz/eventing-sqlite@0.4.0`**, **`moonrockz/eventing-postgres@0.4.0`**, and **`moonrockz/eventing-jsonl@0.4.0`** — Version-aligned workspace release preserving zero external dependencies on `moonrockz/eventing`, plus updated Telescope docs and API pages covering all five published modules.

### 🚀 Features

- *(indexeddb)* Add moonrockz/eventing-indexeddb browser event store adapter ([#28](https://github.com/moonrockz/eventing/pull/28)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.3.0...v0.4.0




## [0.3.0] - 2026-12-09

Launches the official versioned documentation and landing site for Eventing for MoonBit at [moonrockz.github.io/eventing](https://moonrockz.github.io/eventing/), alongside synced `0.3.0` releases of all four workspace modules:

- **Versioned documentation and landing site (`site-0.3.tar.gz`):** Powered by `moonrockz/telescope@0.7.0` with Smithy light/dark theming, full `moon doc` API references for `moonrockz/eventing`, `moonrockz/eventing-sqlite`, `moonrockz/eventing-postgres`, and `moonrockz/eventing-jsonl`, user guides (Getting Started, Deciders/Views/Reactors, Storage Adapters, Architecture Overview), inline Mermaid diagrams, Shiki dual-theme highlighting, Playwright accessibility/browser smoke checks, and automated minor-line site archives (`v/0.3/`, `latest/`, and `next/`) attached to GitHub Releases.
- **`moonrockz/eventing@0.3.0`**, **`moonrockz/eventing-sqlite@0.3.0`**, **`moonrockz/eventing-postgres@0.3.0`**, and **`moonrockz/eventing-jsonl@0.3.0`:** Version-aligned workspace release preserving zero external dependencies and four-target portability (`wasm`, `wasm-gc`, `js`, `native`) on `moonrockz/eventing`.

### 🚀 Features

- *(site)* Add Telescope documentation and landing site ([#26](https://github.com/moonrockz/eventing/pull/26)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.2.0...v0.3.0




## [0.2.0] - 2026-12-08

Adds the opt-in append-only JSONL storage adapter `moonrockz/eventing-jsonl@0.2.0` alongside synced `0.2.0` releases of `moonrockz/eventing`, `moonrockz/eventing-sqlite`, and `moonrockz/eventing-postgres`:

- **`moonrockz/eventing-jsonl@0.2.0`** — Human- and git-readable append-only JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter with zero C stubs and zero database server dependencies, passing the shared Phase 1 `EventStore` conformance suite on both `SingleLog` (`events.jsonl`) and canonical `PerStream` (`streams/<SafeFileStem>.jsonl`) layouts.
  - **Pure four-target engine (`moonrockz/eventing-jsonl/core`, `wasm`, `wasm-gc`, `js`, `native`):** Validated configuration and filesystem domain types (`JsonlRootDir`, `LockTimeout`, `StaleLockTtl`, `JsonlConfig`, `SafeFileStem`, `FsPath`, `ByteOffset`, `ByteLength`, `BatchPosition`, `StoreManifest`), externally tagged JSON wire unions (`{"json": ...}` / `{"binary": {"content_type": ..., "data_base64": ...}}`), grouped `"batch": {"index", "size"}` framing, lossless 64-bit `Int64` JSON numbers, torn-tail vs. mid-file corruption scanner (`scan_log_bytes`), `manifest.json` layout/version guards, shared incremental byte-offset `LogIndex` with lazy range reads, open `JsonlFileSystem` port, and deterministic `InMemoryFileSystem`.
  - **Cross-platform OS runtime (`+native+wasm+js`):** Two-tier `@async.Mutex` + OS advisory `File::lock` on persistent `<root>/store.lock` via `moonbitlang/async/fs` on `native` and `wasm`; serialized ownership-safe `"wx"` lease lockfiles with dead-PID (`ESRCH`) and `StaleLockTtl` takeover via `node:fs/promises` on `js`; uniform 64 KiB streaming atomic torn-tail prefix repair under `RecoveryPolicy::RepairTornTail` (`Strict` rejects without modifying disk); and cross-process incremental tail synchronization.
- **`moonrockz/eventing@0.2.0`**, **`moonrockz/eventing-sqlite@0.2.0`**, and **`moonrockz/eventing-postgres@0.2.0`** — Version-aligned workspace release preserving zero external dependencies on `moonrockz/eventing`.

### 🚀 Features

- *(jsonl)* Add moonrockz/eventing-jsonl storage adapter ([#24](https://github.com/moonrockz/eventing/pull/24)) by @DamianReeves

**Full changelog**: https://github.com/moonrockz/eventing/compare/v0.1.0...v0.2.0



## [0.1.0] - 2026-12-07

Initial release of Eventing for MoonBit, shipping the pure four-target Event Sourcing core alongside opt-in embedded SQLite and Marten-inspired PostgreSQL storage adapters:

- **`moonrockz/eventing@0.1.0`** — Zero-dependency pure functional Event Sourcing core targeting `wasm`, `wasm-gc`, `js`, and `native`. Includes validated domain primitives (`StreamId`, `StreamType`, `StreamVersion`, `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, `BatchSize`, `ExpectedVersion`, `ReadDirection`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`, `ContentType`, `Timestamp`, `Clock`, `IdGenerator`, `EventMetadata`, `Payload`, `ProposedEvent`, `StoredEvent`), pure `Decider`, `View`, `Reactor`, and `Either` combinators, bidirectional `EventCodec` and ordered read-time `Upcaster` pipelines, async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits, deterministic `InMemoryEventStore` / `InMemoryCheckpointStore` / `InMemorySnapshotStore` (`moonrockz/eventing/memory`), `DeciderRunner` with optional snapshotting, Live (`project_stream`) and Checkpointed (`CatchUpRunner`) projection runners, a pure Given-When-Then BDD specification kit (`moonrockz/eventing/testing`), and a shared `EventStore` conformance suite.
- **`moonrockz/eventing-sqlite@0.1.0`** — Embedded SQLite storage adapter targeting `native` and `js` (`+native+js`), passing the shared Phase 1 `EventStore` conformance suite. Features `STRICT` schema bootstrap, WAL/file-backed and `:memory:` database configuration, FIFO connection serialization, `BEGIN IMMEDIATE` write transactions, SQLite extended error `code 2067` conflict/idempotency normalization, `SqliteCheckpointStore`, `SqliteSnapshotStore`, and scoped `SqliteTransaction` / `SqliteInlineProjection` hooks committed atomically with appends.
- **`moonrockz/eventing-postgres@0.1.0`** — Marten-inspired PostgreSQL storage and async coordination adapter (`+native+wasm` driver plus the pure four-target `moonrockz/eventing-postgres/sql` subpackage), verified against real PostgreSQL with `moonrockz/testcontainers-postgres` and passing the shared Phase 1 `EventStore` conformance suite. Includes validated configuration and DDL generation, JSONB `?` operator escaping (`??`, `??|`, `??&`), `PgSchemaBootstrap` with `pg_advisory_xact_lock`, single-roundtrip `PgEventStore` with `SQLSTATE 23505` / `ExpectedVersion::Any` race safety and lossless `\u0000` `'json_raw'` payload storage, `PgCheckpointStore`, `PgSnapshotStore`, transactional `PgTx` & `PgInlineProjection`, `SequenceGapTracker` using `pg_current_snapshot()`, dedicated-connection `PgNotificationListener` & `GapAwareCatchUp`, and dedicated-session `PgLeaderCoordinator` / typestate `PgLeaderLease`.

### 🚀 Features

- *(core)* Implement tracer bullet primitives, decider, and event store ([#4](https://github.com/moonrockz/eventing/pull/4)) by @DamianReeves
- *(core)* Add domain primitives, event envelopes, and explicit IdGenerator ([#5](https://github.com/moonrockz/eventing/pull/5)) by @DamianReeves
- *(core)* Add EventCodec and ordered Upcaster pipeline ([#7](https://github.com/moonrockz/eventing/pull/7)) by @DamianReeves
- *(store)* Complete EventStore, CheckpointStore, SnapshotStore contracts and in-memory stores ([#8](https://github.com/moonrockz/eventing/pull/8)) by @DamianReeves
- *(core)* Add Decider combinators, View, Reactor, and laws ([#6](https://github.com/moonrockz/eventing/pull/6)) by @DamianReeves
- *(core)* Add DeciderRunner and Live and Checkpointed projection runners ([#9](https://github.com/moonrockz/eventing/pull/9)) by @DamianReeves
- *(testing)* Add BDD specification kit, EventStore conformance suite, and archive add-eventing-core ([#10](https://github.com/moonrockz/eventing/pull/10)) by @DamianReeves
- *(sqlite)* Add eventing-sqlite tracer bullet and JS CI setup ([#12](https://github.com/moonrockz/eventing/pull/12)) by @DamianReeves
- *(postgres)* Scaffold eventing-postgres tracer bullet and test:docker CI ([#11](https://github.com/moonrockz/eventing/pull/11)) by @DamianReeves
- *(sqlite)* Add typed config, pragma setup, STRICT schema bootstrap, and FIFO close lifecycle ([#13](https://github.com/moonrockz/eventing/pull/13)) by @DamianReeves
- *(sqlite)* Complete durable SqliteEventStore appends, code 2067 normalization, idempotent retry, and reads ([#15](https://github.com/moonrockz/eventing/pull/15)) by @DamianReeves
- *(postgres)* Add pure config primitives, Marten DDL builder, JSONB escaper, and four-target laws ([#14](https://github.com/moonrockz/eventing/pull/14)) by @DamianReeves
- *(sqlite)* Add SqliteCheckpointStore, SqliteSnapshotStore, and inline projections ([#16](https://github.com/moonrockz/eventing/pull/16)) by @DamianReeves
- *(postgres)* Add idempotent schema bootstrap and durable PgEventStore ([#17](https://github.com/moonrockz/eventing/pull/17)) by @DamianReeves
- *(postgres)* Add PgCheckpointStore, PgSnapshotStore, and Phase 1 conformance wiring ([#19](https://github.com/moonrockz/eventing/pull/19)) by @DamianReeves
- *(postgres)* Add PgTx and inline transactional projections ([#20](https://github.com/moonrockz/eventing/pull/20)) by @DamianReeves
- *(postgres)* Add dedicated LISTEN/NOTIFY listener and gap-aware catch-up ([#21](https://github.com/moonrockz/eventing/pull/21)) by @DamianReeves
- *(postgres)* Add advisory lock leader coordination, docs, and archive change ([#22](https://github.com/moonrockz/eventing/pull/22)) by @DamianReeves

### 📚 Documentation

- *(openspec)* Propose add-eventing-core (Phase 1) ([#1](https://github.com/moonrockz/eventing/pull/1)) by @DamianReeves
- *(openspec)* Propose add-eventing-sqlite (Phase 2) ([#3](https://github.com/moonrockz/eventing/pull/3)) by @DamianReeves
- *(openspec)* Propose add-eventing-postgres (Phase 3) ([#2](https://github.com/moonrockz/eventing/pull/2)) by @DamianReeves

### 🧪 Testing

- *(sqlite)* Wire shared conformance suite, add acceptance suite, and archive add-eventing-sqlite ([#18](https://github.com/moonrockz/eventing/pull/18)) by @DamianReeves

### 🏗️ Build and CI

- Scaffold the moonrockz/eventing workspace by @DamianReeves


