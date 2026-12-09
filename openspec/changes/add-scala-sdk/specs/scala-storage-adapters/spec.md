# scala-storage-adapters Specification

## Purpose

Defines the opt-in Scala 3 storage adapter artifacts (`eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) under Maven group `io.github.moonrockz.eventing` across Scala.js, JVM (JDK 22+ Panama FFM), and Scala Native 0.5, the shared cross-platform Scala `EventStore` conformance suite, lockstep workspace versioning, `mise` automation tasks, and CI and Sonatype Central Portal release workflows.

## ADDED Requirements

### Requirement: Native runtime module for JVM Panama FFM and Scala Native
`eventing-native-runtime` SHALL support `JVMPlatform` (bytecode `--release 22` using `java.lang.foreign.*` Panama FFM) and `NativePlatform` (Scala Native `0.5.x` C-FFI with `@blocking` event polling). On JVM it SHALL load `libeventing_native.{so,dylib,dll}` from `EVENTING_NATIVE_LIB` / `-Deventing.native.lib` or classpath resources with SHA-256 verification and register a `Cleaner` safety net for unclosed handles.

#### Scenario: JVM Panama FFM and Scala Native load the unified native library and reject wire mismatch
- **WHEN** a JVM (JDK 22+) or Scala Native caller initializes `eventing-native-runtime` and invokes store operations
- **THEN** the runtime starts the single MoonBit actor thread once, verifies `wireVersion == 1`, dispatches concurrent `Future` replies without deadlocking, and returns a typed `StorageError` if native library loading fails or `wireVersion` mismatches

### Requirement: IndexedDB Scala.js adapter backed by the JS bridge
`eventing-indexeddb` (`JSPlatform` only) SHALL bind `@moonrockz/eventing-indexeddb/bridge` via `@JSImport` with zero Node.js imports, verify `wireVersion == 1`, and expose typed smart constructors (`IndexedDbSchemaVersion`, `IndexedDbName`, `ObjectStoreName`, `BroadcastChannelName`), `IdbEnvironment`, `IndexedDbStore.open`, immutable `withInlineProjection`, `readProjection`, `subscribe`, `close`, `isClosed`, and `closeReason`.

#### Scenario: IndexedDB Scala.js adapter runs inline projections, subscriptions, and unavailable environment handling
- **WHEN** Scala.js tests open `IndexedDbStore` with `fake-indexeddb` (and with `IdbEnvironment.unavailable`) and append events with sequential synchronous inline projections
- **THEN** `unavailable` resolves to `Left(IndexedDbOpenError.Unavailable(_))`, sequential inline projections observe prior writes within the same transaction, `readProjection` returns committed values, and throwing projection callbacks abort cleanly leaving the store usable

### Requirement: JSONL Scala adapter across Scala.js Node.js, JVM, and Scala Native
`eventing-jsonl` (`JSPlatform`, `JVMPlatform`, `NativePlatform`) SHALL delegate to `@moonrockz/eventing-jsonl/bridge` on Scala.js (Node.js `>=22.12.0`) and `bindings/native/` on JVM and Scala Native. It SHALL expose `JsonlRootDir`, `LockTimeout`, `StaleLockTtl`, `JsonlLayout` (`SingleLog`, `PerStream`), `SyncPolicy`, `RecoveryPolicy`, `JsonlConfig`, `JsonlStore.open`, store views, `isClosed`, and `close`.

#### Scenario: JSONL Scala adapter persists across close and reopen on all three platforms
- **WHEN** Scala.js (Node.js), JVM, and Scala Native callers append JSON and binary events, save checkpoints and snapshots, close `JsonlStore`, and reopen the same directory in `SingleLog` and `PerStream` layouts
- **THEN** all events, checkpoints, and snapshots read back with identical stream versions, global positions, and binary bytes

### Requirement: SQLite Scala adapter across Scala.js Node.js, JVM, and Scala Native
`eventing-sqlite` (`JSPlatform`, `JVMPlatform`, `NativePlatform`) SHALL bind `@moonrockz/eventing-sqlite/bridge` on Scala.js (auto-resolving `@sqlite.org/sqlite-wasm` when `MOONSQLITE_ENGINE` is unset; in-memory only) and `bindings/native/` on JVM and Scala Native (supporting both in-memory and file-backed `Wal`/`Delete` journals). It SHALL expose all 12 `SqliteValue` variants, `SqliteRow`, and synchronous transactional inline projections with re-entrancy and stale-`tx` guards.

#### Scenario: SQLite Scala adapter runs atomic inline projections and enforces platform storage boundaries
- **WHEN** JVM and Scala Native callers open file-backed WAL and in-memory SQLite stores with synchronous inline projections, and a Scala.js caller opens an in-memory store and a file-backed config
- **THEN** file-backed stores persist across reopen on JVM and Native, Scala.js rejects file configs with `Left(SqliteOpenError.UnsupportedTargetStorage("js", _))`, and re-entrant, throwing, or stale-`tx` projection calls roll back cleanly with `Left(EventStoreError.StorageError(_))`

### Requirement: PostgreSQL Scala adapter for JVM and Scala Native
`eventing-postgres` (`JVMPlatform`, `NativePlatform`) SHALL delegate to `bindings/native/` (`moonrockz/eventing-postgres`) and expose `PgConnectionConfig`, `PoolConfig`, `PgStoreConfig`, `PgPool`, `PgEventStore` (including `archiveStream`, `isStreamArchived`, `withTransaction`, and async `PgInlineProjection`), `PgCheckpointStore`, `PgSnapshotStore`, `PgNotificationListener`, `PgLeaderCoordinator`/`PgLeaderLease`, and `GapAwareCatchUp`.

#### Scenario: PostgreSQL Scala adapter runs transactions, inline projections, LISTEN/NOTIFY, leases, and gap catch-up against real PostgreSQL
- **WHEN** JVM and Scala Native Docker integration tests execute against a real PostgreSQL container (`EVENTING_REQUIRE_DOCKER=true` in CI)
- **THEN** `PgEventStore` passes the full Scala conformance suite, async `PgInlineProjection` commits or rolls back atomically with appended events, `PgNotificationListener` receives commit notifications, `PgLeaderCoordinator` enforces mutual exclusion, and `GapAwareCatchUp` holds and resolves sequence gaps

### Requirement: Fail-closed serialized Clock.custom writes across all durable Scala adapters
Every durable Scala adapter (`eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) SHALL serialize clock-reading writes (`append` and `checkpointStore.save`) per store handle when configured with `Clock.custom(fn)`. The adapter SHALL sample `fn()` before crossing FFI and SHALL return `Left(EventStoreError.StorageError(_))` without invoking MoonBit if `fn()` throws.

#### Scenario: Concurrent Clock.custom writes stamp distinct timestamps and throwing clocks fail closed
- **WHEN** two concurrent `append` calls and a `checkpointStore.save` execute under an incrementing `Clock.custom`, and another write runs under a throwing `Clock.custom`
- **THEN** each concurrent write records its own sampled timestamp without racing, and the throwing clock resolves to `Left(EventStoreError.StorageError(_))` without persisting any event

### Requirement: Shared cross-platform Scala EventStore conformance suite
`sdks/scala/modules/conformance/` SHALL run one shared Scala `EventStore` conformance suite covering append ordering, optimistic concurrency (`Any`, `NoStream`, `StreamExists`, `Exact`), idempotent duplicate event IDs, forward and backward stream reads, global `readAll` pagination and `streamType` filtering, binary/JSON immutability, checkpoints, and snapshots across every store supported on each target.

#### Scenario: Every Scala store passes the identical conformance suite on its supported targets
- **WHEN** `mise run test:scala` executes the Scala conformance suite across JVM, Scala.js, and Scala Native (including Docker PostgreSQL when available or required)
- **THEN** `InMemoryEventStore` (JVM/JS/Native), `IndexedDbEventStore` (JS), `JsonlEventStore` (JS/JVM/Native), `SqliteEventStore` (JS/JVM/Native), and `PgEventStore` (JVM/Native) pass every conformance case with zero skipped required adapters

### Requirement: Lockstep workspace versioning and mise Scala automation
`scripts/versions.mbtx` SHALL check and update `sdks/scala/version.sbt` and `sdks/scala/js-deps/package.json` `@moonrockz/*` pins in lockstep with `moon.mod`. Windows-safe executable `mise` tasks (`build:scala`, `lint:scala`, `test:scala`, `pack:scala`, `release:publish-maven`) SHALL delegate to tested `scripts/scala.mbtx`.

#### Scenario: Version check detects Scala drift and versions set updates manifests in lockstep
- **WHEN** `versions.mbtx check` runs against a drifted `sdks/scala/version.sbt` or `sdks/scala/js-deps/package.json`, or `versions.mbtx set X.Y.Z` runs
- **THEN** `check` exits non-zero naming the mismatched file, and `set` updates both Scala version files to `X.Y.Z` in lockstep with `moon.mod`

### Requirement: CI verification and gated Sonatype Central Portal release
`.github/workflows/ci.yml` SHALL require Scala build, lint, conformance, PostgreSQL Docker tests, and isolated local packaging inside `ci-ok`. `.github/workflows/release.yml` SHALL build four-platform native libraries and validate local Maven artifacts on every dry-run and release, and SHALL publish to Sonatype Central Portal only when `dry_run` is false and `publish_maven` is true.

#### Scenario: Local Maven artifacts resolve in an isolated consumer and dry-run publishes nothing
- **WHEN** `mise run pack:scala` runs `sbt publishLocal` and compiles and runs an isolated external sbt consumer project across JVM, Scala.js, and Scala Native, or `release.yml` runs with `dry_run=true`
- **THEN** the isolated consumer resolves every `io.github.moonrockz.eventing` artifact locally with zero remote Maven Central fetches for `io.github.moonrockz.eventing`, passes runtime smoke tests, and dry-run validates artifacts without publishing to Sonatype Central Portal
