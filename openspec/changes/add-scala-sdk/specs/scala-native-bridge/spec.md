# scala-native-bridge Specification

## Purpose

Defines the private MoonBit native C-ABI foreign-library bridge module (`bindings/native/`, `moonrockz/eventing-native-bridge`) that exposes `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite`, and `moonrockz/eventing-postgres` to JVM (JDK 22+ Panama FFM) and Scala Native 0.5 hosts through a unified symbol-filtered native library, a dedicated single-threaded MoonBit runtime actor, per-session zero-upcall event queues, unified non-blocking inline projections, and versioned externally tagged wire envelopes.

## ADDED Requirements

### Requirement: Private native bridge module preserves pure core and import boundaries
The repository SHALL include a private MoonBit workspace module `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`) registered in `moon.work` and excluded from mooncakes.io publication. `scripts/validate-packages.mbtx` SHALL reject any `pkgs/*` import of any module under `bindings/`, and `pkgs/eventing/` SHALL keep zero external dependencies across all four targets.

#### Scenario: Workspace validation enforces native bridge registration, privacy, and import direction
- **WHEN** `mise run lint`, `mise run validate`, `mise run test`, and `mise run build` execute with `bindings/native/` in `moon.work`
- **THEN** `pkgs/eventing/moon.mod` has zero external dependencies, `validate-packages.mbtx` requires `private = true` on `bindings/native/moon.mod` and rejects any `pkgs/*` import of `moonrockz/eventing-native-bridge`, and all `pkg.generated.mbti` files are up to date

#### Scenario: Mooncakes release lists exclude private native bridge
- **WHEN** `scripts/release.mbtx` and `scripts/publish.mbtx` enumerate public MoonBit modules
- **THEN** `moonrockz/eventing-native-bridge` is excluded from the mooncakes publication list

### Requirement: Four-target PostgreSQL wire codecs, native root mappers, and golden wire vectors
`bindings/native/postgres_wire/` SHALL compile and test on all four targets (`wasm`, `wasm-gc`, `js`, `native`), importing only four-target packages (`wire`, `eventing-postgres/sql`, `moondb`, `json`). It SHALL encode all `@sql` types, `@moondb` rows/values, and pure DTOs for root PostgreSQL types in externally tagged camelCase JSON (`{"variant": {}}`; `{"ok": null}`), while `bindings/native/bridge/` maps root `+native+wasm` types to those DTOs.

#### Scenario: PostgreSQL golden wire vectors round-trip identically across four MoonBit targets and Scala
- **WHEN** four-target QuickCheck property tests in `tests/scala-bridge-laws/` and Scala wire tests across JVM, Scala.js, and Scala Native validate every vector in `bindings/js/wire/vectors.json` (including its canonical `"postgres"` section synced to `vectors_data.mbt`)
- **THEN** every committed PostgreSQL (`LeaseAcquisitionDto`, `NotificationPollResultDto`, `GapCatchUpSummaryDto`, `PgCoordinatorErrorDto`, `PgListenerErrorDto`, `@sql` config/query/notification/gap types, and `@moondb` values) and core vector decodes and re-encodes with canonical structural and wire equality at `wireVersion == 1`

### Requirement: Single unified native library with filtered symbol exports
`bindings/native/bridge/` SHALL build one unified `native`-only `foreign_library` static archive (`libeventing_native.a` under `static/<os>-<arch>/`) and one shared library (`libeventing_native.{so,dylib,dll}` under `shared/<os>-<arch>/`) combining core, JSONL, SQLite, and PostgreSQL adapters. Shared-library linking on all platforms and static-archive localization on Linux and macOS SHALL export only `eventing_native_*` symbols.

#### Scenario: Shared and static native artifacts link cleanly with isolated symbols and minimal OS dependencies
- **WHEN** `bindings/native/bridge/` builds in release mode for a supported platform
- **THEN** `libeventing_native.a` links statically into a Scala Native binary exporting only `eventing_native_*` (on Linux/macOS) without colliding on `moonbit_init`, `sqlite3_*`, or `mi_*`, and `libeventing_native.{so,dylib,dll}` loads via JDK Panama FFM exporting only `eventing_native_*` symbols and requiring no external SQLite or OpenSSL link-time dependencies

### Requirement: Dedicated single-threaded MoonBit runtime actor with ExternalEventLoop and signal hygiene
The native C shim SHALL run `moonbit_init()` and `@async.run_async_main` on one dedicated OS thread (minimum 4 MB stack) driven via `@async.set_external_event_loop` with a mutex, condition variable, and `wakeup_pending` flag (`poll(Some(0))` non-blocking). Before starting the loop, it SHALL call `@signal.set_global_cancellation_signals([])`, and `actor_main`, `poll`, `terminate`, and every spawned task SHALL never raise uncaught errors.

#### Scenario: Host signals remain intact and requests run safely on the single MoonBit thread
- **WHEN** multiple host threads concurrently submit JSONL, SQLite, PostgreSQL, and `OP_CORE_VALIDATE_PRIMITIVE` operations and a host JVM process receives `SIGTERM`
- **THEN** all operations complete asynchronously with zero non-atomic reference-count corruption and zero uncaught MoonBit exits, and `SIGTERM` executes normal host shutdown hooks instead of being hijacked by MoonBit

### Requirement: Per-session zero-upcall event-queue C ABI and bridge error envelopes
Each host runtime SHALL open an isolated session (`eventing_native_open_session` / `eventing_native_close_session`) owning its own outbound event queue and handles. `eventing_native_submit` SHALL deep-copy ingress JSON and binary sidecars before returning, deliver responses via `eventing_native_next_event` freed by `eventing_native_event_free` with zero foreign-thread managed upcalls, and report bridge faults in a distinct `{"bridgeErr": ...}` envelope.

#### Scenario: Multi-session isolation, deterministic cleanup, and invalid handle handling
- **WHEN** two sessions submit requests with binary payloads and immediately free caller buffers, one session sends an unknown, cross-session, wrong-kind, or closed handle, and a session closes
- **THEN** each session receives only its own replies with intact payload bytes, invalid handles return `{"bridgeErr": {"code": ..., "reason": ...}}` separate from domain `{"err": ...}`, and `eventing_native_close_session` releases session handles and wakes blocked waiters with `EVENTING_EVENT_SHUTDOWN`

### Requirement: Unified non-blocking inline projection protocol for SQLite and PostgreSQL
The native bridge SHALL route both SQLite (`SqliteInlineProjection::apply`) and PostgreSQL (`PgInlineProjection::apply`, `PgEventStore::with_transaction`) callbacks through per-transaction `@async.Queue` coroutine suspension bounded by a configurable callback timeout. Transaction operations (`OP_SQLITE_TX_*` and `OP_PG_TX_*`) SHALL execute sequentially in FIFO order on the suspended coroutine without blocking the MoonBit event loop for other stores.

#### Scenario: SQLite inline projection executes nested transaction queries without stalling other stores and rolls back on failure
- **WHEN** a Scala JVM or Scala Native caller appends events to `SqliteEventStore` with an inline projection running `tx.execute` and `tx.query` while another database or adapter runs concurrently, and another append runs a projection that fails, throws, or exceeds the callback timeout
- **THEN** concurrent operations on other stores proceed without stalling, the first append commits events and projection rows atomically, and the failing, throwing, or timed-out append rolls back cleanly, invalidates `tx`, releases `SqliteDatabase.gate`, and leaves subsequent calls usable

#### Scenario: PostgreSQL inline projection serializes concurrent PgTx calls without deadlocking the event loop
- **WHEN** a Scala JVM or Scala Native caller appends events to `PgEventStore` with an async `PgInlineProjection` issuing concurrent `tx.execute`, `tx.query`, `tx.queryOne`, and `tx.saveCheckpoint` calls while another query runs on `PgPool`, and another projection fails or exceeds the callback timeout
- **THEN** `PgTx` operations execute sequentially in FIFO order on the transaction connection without protocol desynchronization, concurrent `PgPool` queries complete without stalling, `Right(())` commits atomically, and a `Left`, failed `Future`, or callback timeout rolls back and returns the connection cleanly to `PgPool`
