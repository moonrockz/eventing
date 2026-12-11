# scala-storage-adapters Specification

## Purpose

Defines the opt-in Scala 3 storage adapter artifacts (`eventing-native-runtime`, `eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) under Maven group `io.github.moonrockz.eventing` across Scala.js, JVM (JDK 22+ Panama FFM), and Scala Native 0.5, the shared cross-platform Scala `EventStore` conformance suite, lockstep workspace versioning, `mise` automation tasks, and CI and Sonatype Central Portal release workflows.

## ADDED Requirements

### Requirement: Native runtime session dispatch and resource safety
`eventing-native-runtime` SHALL support `JVMPlatform` (`--release 22` Panama FFM) and `NativePlatform` (Scala Native `0.5.x` `@blocking` polling). Each instance SHALL open an isolated bridge session, validate strict UTF-8 on strings crossing the C ABI, hand completions off the dispatcher thread via a non-parasitic executor, and map `bridgeErr` envelopes into typed errors.

#### Scenario: Session dispatch handles concurrent requests, parasitic callbacks, and strict UTF-8 errors
- **WHEN** a JVM (JDK 22+) or Scala Native caller invokes concurrent operations (including callbacks on `ExecutionContext.parasitic`) or passes a lone UTF-16 surrogate or encounters a `wireVersion` mismatch
- **THEN** the runtime verifies `wireVersion == 1`, dispatches replies without stalling the dispatcher thread, and returns typed errors on invalid UTF-8 or wire mismatch

### Requirement: JVM native library loading and shared-owner Cleaner safety
On JVM, `eventing-native-runtime` SHALL resolve `libeventing_native.{so,dylib,dll}` from `EVENTING_NATIVE_LIB` / `-Deventing.native.lib` or extract `META-INF/native/shared/<os>-<arch>/` into a content-addressed directory honoring `EVENTING_NATIVE_TMPDIR` / `-Deventing.native.tmpdir` with SHA-256 verification. It SHALL attach a `Cleaner` to a shared `NativeHandleOwner` referenced by parent stores and all derived views.

#### Scenario: Classpath extraction honors temp-dir overrides and keeps handles alive for derived views
- **WHEN** a JVM caller loads `eventing-native-runtime` with a custom temp dir (for `noexec` `/tmp`), drops a parent database reference while retaining a derived `EventStore` view, or triggers a missing-library error
- **THEN** extraction verifies SHA-256 and reuses cached files cleanly, the native handle remains open while any derived view is reachable, and load failures return a typed error

### Requirement: IndexedDB Scala.js adapter backed by the JS bridge
`eventing-indexeddb` (`JSPlatform` only, consumer linker `ModuleKind.ESModule`) SHALL bind `@moonrockz/eventing-indexeddb/bridge` via `@JSImport` with zero Node.js imports, verify `wireVersion == 1`, and expose typed smart constructors (`IndexedDbSchemaVersion`, `IndexedDbName`, `ObjectStoreName`, `BroadcastChannelName`), `IdbEnvironment`, `IndexedDbStore.open`, immutable `withInlineProjection`, `readProjection`, `subscribe`, `close`, `isClosed`, and `closeReason`.

#### Scenario: IndexedDB Scala.js adapter runs inline projections, subscriptions, and unavailable environment handling
- **WHEN** Scala.js tests open `IndexedDbStore` with `fake-indexeddb` (and with `IdbEnvironment.unavailable`) and append events with sequential synchronous inline projections
- **THEN** `unavailable` resolves to `Left(IndexedDbOpenError.Unavailable(_))`, sequential inline projections observe prior writes within the same transaction, `readProjection` returns committed values, and throwing projection callbacks abort cleanly leaving the store usable

### Requirement: JSONL Scala adapter across Scala.js Node.js, JVM, and Scala Native
`eventing-jsonl` (`JSPlatform` with `ModuleKind.ESModule`, `JVMPlatform`, `NativePlatform`) SHALL delegate to `@moonrockz/eventing-jsonl/bridge` on Scala.js (Node.js `>=22.12.0`) and `bindings/native/` on JVM and Scala Native. It SHALL expose `JsonlRootDir`, `LockTimeout`, `StaleLockTtl`, `JsonlLayout` (`SingleLog`, `PerStream`), `SyncPolicy`, `RecoveryPolicy`, `JsonlConfig`, `JsonlStore.open`, store views, `isClosed`, and `close`.

#### Scenario: JSONL Scala adapter persists across close and reopen on all three platforms
- **WHEN** Scala.js (Node.js), JVM, and Scala Native callers append JSON and binary events, save checkpoints and snapshots, close `JsonlStore`, and reopen the same directory in `SingleLog` and `PerStream` layouts
- **THEN** all events, checkpoints, and snapshots read back with identical stream versions, global positions, and binary bytes

### Requirement: SQLite Scala adapter across Scala.js Node.js, JVM, and Scala Native
`eventing-sqlite` (`JSPlatform` with `ModuleKind.ESModule`, `JVMPlatform`, `NativePlatform`) SHALL bind `@moonrockz/eventing-sqlite/bridge` on Scala.js (auto-resolving `@sqlite.org/sqlite-wasm`; in-memory only) and `bindings/native/` on JVM and Scala Native (in-memory and file-backed `Wal`/`Delete`). It SHALL expose all 12 `SqliteValue` variants, `SqliteRow`, and synchronous inline projections with stale-`tx` and per-thread (JVM/Native) or per-database (JS) re-entrancy guards.

#### Scenario: SQLite Scala adapter runs atomic inline projections and enforces platform storage and re-entrancy boundaries
- **WHEN** JVM and Scala Native callers open file-backed WAL and in-memory SQLite stores with synchronous inline projections while an unrelated thread concurrently appends, and a Scala.js caller opens an in-memory store and a file-backed config
- **THEN** file-backed stores persist across reopen on JVM and Native, unrelated concurrent threads wait and succeed without false re-entrancy errors, same-thread re-entrant, throwing, or stale-`tx` projection calls roll back cleanly with `Left(EventStoreError.StorageError(_))`, and Scala.js rejects file configs with `Left(SqliteOpenError.UnsupportedTargetStorage("js", _))`

### Requirement: PostgreSQL Scala adapter for JVM and Scala Native
`eventing-postgres` (`JVMPlatform`, `NativePlatform`) SHALL delegate to `bindings/native/` and expose `PgConnectionConfig`, `PoolConfig`, `PgStoreConfig`, `PgPool`, `PgSchemaBootstrap`, `PgEventStore` (`archiveStream`, `isStreamArchived`, `withTransaction`, async `PgInlineProjection`), `PgCheckpointStore`, `PgSnapshotStore`, FIFO-serialized `PgTx`, `PgNotificationListener`, `PgLeaderCoordinator`/`PgLeaderLease`, and pure Scala `GapAwareCatchUp` over `OP_PG_READ_ALL_WITH_SNAPSHOT`.

#### Scenario: PostgreSQL Scala adapter runs transactions, inline projections, LISTEN/NOTIFY, leases, and gap catch-up against real PostgreSQL
- **WHEN** JVM and Scala Native Docker integration tests execute against a real PostgreSQL container (`EVENTING_REQUIRE_DOCKER=true` in CI)
- **THEN** `PgEventStore` passes the full Scala conformance suite, async `PgInlineProjection` commits or rolls back atomically with FIFO-serialized `PgTx` (`execute`, `query`, `queryOne`, `executeSql`, `querySql`, `queryOneSql`, `appendInTx`, `loadCheckpoint`, `saveCheckpoint`), `PgNotificationListener` receives commit notifications, `PgLeaderCoordinator` enforces mutual exclusion, and `GapAwareCatchUp` holds and resolves sequence gaps using advancing `Clock` timestamps

### Requirement: Fail-closed Clock.custom writes across all durable Scala adapters
Under `Clock.custom(fn)`, every durable adapter SHALL sample `fn()` inside `try/catch` before crossing FFI, pass `"timestamp"`, and fail closed with `Left(EventStoreError.StorageError(_))` if `fn()` throws. IndexedDB, JSONL, and SQLite SHALL serialize clock-reading writes per store handle; PostgreSQL SHALL bind a per-request `Clock::fixed(ts)` view without locking `withTransaction`. `Clock.system` and `Clock.fixed` SHALL NOT serialize writes.

#### Scenario: Concurrent Clock.custom writes stamp distinct timestamps and throwing clocks fail closed
- **WHEN** concurrent `append`, `checkpointStore.save`, and PostgreSQL `archiveStream`/`withTransaction` (including nested outer `store.append` and `PgTx.appendInTx`/`saveCheckpoint`) calls execute under an incrementing `Clock.custom`, and another write runs under a throwing `Clock.custom`
- **THEN** each concurrent write records its own sampled timestamp without racing or deadlocking, and the throwing clock resolves to `Left(EventStoreError.StorageError(_))` without persisting any event

### Requirement: Shared cross-platform Scala EventStore conformance suite
`sdks/scala/modules/conformance/` SHALL run one shared Scala `EventStore` conformance suite covering append ordering, optimistic concurrency (`Any`, `NoStream`, `StreamExists`, `Exact`), idempotent duplicate event IDs, forward and backward stream reads, global `readAll` pagination and `streamType` filtering, binary/JSON immutability, checkpoints, and snapshots across every store supported on each target.

#### Scenario: Every Scala store passes the identical conformance suite on its supported targets
- **WHEN** `mise run test:scala` executes the Scala conformance suite across JVM, Scala.js, and Scala Native (including Docker PostgreSQL when available or required)
- **THEN** `InMemoryEventStore` (JVM/JS/Native), `IndexedDbEventStore` (JS), `JsonlEventStore` (JS/JVM/Native), `SqliteEventStore` (JS/JVM/Native), and `PgEventStore` (JVM/Native) pass every conformance case with zero skipped required adapters

### Requirement: Lockstep workspace versioning and mise Scala automation
`scripts/versions.mbtx` SHALL check and update `sdks/scala/version.sbt` in lockstep with `moon.mod` (taking precedence over `sbt-dynver`). `sdks/scala/package.json` SHALL remain `"private": true` referencing local `file:../ts/packages/eventing*` packages as an ancestor of Scala.js test targets. Windows-safe executable `mise` tasks (`build:scala`, `lint:scala`, `test:scala`, `pack:scala`, `release:publish-maven`) SHALL delegate to tested `scripts/scala.mbtx`.

#### Scenario: Version check detects Scala drift and versions set updates manifests in lockstep
- **WHEN** `versions.mbtx check` runs against a drifted `sdks/scala/version.sbt`, or `versions.mbtx set X.Y.Z` runs
- **THEN** `check` exits non-zero naming `sdks/scala/version.sbt`, and `set` updates `sdks/scala/version.sbt` to `X.Y.Z` in lockstep with `moon.mod`

### Requirement: CI verification, four-platform native smoke tests, and gated Maven release
`.github/workflows/ci.yml` SHALL require Scala build, lint, conformance, PostgreSQL Docker tests, and isolated packaging inside `ci-ok`. `.github/workflows/release.yml` SHALL build and smoke-test native libraries across all four release platforms (`linux-x86_64`, `linux-aarch64` with glibc `<= 2.28`, `osx-aarch64`, `windows-x86_64`) and publish via `sbt "publishSigned; sonaRelease"` only when `dry_run` is false and `publish_maven` is true.

#### Scenario: Local Maven artifacts resolve in an isolated consumer and release matrix smoke-tests all four native platforms
- **WHEN** `mise run pack:scala` runs `sbt publishLocal` and compiles and runs an isolated external sbt consumer project across JVM, Scala.js (`ESModule`), and Scala Native (static `.a` linking), or `release.yml` runs with `dry_run=true`
- **THEN** the isolated consumer resolves every `io.github.moonrockz.eventing` artifact locally with zero remote Maven Central fetches for `io.github.moonrockz.eventing`, passes runtime smoke tests, each of the four `scala-native-libs` runners passes its own Panama FFM SQLite + export-filter smoke test, and dry-run publishes nothing to Sonatype Central Portal
