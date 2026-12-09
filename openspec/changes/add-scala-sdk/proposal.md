# Proposal

## Why

Teams building backend, browser, and native applications in Scala 3 cannot currently consume `moonrockz/eventing` from Maven Central (`io.github.moonrockz.eventing`) or reuse its validated domain primitives, `Decider`/`View`/`Reactor` abstractions, and durable storage adapters (`eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) without writing custom JS or C-FFI bindings. Shipping an official cross-compiled Scala 3 SDK (`JVMPlatform`, `JSPlatform`, `NativePlatform`) backed by a pure zero-dependency Scala 3 core, the existing `bindings/js/` bundles on Scala.js, and a private native C-ABI bridge on JVM (JDK 22+ Panama FFM) and Scala Native gives Scala 3 teams identical wire semantics, optimistic concurrency behavior, and durable storage guarantees across all three runtimes.

## What Changes

- Add a private MoonBit native bridge workspace module `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`, excluded from mooncakes.io publication):
  - Pure four-target PostgreSQL wire codec package (`bindings/native/postgres_wire/`) reusing `moonrockz/eventing-js-bridge/wire` externally tagged camelCase JSON DTOs (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success) and extending `bindings/js/wire/vectors.json` (and synced `vectors_data.mbt`) with canonical PostgreSQL golden wire vectors.
  - One unified `native`-only `foreign_library` package (`bindings/native/bridge/`) compiling `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite` (with vendored `sqlite3.c`), and `moonrockz/eventing-postgres` into a single static archive (`libeventing_native.a` for Scala Native) and a symbol-filtered shared library (`libeventing_native.{so,dylib,dll}` for JVM Panama FFM), driven by a dedicated single-threaded MoonBit runtime actor with a zero-upcall event-queue C ABI.
  - Four-target MoonBit wire round-trip and boundary property laws in `tests/scala-bridge-laws/` plus native C-ABI integration tests.
- Generalize `scripts/validate-packages.mbtx` so no module under `pkgs/` may import any private module under `bindings/`, while keeping `bindings/native/` excluded from mooncakes publication.
- Add a cross-compiled `sbt` + `sbt-crossproject` Scala 3 (`3.3.9` LTS) SDK workspace under `sdks/scala/` publishing under Maven group `io.github.moonrockz.eventing`:
  - `eventing-core` (`JVM`, `JS`, `Native`, zero third-party runtime dependencies, `--release 17` on JVM): `opaque type` smart constructors for all 15 primitives returning `Either[E, T]`, Scala 3 `enum` ADTs, immutable `IArray[Byte]` / copy-on-read `BinaryPayload`, zero-dependency RFC 8259 `JsonValue` and canonical `WIRE_VERSION = 1` wire codecs, immutable `Map`-backed `EventMetadata`, `Decider`/`View`/`Reactor`/`EventCodec`/`Upcaster`/`SnapshotCodec`/`SnapshotPolicy`/`DeciderRunner`/`CatchUpRunner`/`projectStream`, `Clock`/`IdGenerator`, `scala.concurrent.Future` async store traits, and cross-platform `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore`.
  - `eventing-testing` (`JVM`, `JS`, `Native`, depends only on `eventing-core`): Given-When-Then BDD specification kit (`given`/`when`/`thenEvents`/`thenNoEvents`/`thenRejected`), `FakeClock`, and `SequentialIdGenerator`.
  - `eventing-native-runtime` (`JVM` JDK 22+ Panama FFM, `Native` Scala Native 0.5): unified native bridge client, handle registry with `Cleaner` safety net, zero-upcall dispatcher thread, binary sidecar marshaling, and platform-specific native binary loading/linking.
  - `eventing-indexeddb` (`JS` only): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-indexeddb/bridge` for browser and Node.js (`fake-indexeddb`) with synchronous inline projections, `readProjection`, and `BroadcastChannel` subscriptions.
  - `eventing-jsonl` (`JS`, `JVM`, `Native`): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-jsonl/bridge` on Node.js and native bridge wrapper on JVM/Native (`SingleLog`/`PerStream`, sync/recovery policies, lock timeouts).
  - `eventing-sqlite` (`JS`, `JVM`, `Native`): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-sqlite/bridge` (in-memory on Node.js with automatic `MOONSQLITE_ENGINE` resolution) and native bridge wrapper on JVM/Native (in-memory + file-backed WAL/Delete, all 12 `SqliteValue` variants, synchronous transactional inline projections with re-entrancy and stale-`tx` guards).
  - `eventing-postgres` (`JVM`, `Native`): native bridge wrapper over `moonrockz/eventing-postgres` exposing `PgConnectionConfig`, `PgPool`, `PgEventStore`, `PgCheckpointStore`, `PgSnapshotStore`, asynchronous transactional `PgTx` and `PgInlineProjection`, `PgNotificationListener`, `PgLeaderCoordinator`/`PgLeaderLease`, and `GapAwareCatchUp`.
- Add a shared cross-platform Scala `EventStore` conformance suite, `DeciderRunner`/`CatchUpRunner` parity suite, and golden wire vector parity suite under `sdks/scala/modules/conformance/` verifying every adapter on its supported targets (including real PostgreSQL Docker tests on JVM and Scala Native).
- Extend `scripts/versions.mbtx` (lockstep Scala SDK version file and `sdks/scala/js-deps/package.json` pins), `scripts/release.mbtx`, and add `scripts/scala.mbtx` (with unit tests) plus Windows-safe executable `mise` file tasks (`.config/mise/tasks/{build,lint,test,pack}/scala` and `.config/mise/tasks/release/publish-maven`), pinned `java` and `sbt` in `.config/mise/config.toml`, CI jobs in `.github/workflows/ci.yml` (`ci-ok`), and gated Sonatype Central Portal publication (`publish_maven`, default `false`) in `.github/workflows/release.yml`.

### Out of Scope

- Optional effect-system and actor integration modules (`cats-effect`, `zio`, `pekko` / `pekko-persistence`) — planned as follow-up changes built on top of the zero-dependency `eventing-core` API.
- Scala 2.13 cross-compilation (this SDK targets Scala 3 LTS `3.3.x` only).
- PostgreSQL on Scala.js (`moonrockz/eventing-postgres` targets `+native+wasm` only).
- File-backed or OPFS SQLite on Scala.js (`moonrockz/eventing-sqlite` supports in-memory storage on `js` only).
- IndexedDB on JVM or Scala Native (browser/Web Platform API only).
- Separate `sbt-eventing-native` auto-plugin publication (static archive extraction is documented as an `sbt` helper snippet in this change and can become a plugin in a follow-up if needed).
- Documentation site (`apps/site/`) redesign for multi-language API docs (each Scala module ships Scaladoc and a `README.md`; site navigation updates follow separately).

## Capabilities

### New Capabilities

- `scala-native-bridge`: Private MoonBit native C-ABI `foreign_library` module (`bindings/native/`, `moonrockz/eventing-native-bridge`) providing four-target PostgreSQL wire codecs, canonical PostgreSQL golden wire vectors, a single unified static/shared native library (`libeventing_native.{a,so,dylib,dll}`) with exported-symbol filtering, a dedicated single-threaded MoonBit async runtime actor with zero-upcall event-queue C ABI, synchronous SQLite `TxOp` dispatch, and non-blocking asynchronous PostgreSQL `PgTx` suspension without modifying `pkgs/eventing/` zero-dependency guarantees.
- `scala-core-sdk`: Cross-compiled zero-dependency Scala 3 core (`eventing-core`) and BDD testing (`eventing-testing`) artifacts under Maven group `io.github.moonrockz.eventing` (`JVM`, `JS`, `Native`) exposing `opaque type` smart constructors returning `Either[E, T]`, Scala 3 `enum` ADTs, immutable `IArray[Byte]` payloads, zero-dependency RFC 8259 JSON and `WIRE_VERSION = 1` wire codecs, pure functional Event Sourcing abstractions, `scala.concurrent.Future` store traits, cross-platform in-memory stores, and the Given-When-Then testing kit.
- `scala-storage-adapters`: Opt-in Scala 3 storage adapter artifacts (`eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) across their supported Scala.js, JVM (JDK 22+ Panama FFM), and Scala Native 0.5 targets, the shared cross-platform Scala `EventStore` conformance and parity suites, lockstep workspace versioning, `mise` automation tasks, and CI/Sonatype Central Portal release workflows.

### Modified Capabilities

None. Existing MoonBit library specs, `ts-js-bridge`, `ts-npm-sdk`, `ts-storage-adapters`, and `docs-site` requirements do not change.

## Tracking

- Owning Beads epic and child beads will be created after design review and owner approval, and recorded on the `Bead:` lines in `tasks.md`.

## Impact

- **Affected existing MoonBit modules:**
  - `pkgs/eventing` (`moonrockz/eventing`): **Unchanged.** Zero external dependencies and four-target (`wasm`, `wasm-gc`, `js`, `native`) support are strictly preserved.
  - `pkgs/eventing-indexeddb`, `pkgs/eventing-jsonl`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`: **Unchanged** (consumed read-only by `bindings/native/` and `bindings/js/`).
  - `bindings/js/wire/`: `vectors.json` (and regenerated `vectors_data.mbt`) extended non-breakingly with a top-level `"postgres"` golden vector section; all existing `WIRE_VERSION = 1` codecs and JS bridge exports remain unchanged.
  - Workspace root (`moon.work`): Adds `"./bindings/native"`.
- **New private MoonBit module & tests:** `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`, excluded from mooncakes publication) and `tests/scala-bridge-laws/`.
- **New Scala 3 workspace & artifacts (`io.github.moonrockz.eventing`):** `sdks/scala/` (`eventing-core`, `eventing-testing`, `eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`, and `conformance`).
- **Tooling, docs, CI, and Release:** `.config/mise/config.toml` (pin `java` and `sbt`), `scripts/validate-packages.mbtx`, `scripts/versions.mbtx`, `scripts/release.mbtx`, `scripts/scala.mbtx`, `.config/mise/tasks/{build,lint,test,pack}/scala`, `.config/mise/tasks/release/publish-maven`, `.github/workflows/ci.yml` (`ci-ok`), `.github/workflows/release.yml`, `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, `.agents/skills/test-director/SKILL.md`, and `.agents/skills/release-manager/SKILL.md`.
