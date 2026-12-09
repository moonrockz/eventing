# Proposal

## Why

Teams building browser, edge, and Node.js applications in TypeScript cannot currently install `moonrockz/eventing` from npm or consume its validated domain primitives, `Decider`/`View`/`Reactor` abstractions, and durable storage adapters (`eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`) without writing custom MoonBit FFI glue. Shipping an official set of `@moonrockz/*` npm packages backed directly by MoonBit `foreign_library` JS bundles gives TypeScript callers the exact same domain invariants, optimistic concurrency semantics, and storage behavior already proven by MoonBit conformance tests, while also providing stable `./bridge` JS bundles that Scala.js will reuse in the follow-up Scala SDK change.

## What Changes

- Add a private MoonBit workspace module `bindings/js/` (`moonrockz/eventing-js-bridge`, `private = true`, `preferred_target = "js"`, excluded from mooncakes.io publication) containing:
  - Pure four-target wire codec packages (`bindings/js/wire/`, `bindings/js/indexeddb_wire/`, `bindings/js/jsonl_wire/`) and a `+native+js` SQLite wire codec package (`bindings/js/sqlite_wire/`) using externally tagged camelCase JSON DTOs (`{"variant": {}}` for unit variants) and binary sidecar buffers.
  - Four `js`-only `foreign_library` entry packages (`bindings/js/core_bridge/`, `bindings/js/indexeddb/`, `bindings/js/jsonl/`, `bindings/js/sqlite/`) using `#export_name`, kind-tagged handles, try/catch JS callback trampolines, and non-raising `BridgeReply` envelopes (with `sqlite` emitting `.cjs` for `moonbitstack/moonsqlite` compatibility).
  - Four-target MoonBit wire round-trip and boundary property laws in `tests/ts-bridge-laws/` plus committed golden wire vectors (`bindings/js/wire/vectors.json` mirrored in `bindings/js/wire/vectors_data.mbt`) consumed by both MoonBit and TypeScript tests.
- Add four ESM-only TypeScript npm packages under `sdks/ts/packages/` (managed with `bun@1.4.5` + committed `sdks/ts/bun.lock`, tested with `node --test`, packed and verified with `npm pack`):
  - `@moonrockz/eventing` (zero runtime dependencies, subpath exports `.`, `./memory`, `./testing`, `./bridge`) providing opaque branded domain types with smart constructors returning externally tagged `Result<T, E>`, `bigint` 64-bit integer safety, immutable `BinaryPayload` and `JsonValue` boundaries, null-safe `EventMetadata`, typed `Decider`/`View`/`Reactor`/`EventCodec`/`Upcaster`/`SnapshotCodec`/`DeciderRunner`/`CatchUpRunner`/`projectStream`, in-memory stores, and the Given-When-Then BDD kit.
  - `@moonrockz/eventing-indexeddb` (`peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`) wrapping `moonrockz/eventing-indexeddb` with typed config/value smart constructors, `IdbEnvironment`, synchronous inline projections, `readProjection`, and `BroadcastChannel` cross-tab notifications (verified on `fake-indexeddb` and real Chromium Playwright).
  - `@moonrockz/eventing-jsonl` (`peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`) wrapping `moonrockz/eventing-jsonl` for Node.js (`SingleLog` and `PerStream` layouts, `RepairTornTail`/`Strict` recovery, sync policies, lock timeout, and stale lock TTL).
  - `@moonrockz/eventing-sqlite` (`peerDependencies` pins on `@moonrockz/eventing` and `@sqlite.org/sqlite-wasm@3.54.1-build1`, exports `.`, `./bridge`) wrapping `moonrockz/eventing-sqlite` for Node.js in-memory SQLite with automatic engine path resolution, re-entrancy protection, full 12-variant `SqliteValue` and `SqliteRow` decoding, and synchronous transactional inline projections.
- Add a shared TypeScript `EventStore` conformance suite and `DeciderRunner`/`CatchUpRunner` parity suite under `sdks/ts/tests/` running across `InMemoryEventStore`, `IndexedDbEventStore`, `JsonlEventStore`, and `SqliteEventStore`.
- Extend `scripts/validate-packages.mbtx` (`bindings/` root, `private = true`, and import-direction rules), `scripts/versions.mbtx` (lockstep npm `package.json` versions and `peerDependencies["@moonrockz/eventing"]` pins), `scripts/release.mbtx` (lockfile refresh in `release:prepare` and npm notes/status), and add `scripts/ts.mbtx` (with unit tests) plus Windows-safe executable `mise` file tasks (`.config/mise/tasks/{build,lint,test,pack}/ts` and `.config/mise/tasks/release/publish-npm`).
- Wire TypeScript build, lint, conformance, Chromium browser verification, and isolated tarball installation into `.github/workflows/ci.yml` (`ci-ok`) and `.github/workflows/release.yml` (dedicated `npm` validation job + gated `publish_npm` publication of the exact validated `.tgz` tarballs).

### Out of Scope

- Scala 3 SDKs (Scala.js, Scala Native, and Scala 3 JVM via Panama FFM under Maven group `io.github.moonrockz.eventing`) — planned as the follow-up change `add-scala-sdk` reusing the `./bridge` bundles and golden vectors from this change.
- Native C-ABI `foreign_library` bindings (`libeventing_ffi.a` / `.so` / `.dylib` / `.dll`).
- PostgreSQL JS transport (`moonrockz/eventing-postgres` currently targets `+native+wasm` only).
- File-backed or OPFS SQLite on `js` (`moonrockz/eventing-sqlite` supports in-memory storage on `js` only).
- Windows CI runner leg for TypeScript (covered on Linux in this change; Windows native MoonBit CI remains unchanged).
- Documentation site (`apps/site/`) redesign for multi-language API docs (each npm package ships its own `README.md`; site navigation updates follow once both TypeScript and Scala SDKs ship).

## Capabilities

### New Capabilities

- `ts-js-bridge`: Private MoonBit JS `foreign_library` bridge module (`bindings/js/`) providing externally tagged camelCase wire codecs, golden wire vectors, kind-tagged handles, guarded JS callback trampolines, defensive byte/integer validation inside MoonBit, and non-raising `BridgeReply` entry points for `eventing`, `eventing-indexeddb`, `eventing-jsonl`, and `eventing-sqlite` without modifying `pkgs/eventing/` zero-dependency guarantees.
- `ts-npm-sdk`: TypeScript core npm package `@moonrockz/eventing` (`.`, `./memory`, `./testing`, `./bridge`) exposing strict opaque domain types, smart constructors returning externally tagged `Result<T, E>`, `bigint` 64-bit integer safety, immutable payload and metadata values, typed functional primitives (`Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotPolicy`, `DeciderRunner`, `CatchUpRunner`), in-memory stores, and BDD testing helpers.
- `ts-storage-adapters`: TypeScript npm storage adapter packages (`@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, `@moonrockz/eventing-sqlite`), shared TypeScript `EventStore` conformance suite, Chromium browser verification, lockstep workspace versioning, and CI/release npm packaging integration.

### Modified Capabilities

None. Existing MoonBit library specs and `docs-site` requirements do not change.

## Tracking

- Owning Beads epic: `eventing-8p0`
- Child beads: `eventing-8p0.1` (Group 1), `eventing-8p0.2` (Group 2), `eventing-8p0.3` (Group 3), `eventing-8p0.4` (Group 4), `eventing-8p0.5` (Group 5)

## Impact

- **Affected existing MoonBit modules:**
  - `pkgs/eventing` (`moonrockz/eventing`): **Unchanged.** Zero external dependencies and four-target (`wasm`, `wasm-gc`, `js`, `native`) support are strictly preserved.
  - `pkgs/eventing-indexeddb`, `pkgs/eventing-jsonl`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`: **Unchanged** (consumed read-only by `bindings/js/`).
  - Workspace root (`moon.work`): Adds `"./bindings/js"`.
- **New private MoonBit module & tests:** `bindings/js/` (`moonrockz/eventing-js-bridge`, `private = true`, `preferred_target = "js"`, excluded from mooncakes publication) and `tests/ts-bridge-laws/`.
- **New TypeScript packages and tests:** `sdks/ts/` (`packages/eventing`, `packages/eventing-indexeddb`, `packages/eventing-jsonl`, `packages/eventing-sqlite`, `tests/`).
- **Tooling, docs, CI, and Release:** `scripts/validate-packages.mbtx`, `scripts/versions.mbtx`, `scripts/release.mbtx`, `scripts/ts.mbtx`, `.config/mise/tasks/{build,lint,test,pack}/ts`, `.config/mise/tasks/release/publish-npm`, `.github/workflows/ci.yml` (`ci-ok`), `.github/workflows/release.yml`, `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, `.agents/skills/test-director/SKILL.md`, and `.agents/skills/release-manager/SKILL.md`.
