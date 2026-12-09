# scala-native-bridge Specification

## Purpose

Defines the private MoonBit native C-ABI foreign-library bridge module (`bindings/native/`, `moonrockz/eventing-native-bridge`) that exposes `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite`, and `moonrockz/eventing-postgres` to JVM (JDK 22+ Panama FFM) and Scala Native 0.5 hosts through a single unified native artifact, a dedicated single-threaded MoonBit async runtime actor, a zero-upcall event-queue C ABI, and versioned externally tagged camelCase wire envelopes while keeping `pkgs/eventing/` zero-dependency and four-target.

## ADDED Requirements

### Requirement: Private native bridge module preserves pure core and import boundaries
The repository SHALL include a private MoonBit workspace module `bindings/native/` (`moonrockz/eventing-native-bridge`, `private = true`, `preferred_target = "native"`) registered in `moon.work` and excluded from mooncakes.io publication. `scripts/validate-packages.mbtx` SHALL reject any `pkgs/*` import of any module under `bindings/`, and `pkgs/eventing/` SHALL keep zero external dependencies across all four targets.

#### Scenario: Workspace validation enforces native bridge registration, privacy, and import direction
- **WHEN** `mise run lint`, `mise run validate`, `mise run test`, and `mise run build` execute with `bindings/native/` in `moon.work`
- **THEN** `pkgs/eventing/moon.mod` has zero external dependencies, `validate-packages.mbtx` requires `private = true` on `bindings/native/moon.mod` and rejects any `pkgs/*` import of `moonrockz/eventing-native-bridge`, and all `pkg.generated.mbti` files are up to date

#### Scenario: Mooncakes release lists exclude private native bridge
- **WHEN** `scripts/release.mbtx` and `scripts/publish.mbtx` enumerate public MoonBit modules
- **THEN** `moonrockz/eventing-native-bridge` is excluded from the mooncakes publication list

### Requirement: Four-target PostgreSQL wire codecs and canonical golden wire vectors
`bindings/native/postgres_wire/` SHALL compile and test on all four targets (`wasm`, `wasm-gc`, `js`, `native`), SHALL reuse `moonrockz/eventing-js-bridge/wire` externally tagged camelCase JSON encoding (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success), and SHALL encode and decode all PostgreSQL config, query, parameter, notification, gap-policy, lease, and error types with canonical golden vectors in `bindings/js/wire/vectors.json` and `vectors_data.mbt`.

#### Scenario: PostgreSQL golden wire vectors round-trip identically across four MoonBit targets and Scala
- **WHEN** four-target property tests in `tests/scala-bridge-laws/` and Scala wire tests across JVM, Scala.js, and Scala Native validate the `"postgres"` and core sections of `bindings/js/wire/vectors.json`
- **THEN** every externally tagged PostgreSQL config, parameter, notification, gap status, and error value encodes and decodes identically with `wireVersion == 1`

### Requirement: Single unified native library with filtered symbol exports
`bindings/native/bridge/` SHALL build one unified `native`-only `foreign_library` static archive (`libeventing_native.a` for Scala Native) and one position-independent shared library (`libeventing_native.{so,dylib,dll}` for JVM Panama FFM) combining core, JSONL, SQLite, and PostgreSQL adapters. Shared-library linking SHALL export only the `eventing_native_*` C-ABI symbols and SHALL hide internal MoonBit, mimalloc, and vendored SQLite symbols.

#### Scenario: Shared and static native artifacts link cleanly with minimal OS dependencies
- **WHEN** `bindings/native/bridge/` builds in release mode for the host platform
- **THEN** `libeventing_native.a` links statically into a Scala Native binary without duplicate `moonbit_init` symbols, and `libeventing_native.{so,dylib,dll}` loads via JDK Panama FFM exporting only `eventing_native_*` symbols and requiring no external SQLite or OpenSSL link-time dependencies

### Requirement: Dedicated single-threaded MoonBit runtime actor with zero-upcall C ABI
The native C shim SHALL run `moonbit_init()` and the `moonbitlang/async` event loop on one dedicated background OS thread, waking via an OS pipe on request submission and catching every MoonBit error before `run_async_main` can terminate the process. Requests SHALL deep-copy ingress JSON and binary sidecar slices on submit and deliver responses through a mutex-guarded event queue freed deterministically after host copy, with zero foreign-thread managed upcalls.

#### Scenario: Concurrent multi-threaded host requests execute safely on the single MoonBit runtime thread
- **WHEN** multiple JVM or Scala Native threads concurrently submit JSONL, SQLite, and PostgreSQL operations with binary payloads and immediately free caller buffers after submit returns
- **THEN** every request completes asynchronously with intact payload bytes and zero non-atomic reference-count corruption, zero GC safepoint deadlocks, and zero uncaught process exits

#### Scenario: Invalid handle IDs, wrong handle kinds, and closed handles return structured errors
- **WHEN** a native host submits an operation with an unknown handle ID, a handle belonging to another adapter kind, or a closed handle
- **THEN** the bridge returns an externally tagged `{"err": {"storageError": {"reason": ...}}}` reply without dereferencing invalid state

### Requirement: Deadlock-free SQLite synchronous and PostgreSQL asynchronous inline projections
The native bridge SHALL route SQLite inline projection callbacks through a nested synchronous `TxOp` command channel serviced on the paused MoonBit transaction coroutine while enforcing re-entrancy and stale-`tx` guards. The native bridge SHALL route PostgreSQL inline projection and `withTransaction` callbacks through non-blocking coroutine suspension so async `PgTx` calls execute concurrently on the event loop until host completion resumes commit or rollback.

#### Scenario: SQLite inline projection executes nested transaction queries and rolls back on failure
- **WHEN** a Scala JVM or Scala Native caller appends events to `SqliteEventStore` with an inline projection that runs `tx.execute` and `tx.query`, and another append runs a projection that fails or throws
- **THEN** the first append commits events and projection rows atomically, and the second append rolls back cleanly, invalidates `tx`, releases the SQLite gate, and leaves subsequent calls usable

#### Scenario: PostgreSQL inline projection executes async PgTx operations without deadlocking the event loop
- **WHEN** a Scala JVM or Scala Native caller appends events to `PgEventStore` with an async `PgInlineProjection` that calls `tx.execute`, `tx.query`, and `tx.saveCheckpoint` while another query runs concurrently on `PgPool`
- **THEN** the concurrent query completes without stalling, the inline projection commits atomically with the events on `Right(())`, and a `Left` or failed `Future` rolls back both events and projection rows
