# Proposal

## Why

Teams building backend, browser, and native applications in Scala 3 cannot currently consume `moonrockz/eventing` from Maven Central (`io.github.moonrockz.eventing`) or reuse its validated domain primitives, `Decider`/`View`/`Reactor` abstractions, and durable storage adapters (`eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) without writing custom JS or C-FFI bindings. Shipping an official cross-compiled Scala 3 SDK (`JVMPlatform`, `JSPlatform`, `NativePlatform`) backed by a pure zero-dependency Scala 3 core, the existing `bindings/js/` bundles on Scala.js, and a private native C-ABI bridge on JVM (JDK 22+ Panama FFM) and Scala Native gives Scala 3 teams identical wire semantics, optimistic concurrency behavior, and durable storage guarantees across all three runtimes.

## What Changes

- Add a private MoonBit native bridge workspace module `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`, excluded from mooncakes.io publication):
  - Pure four-target PostgreSQL wire codec package (`bindings/native/postgres_wire/`) reusing `moonrockz/eventing-js-bridge/wire`, `moonrockz/eventing-postgres/sql`, and `moonbitstack/moondb` externally tagged camelCase JSON DTOs (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success), plus native-only root-type mappers in `bindings/native/bridge/`, and extending `bindings/js/wire/vectors.json` (and synced `vectors_data.mbt`) with canonical PostgreSQL golden wire vectors.
  - One unified `native`-only `foreign_library` package (`bindings/native/bridge/`) compiling `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite` (with vendored `sqlite3.c`), and `moonrockz/eventing-postgres` into a single symbol-localized static archive (`libeventing_native.a` for Scala Native) and a symbol-filtered shared library (`libeventing_native.{so,dylib,dll}` for JVM Panama FFM), driven by a dedicated single-threaded MoonBit runtime actor using `@async.set_external_event_loop`, `@signal.set_global_cancellation_signals([])`, a non-panicking deadlock handler, per-session isolated event queues, a zero-upcall C ABI, and unified non-blocking `@async.Queue` coroutine suspension for both SQLite and PostgreSQL inline projections.
  - Four-target MoonBit wire round-trip and boundary property laws in `tests/scala-bridge-laws/` plus standalone C-host integration and `SIGTERM` signal tests.
- Generalize `scripts/validate-packages.mbtx` so no module under `pkgs/` may import any private module under `bindings/`, while keeping `bindings/native/` excluded from mooncakes publication.
- Add a cross-compiled `sbt` + `sbt-scalajs-crossproject` / `sbt-scala-native-crossproject` Scala 3 (`3.3.9` LTS) SDK workspace under `sdks/scala/` publishing under Maven group `io.github.moonrockz.eventing`:
  - `eventing-core` (`JVM`, `JS`, `Native`, zero third-party runtime dependencies, `--release 17` on JVM): `opaque type` smart constructors for all 15 primitives returning `Either[E, T]` (matching MoonBit's exact Unicode `White_Space` predicate), Scala 3 `enum` ADTs, immutable `IArray[Byte]` / copy-on-read `BinaryPayload`, zero-dependency RFC 8259 `JsonValue` (preserving exact numeric text `repr: Option[String]`) and canonical `WIRE_VERSION = 1` wire codecs, insertion-ordered immutable `EventMetadata`, `Decider`/`View`/`Reactor`/`EventCodec`/`Upcaster`/`SnapshotCodec`/`SnapshotPolicy`/`DeciderRunner`/`CatchUpRunner`/`projectStream`, `Clock`/`IdGenerator`, `scala.concurrent.Future` async store traits, and cross-platform `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore`.
  - `eventing-testing` (`JVM`, `JS`, `Native`, depends only on `eventing-core`): Given-When-Then BDD specification kit (`given`/`when`/`thenEvents`/`thenNoEvents`/`thenRejected`), `FakeClock` (`FakeClockError`), and `SequentialIdGenerator` (`SequentialIdGeneratorError`).
  - `eventing-native-runtime` (`JVM` JDK 22+ Panama FFM, `Native` Scala Native 0.5): unified native bridge client with per-session event queues (`open_session`/`close_session`), shared-owner `Cleaner` safety net, non-parasitic callback handoff, binary sidecar marshaling, strict UTF-8 encoding, and platform-specific native binary loading/linking.
  - `eventing-indexeddb` (`JS` only): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-indexeddb/bridge` for browser and Node.js (`fake-indexeddb`) with synchronous inline projections, `readProjection`, and `BroadcastChannel` subscriptions.
  - `eventing-jsonl` (`JS`, `JVM`, `Native`): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-jsonl/bridge` on Node.js and native bridge wrapper on JVM/Native (`SingleLog`/`PerStream`, sync/recovery policies, lock timeouts).
  - `eventing-sqlite` (`JS`, `JVM`, `Native`): Scala.js `@JSImport` wrapper over `@moonrockz/eventing-sqlite/bridge` (in-memory on Node.js with automatic `MOONSQLITE_ENGINE` resolution) and native bridge wrapper on JVM/Native (in-memory + file-backed WAL/Delete, all 12 `SqliteValue` variants, synchronous transactional inline projections backed by non-blocking MoonBit `@async.Queue` suspension with per-thread re-entrancy and stale-`tx` guards).
  - `eventing-postgres` (`JVM`, `Native`): native bridge wrapper over `moonrockz/eventing-postgres` exposing `PgConnectionConfig`, `PgPool`, `PgEventStore`, `PgCheckpointStore`, `PgSnapshotStore`, FIFO-serialized asynchronous transactional `PgTx` and `PgInlineProjection`, `PgNotificationListener`, `PgLeaderCoordinator`/`PgLeaderLease`, and `GapAwareCatchUp` (pure Scala `SequenceGapTracker` over single-roundtrip `OP_PG_READ_ALL_WITH_SNAPSHOT`).
- Add a shared cross-platform Scala `EventStore` conformance suite, `DeciderRunner`/`CatchUpRunner` parity suite, cross-implementation MoonBit primitive parity suite, and golden wire vector parity suite under `sdks/scala/modules/conformance/` verifying every adapter on its supported targets (including real PostgreSQL Docker tests on JVM and Scala Native).
- Extend `scripts/versions.mbtx` (lockstep `sdks/scala/version.sbt`), `scripts/release.mbtx`, and add `scripts/scala.mbtx` (with unit tests) plus Windows-safe executable `mise` file tasks (`.config/mise/tasks/{build,lint,test,pack}/scala` and `.config/mise/tasks/release/publish-maven`), pinned `java` and `sbt` in `.config/mise/config.toml`, CI jobs in `.github/workflows/ci.yml` (`ci-ok`), and gated Sonatype Central Portal publication (`publish_maven`, default `false`, via `publishSigned; sonaRelease`) with per-platform native runtime smoke tests in `.github/workflows/release.yml`.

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

- `scala-native-bridge`: Private MoonBit native C-ABI `foreign_library` module (`bindings/native/`, `moonrockz/eventing-native-bridge`) providing four-target PostgreSQL wire codecs, canonical PostgreSQL golden wire vectors, a single unified symbol-filtered static/shared native library (`libeventing_native.{a,so,dylib,dll}`), a dedicated single-threaded MoonBit async runtime actor driven by `@async.set_external_event_loop` with disabled signal hijacking and per-session zero-upcall event queues, bridge-level error envelopes, and unified non-blocking `@async.Queue` coroutine suspension for both SQLite and PostgreSQL inline projections without modifying `pkgs/eventing/` zero-dependency guarantees.
- `scala-core-sdk`: Cross-compiled zero-dependency Scala 3 core (`eventing-core`) and BDD testing (`eventing-testing`) artifacts under Maven group `io.github.moonrockz.eventing` (`JVM`, `JS`, `Native`) exposing `opaque type` smart constructors returning `Either[E, T]` (matching MoonBit Unicode `White_Space`), Scala 3 `enum` ADTs, immutable `IArray[Byte]` payloads, insertion-ordered `EventMetadata`, zero-dependency RFC 8259 JSON (preserving numeric `repr`) and `WIRE_VERSION = 1` wire codecs, pure functional Event Sourcing abstractions, `scala.concurrent.Future` store traits, cross-platform in-memory stores, and the Given-When-Then testing kit (`FakeClockError`, `SequentialIdGeneratorError`).
- `scala-storage-adapters`: Opt-in Scala 3 storage adapter artifacts (`eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) across their supported Scala.js, JVM (JDK 22+ Panama FFM), and Scala Native 0.5 targets, the shared cross-platform Scala `EventStore` conformance and MoonBit parity suites, lockstep workspace versioning, `mise` automation tasks, and CI/Sonatype Central Portal release workflows with four-platform native smoke tests.

### Modified Capabilities

None. Existing MoonBit library specs, `ts-js-bridge`, `ts-npm-sdk`, `ts-storage-adapters`, and `docs-site` requirements do not change.

## Tracking

- Epic: `eventing-97m` (`add-scala-sdk: Cross-platform Scala 3 SDK (JVM, Scala.js, Scala Native)`)
- Child beads: `eventing-97m.1` (Group 1), `eventing-97m.2` (Group 2), `eventing-97m.3` (Group 3), `eventing-97m.4` (Group 4), `eventing-97m.5` (Group 5), `eventing-97m.6` (Group 6).

## Impact

- **Affected existing MoonBit modules:**
  - `pkgs/eventing` (`moonrockz/eventing`): **Unchanged.** Zero external dependencies and four-target (`wasm`, `wasm-gc`, `js`, `native`) support are strictly preserved.
  - `pkgs/eventing-indexeddb`, `pkgs/eventing-jsonl`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`: **Unchanged** (consumed read-only by `bindings/native/` and `bindings/js/`).
  - `bindings/js/wire/`: `vectors.json` (and regenerated `vectors_data.mbt`) extended non-breakingly with a top-level `"postgres"` golden vector section; all existing `WIRE_VERSION = 1` codecs and JS bridge exports remain unchanged.
  - Workspace root (`moon.work`): Adds `"./bindings/native"`.
- **New private MoonBit module & tests:** `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`, excluded from mooncakes publication) and `tests/scala-bridge-laws/`.
- **New Scala 3 workspace & artifacts (`io.github.moonrockz.eventing`):** `sdks/scala/` (`eventing-core`, `eventing-testing`, `eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`, and `conformance`).
- **Tooling, docs, CI, and Release:** `.config/mise/config.toml` (pin `java` and `sbt`), `scripts/validate-packages.mbtx`, `scripts/versions.mbtx`, `scripts/release.mbtx`, `scripts/scala.mbtx`, `.config/mise/tasks/{build,lint,test,pack}/scala`, `.config/mise/tasks/release/publish-maven`, `.github/workflows/ci.yml` (`ci-ok`), `.github/workflows/release.yml`, `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, `.agents/skills/test-director/SKILL.md`, and `.agents/skills/release-manager/SKILL.md`.
