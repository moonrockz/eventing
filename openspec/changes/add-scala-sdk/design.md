# Design

## Context

`moonrockz/eventing` (`v0.4.0`) is a MoonBit multi-module workspace containing five published libraries (`pkgs/eventing`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`, `pkgs/eventing-jsonl`, `pkgs/eventing-indexeddb`), a private JavaScript bridge module (`bindings/js/`), a TypeScript npm SDK (`sdks/ts/`), a documentation site (`apps/site`), and private test suites (`tests`). See [proposal.md](proposal.md) for motivation and scope, and the capability specs in [specs/scala-native-bridge/spec.md](specs/scala-native-bridge/spec.md), [specs/scala-core-sdk/spec.md](specs/scala-core-sdk/spec.md), and [specs/scala-storage-adapters/spec.md](specs/scala-storage-adapters/spec.md) for normative requirements.

### Empirical findings from the pinned MoonBit `1.0.0-rc1+3c0520448` native FFI probe

Before designing the JVM and Scala Native bridge, we built and executed a throwaway native `foreign_library` linking `pkgs/eventing`, `pkgs/eventing-jsonl`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`, and `moonbitlang/async@0.22.11` with the pinned MoonBit toolchain (`1.0.0-rc1+3c0520448`, `moon 0.1.20261126`), `clang 23.1.3`, and OpenJDK Temurin `27.0.1.1`. Every design constraint below is directly observed, not assumed:

1. **Static archive output and `-fPIC` behavior:**
   - `pkgtype(kind: "foreign_library")` on `--target native` always produces a static archive (`_build/native/release/build/<module>/<pkg>/<pkg>.a`), never a shared library directly, and generates no C header file.
   - The archive bundles `libmoonbitrun.o`, `<pkg>.o`, all 26 `runtime-*.o` objects, `moonbit_simdutf.o`, `simdutf.o`, and any dependency C stubs (`moonsqlite`'s `sqlite3.c` and `stub.c`).
   - `options(link: { "native": { "cc-flags": "-fPIC" } })` applies `-fPIC` only to package `.o` files, NOT to `runtime-*.o` (which failed shared linking with `R_X86_64_PC32 against symbol stderr@@GLIBC_2.2.5`).
   - Prepending a temporary directory containing a `cc` wrapper (`exec /usr/bin/cc -fPIC "$@"`) and a symlink `ar -> /usr/bin/ar` to `PATH` (note: `moon` requires `ar` in the same directory as `cc`) causes `moon build --target native --release` to compile every object—including `runtime-*.o` and `sqlite3.c`—with `-fPIC`.
   - MoonBit's prebuilt `$MOON_HOME/lib/{libmoonbitrun.o,moonbit_simdutf.o,simdutf.o}` are already PIC-compatible and linked cleanly via `cc -shared -Wl,--whole-archive <pkg>.a -Wl,--no-whole-archive -o libeventing_probe.so -lm -lpthread -ldl`.
2. **Unified binary size, OS dependencies, and symbol hygiene:**
   - Combining all four native MoonBit modules (`eventing`, `eventing-jsonl`, `eventing-sqlite` with vendored `sqlite3.c`, and `eventing-postgres` with pure-MoonBit `moonpostgres@0.7.3`) yielded a **3.0 MB** static archive (`bridge.a`), a **2.4 MB** unstripped `.so` (`libeventing_probe.so`), and a **2.2 MB** standalone `clang`-linked executable (without `--whole-archive`).
   - `ldd libeventing_probe.so` depended exclusively on `libc.so.6` and `libm.so.6`. `moonpostgres` has zero C stubs; `runtime/openssl.c` loads OpenSSL via `dlopen` dynamically only when TLS is used; `moonsqlite` vendors `sqlite3.c`.
   - `libmoonbitrun.o` exports zero global `malloc`, `free`, `calloc`, `realloc`, or `main` symbols (all mimalloc symbols are `mi_*`-prefixed), avoiding allocator collisions with the JVM or Scala Native GC.
   - However, an unfiltered `.so` exports 976 dynamic symbols (including `sqlite3_*` and `mi_*`), and linking two separate MoonBit `foreign_library` `.a` archives into one Scala Native binary would collide on `moonbit_init`, `moonbit_layout_table`, and `libmoonbitrun.o`. Therefore, the native bridge MUST be **one unified artifact** with linker export filtering (`--version-script` on Linux, `-exported_symbol` on macOS, `.def` on Windows) exposing only `eventing_native_*` symbols.
3. **Single-threaded MoonBit RC and `moonbitlang/async` event loop:**
   - `$MOON_HOME/include/moonbit_runtime.h` updates reference counts non-atomically (`moonbit_header_->rc += 1u << 5`), and `$MOON_HOME/lib/runtime/runtime.c` maintains unsynchronized process-global `static` structures for `possible_roots` and `deferred_free`.
   - `moonbitlang/async@0.22.11` stores one process-global `curr_loop : Ref[EventLoop?]`.
   - `moonbitlang/core/async` provides `run_async_main(async () -> Unit) -> Unit`, which calls `exit(1)` on any unhandled error. Wrapping the top-level body and every spawned coroutine in total `catch` blocks prevents process termination.
   - `@pipe.pipe()` integrates directly with `epoll`/`kqueue`/IOCP and exposes `PipeWrite::fd()`, which is a POSIX `int` (`Int32`) on Unix (`write(fd, &b, 1)`) and a Win32 `HANDLE` on Windows (`WriteFile(handle, &b, 1, ...)`).
   - Running `moonbit_init()` + `run_async_main(...)` on one dedicated daemon `pthread` and submitting five concurrent async in-memory SQLite open/append/read requests from OpenJDK 27 Panama FFM (`java.lang.foreign.*`) succeeded with zero races (`REQ_1..REQ_5=ok:ver=0.4.0,pg=0.4.0,appended=1,read=1`).
4. **Existing JS bridge contract (`bindings/js/` and `sdks/ts/`):**
   - `@moonrockz/eventing-indexeddb/bridge`, `@moonrockz/eventing-jsonl/bridge`, and `@moonrockz/eventing-sqlite/bridge` already export `WIRE_VERSION = 1` and typed `indexedDbBridge`, `jsonlBridge`, and `sqliteBridge` objects returning `BridgeReply` (`{ wireVersion: 1, json, blobs, handle? }`).
   - `MOONSQLITE_ENGINE` auto-resolution lives in `@moonrockz/eventing-sqlite`'s main entry, not its `./bridge` entry, so the Scala.js SQLite adapter must perform the same check before invoking `sqliteBridge.open`.
5. **Local developer environment and pinned toolchain additions:**
   - Observed locally: `java` Temurin `27.0.1.1`, `scala` `3.10.1`, `clang` `23.1.3`, `node` `24.14.1`, `bun` `1.4.5`, `zig` `0.17.1`, MoonBit `1.0.0-rc1+3c0520448`; `sbt` is NOT currently installed or pinned.
   - To keep workstations and CI deterministic, `.config/mise/config.toml` will pin `java = "temurin-25.0.5.1+2.0.LTS"` (JDK 25 LTS with finalized Panama FFM) and `sbt = "1.13.2"`, while `sdks/scala/` targets Scala `3.3.9` LTS (TASTy forward-compatible with 3.3 through 3.10+), `sbt-scalajs@1.22.0`, `sbt-scala-native@0.5.11`, `sbt-crossproject@1.4.0`, `sbt-ci-release@1.12.1`, `munit@1.3.6`, and `munit-scalacheck@1.3.1`.

## Goals / Non-Goals

**Goals:**
- Provide an idiomatic, zero-dependency Scala 3 (`3.3.9` LTS) core (`eventing-core`, `eventing-testing`) cross-compiled across `JVMPlatform`, `JSPlatform`, and `NativePlatform` under `io.github.moonrockz.eventing`.
- Share the exact `WIRE_VERSION = 1` externally tagged camelCase JSON format (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success) and committed golden wire vectors across MoonBit, TypeScript, and Scala 3 (JVM, JS, Native).
- Reuse `bindings/js/` ESM/CJS bridge bundles directly on Scala.js via `@JSImport` facades, and expose JSONL, SQLite, and PostgreSQL on JVM (JDK 22+ Panama FFM) and Scala Native 0.5 through one unified, memory-safe, deadlock-free native MoonBit runtime actor.
- Verify every adapter through one shared Scala `EventStore` conformance suite, MoonBit four-target wire property laws, cross-implementation parity checks, real PostgreSQL Docker tests, and isolated external `sbt` consumer packaging checks.

**Non-Goals:**
- Re-implementing durable storage engines (IndexedDB, JSONL, SQLite, PostgreSQL) in Scala.
- Providing Cats Effect, ZIO, or Pekko wrappers in this change (deferred to follow-up modules on top of `eventing-core`).
- Supporting Scala 2.13 or JDK versions older than JDK 22 for the Panama FFM native adapters (`eventing-core` and `eventing-testing` target JVM `--release 17`).
- Modifying any existing public MoonBit library package under `pkgs/`.

## Decisions

### Architecture and Platform Support Matrix

A concrete journey illustrates how all pieces connect: a Scala 3 service constructs a validated `StreamId("order-1")`, creates a `ProposedEvent` holding a binary `IArray[Byte]` payload, and appends it with an inline projection. On **Scala 3 pure core**, `StreamId("order-1")` validates in pure Scala with zero FFI overhead and returns `Right(streamId)`. On **Scala.js**, `IndexedDbEventStore.append` encodes the request with the pure Scala wire codec (`WIRE_VERSION = 1`), copies `IArray[Byte]` into a fresh `Uint8Array`, calls `@JSImport("@moonrockz/eventing-indexeddb/bridge")`, and decodes the `BridgeReply` into `Future[Either[EventStoreError, AppendResult]]`. On **JVM (JDK 22+ Panama FFM)** and **Scala Native 0.5**, `SqliteEventStore.append` or `PgEventStore.append` submits the same wire JSON plus binary sidecar slices into `eventing_native_submit`, wakes the single dedicated MoonBit event-loop thread, runs the real MoonBit storage engine and transactional inline projection, and completes the Scala `Promise[BridgeReply]` via the zero-upcall event queue.

#### Platform support matrix

| Maven Artifact (`io.github.moonrockz.eventing`) | Scala.js (Browser) | Scala.js (Node.js >= 22.12) | JVM (JDK 17+ / 22+ FFM) | Scala Native 0.5 | Backing Engine |
| --- | :---: | :---: | :---: | :---: | --- |
| `eventing-core` | Supported | Supported | Supported (JDK 17+) | Supported | Pure Scala 3 (0 runtime deps) |
| `eventing-testing` | Supported | Supported | Supported (JDK 17+) | Supported | Pure Scala 3 (depends on `eventing-core`) |
| `eventing-native-runtime` | Unsupported | Unsupported | Supported (JDK 22+ FFM) | Supported (`multithreading`) | `bindings/native/bridge` |
| `eventing-indexeddb` | Supported | Supported (`fake-indexeddb`) | Unsupported | Unsupported | `@moonrockz/eventing-indexeddb/bridge` |
| `eventing-jsonl` | Unsupported | Supported | Supported (JDK 22+ FFM) | Supported | JS: `@moonrockz/eventing-jsonl/bridge`; JVM/Native: `bindings/native/` |
| `eventing-sqlite` | Unsupported | Supported (memory only) | Supported (memory + file WAL/Delete) | Supported (memory + file WAL/Delete) | JS: `@moonrockz/eventing-sqlite/bridge`; JVM/Native: `bindings/native/` |
| `eventing-postgres` | Unsupported | Unsupported | Supported (JDK 22+ FFM) | Supported | JVM/Native: `bindings/native/` |

#### Workspace and module topology

See [Workspace and module topology](#workspace-and-module-topology) for how MoonBit libraries, private bridges, and cross-compiled Scala 3 artifacts connect without violating `pkgs/eventing/` purity.

```mermaid
flowchart TB
  subgraph PKGS["MoonBit Public Libraries (pkgs/ - unchanged)"]
    CORE["pkgs/eventing (4-target, 0 deps)"]
    IDB["pkgs/eventing-indexeddb (js + 4-target core/)"]
    JSONL["pkgs/eventing-jsonl (+native+wasm+js)"]
    SQLITE["pkgs/eventing-sqlite (+native+js)"]
    PG["pkgs/eventing-postgres (+native+wasm + 4-target sql/)"]
  end

  subgraph BRG_JS["bindings/js (private moonrockz/eventing-js-bridge)"]
    W0["wire/ + jsonl_wire/ + sqlite_wire/ + vectors.json"]
    JSB["indexeddb/ + jsonl/ + sqlite/ (JS bundles)"]
  end

  subgraph BRG_NAT["bindings/native (private moonrockz/eventing-native-bridge)"]
    WP["postgres_wire/ (4-target pure)"]
    NB["bridge/ (native foreign_library -> .a & .so/.dylib/.dll)"]
  end

  subgraph SCALA["sdks/scala (io.github.moonrockz.eventing)"]
    SC["eventing-core (JVM/JS/Native, 0 deps)"]
    ST["eventing-testing (JVM/JS/Native)"]
    SR["eventing-native-runtime (JVM FFM / Native C-FFI)"]
    SI["eventing-indexeddb (JS)"]
    SJ["eventing-jsonl (JS/JVM/Native)"]
    SS["eventing-sqlite (JS/JVM/Native)"]
    SP["eventing-postgres (JVM/Native)"]
  end

  CORE --> W0 --> WP
  PG --> WP & NB
  JSONL --> NB
  SQLITE --> NB
  W0 --> NB
  WP --> NB

  SC --> ST & SR & SI & SJ & SS & SP
  JSB --> SI & SJ & SS
  NB --> SR
  SR --> SJ & SS & SP
```

---

### COR-1. Pure zero-dependency Scala 3 `eventing-core` vs FFI-backed domain constructors

- **Owner / Call:** `Owner`
- **Decision:** Implement `eventing-core` (all 15 `opaque type` domain primitives, `ExpectedVersion`, `SnapshotPolicy`, RFC 8259 JSON and `WIRE_VERSION = 1` wire codecs, `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `DeciderRunner`, `CatchUpRunner`, `projectStream`, and thread-safe `InMemoryEventStore` / `InMemoryCheckpointStore` / `InMemorySnapshotStore`) in **100% pure zero-dependency Scala 3**, cross-compiled for `JVMPlatform` (`--release 17`), `JSPlatform`, and `NativePlatform`. Only durable storage adapters (`eventing-indexeddb`, `eventing-jsonl`, `eventing-sqlite`, `eventing-postgres`) cross the JS or native FFI boundary to MoonBit.
- **Rationale:** Calling native FFI across a thread/pipe boundary for every `StreamId("order-1")` construction would add microsecond latency, force native binary distribution and `--enable-native-access` onto pure domain libraries, and block JDK 17–21 or Alpine musl users from adopting `eventing-core`. Pure Scala 3 keeps `eventing-core` zero-dependency while preserving exact MoonBit behavioral equivalence through three automated safeguards: (1) shared golden wire vectors (`bindings/js/wire/vectors.json`), (2) a cross-implementation primitive parity test comparing Scala smart constructors against MoonBit on every boundary input, and (3) one shared Scala `EventStore` conformance suite executed identically on `InMemoryEventStore` and all durable MoonBit-backed stores.
- **Alternatives considered:** Backing `eventing-core` domain parsers and `InMemoryEventStore` through `core_bridge` (JS) and `libeventing_native` (JVM/Native), matching `@moonrockz/eventing` on TypeScript. Rejected as default because JVM/Native FFI carries native binary packaging and thread-boundary costs that JS does not, while pure Scala 3 directly satisfies zero-dependency core ergonomics.

---

### COR-2. Idiomatic Scala 3 DMMF types, immutability, JSON AST, and `Future` async boundary

- **Owner / Call:** `Call`
- **Decision:**
  - **Opaque domain primitives:** All 15 primitives use Scala 3 `opaque type` with smart constructors returning `Either[E, T]` (`StreamId.apply(raw: String): Either[StreamIdError, StreamId]`), total constructors where valid by construction (`StreamVersion.first`, `Timestamp.zero`), `Ordering` / `CanEqual` givens, `Long` for 64-bit values (`StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `Timestamp`), and `Int` for 32-bit values (`BatchSize`, `SchemaVersion`, `RetryPolicy.maxAttempts`).
  - **Discriminated unions:** Model all closed sum types and errors as Scala 3 `enum` ADTs (`ExpectedVersion`, `Payload`, `PayloadKind`, `ReadDirection`, `CommandOutcome[S, E, R]`, `CodecError`, `EventStoreError`, `OverflowError`, `BddAssertionError`, and all 15 primitive error enums) with exhaustive pattern matching (`-Werror`, `-Wunused:all`).
  - **Deep immutability:**
    - `BinaryPayload` stores an immutable `IArray[Byte]` (`BinaryPayload.fromBytes(bytes: Array[Byte], contentType: ContentType)` clones ingress bytes via `IArray.unsafeFromArray(bytes.clone())`; `BinaryPayload.fromIArray(bytes: IArray[Byte], contentType: ContentType)` avoids extra copies; `toByteArray: Array[Byte]` returns a fresh copy on every call).
    - `JsonValue` is an immutable zero-dependency Scala 3 `enum` (`Null`, `Bool(value: Boolean)`, `Num(value: Double)` rejecting `NaN`/`Infinity` at construction, `Str(value: String)`, `Arr(values: Vector[JsonValue])`, `Obj(fields: Vector[(String, JsonValue)])`) paired with a compact RFC 8259 parser/serializer (~400 LOC, zero external JSON library dependencies).
    - `EventMetadata` stores custom key-value pairs in an immutable `Map[String, String]` (inherently immune to mutation and JS `__proto__` pollution).
  - **Async boundary:** `EventStore`, `CheckpointStore`, and `SnapshotStore` return `scala.concurrent.Future[Either[EventStoreError, A]]` (typed domain/storage errors in `Either`, never thrown as failed `Future`s for expected domain/storage faults; `ExecutionContext` passed explicitly via `using ExecutionContext`).
  - **`Clock` and `ClockWriteCoordinator`:** `Clock.system`, `Clock.fixed(ts)`, and `Clock.custom(fn: () => Timestamp)` mirror TypeScript semantics. When a durable store is configured with `Clock.custom`, an actor/promise-chain `ClockWriteCoordinator` shared across `eventStore`, `checkpointStore`, and derived inline-projection views serializes `append` and `checkpointStore.save`, pre-samples `fn()` inside `try/catch` before crossing FFI, and fails closed with `Left(EventStoreError.StorageError(reason))` without invoking MoonBit if `fn()` throws.
- **Rationale:** Zero third-party dependencies avoid transitive diamond conflicts (`circe`, `cats`, `zio`, `jackson`) in downstream Scala 3 services while providing strict compile-time safety and deep immutability.

---

### WIR-1. Wire codec reuse, four-target `postgres_wire`, and shared golden vectors

- **Owner / Call:** `Call`
- **Decision:**
  - Keep `bindings/js/wire/`, `bindings/js/jsonl_wire/`, and `bindings/js/sqlite_wire/` in place without breaking `ts-js-bridge` or `sdks/ts/`. `bindings/native/` imports those existing pure wire packages directly (`moonrockz/eventing-js-bridge/wire`, `/jsonl_wire`, `/sqlite_wire`) so core, JSONL, and SQLite wire codecs have a single source of truth.
  - Add a new four-target pure package `bindings/native/postgres_wire/` (importing `moonrockz/eventing-js-bridge/wire`, `moonrockz/eventing-postgres/sql`, and `moonbitlang/core/json`) encoding all PostgreSQL config, parameter (`PgParam`), query (`PgQuery`), row (`@moondb.Row` / `@moondb.Value` via `sqlite_wire` or shared `@moondb` value codec), notification (`EventNotification`), gap tracking (`GapPolicy`, `CatchUpStatus`, `PendingGap`, `SkippedGap`, `GapCatchUpSummary`), lease (`AdvisoryLockKey`, `LeaseAcquisition`), and error (`PgConfigError`, `PgConnectionConfigError`, `PgCoordinatorError`, `PgListenerError`, `EventNotificationError`) DTOs in the exact same externally tagged camelCase JSON format (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success).
  - Extend `bindings/js/wire/vectors.json` non-breakingly with a top-level `"postgres"` section and regenerate `bindings/js/wire/vectors_data.mbt` via `scripts/ts.mbtx sync-vectors`. Both `tests/scala-bridge-laws/` (four-target MoonBit property tests) and `sdks/scala/` wire tests (JVM, JS, Native) assert exact round-trip parity against `vectors.json` with `WIRE_VERSION = 1`.
  - Generalize `scripts/validate-packages.mbtx` to reject any `pkgs/*` import of ANY module whose `moon.mod` lives under `bindings/`, require `private = true` on all `bindings/*/moon.mod` files, and keep `bindings/native/` excluded from `scripts/publish.mbtx` and `scripts/release.mbtx`.
- **Rationale:** Eliminates duplicate wire codec maintenance between JS and native bridges, avoids churn to the already-shipped `ts-js-bridge` spec, and guarantees all three language runtimes (MoonBit, TypeScript, Scala 3) verify against one canonical vector file.
- **Alternatives considered:** Moving `bindings/js/wire/` to a new `bindings/wire/` module. Deferred as an optional internal refactor if a third host language (e.g., Python/Rust) is added later, because moving it now would force non-functional edits across `bindings/js/`, `tests/ts-bridge-laws/`, `scripts/ts.mbtx`, and `openspec/specs/ts-js-bridge/`.

---

### NAT-1. Unified native `foreign_library` and zero-upcall event-queue C ABI

- **Owner / Call:** `Call`
- **Decision:**
  - Build **one** unified `native`-only `foreign_library` package `bindings/native/bridge/` combining `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite`, and `moonrockz/eventing-postgres` into:
    - `libeventing_native.a` (static archive for Scala Native), and
    - `libeventing_native.{so,dylib,dll}` (compiled with `-fPIC` via a temporary `cc` + `ar` wrapper directory on `PATH` and linked with an explicit export filter—`exports.map` `--version-script` on Linux, `-exported_symbol` on macOS, `.def` on Windows—exporting ONLY `eventing_native_*` C-ABI symbols).
  - **Threading and runtime lifecycle:** `eventing_native_start()` (idempotent via `pthread_once` / `InitOnceExecuteOnce`) spawns one dedicated daemon OS thread (`moonbit-eventing-rt`) that calls `moonbit_init()` and enters `@core_async.run_async_main` (wrapped in a total `catch` block so `exit(1)` is never invoked) running `@async.with_task_group` and waiting on `@pipe.pipe()`.
  - **Zero-upcall event-queue C ABI (`bindings/native/bridge/eventing_native.h`):** Rather than invoking JVM or Scala Native managed callbacks from the foreign MoonBit pthread (which would crash Scala Native's Immix/Boehm GC on unregistered threads and risk uncaught exceptions unwinding through MoonBit), the C shim exposes a minimal zero-upcall C ABI:
    ```c
    int32_t eventing_native_start(void);
    int32_t eventing_native_wire_version(void);
    int32_t eventing_native_submit(
      uint64_t req_id, uint32_t op, uint64_t handle_id,
      const uint8_t *json_ptr, int32_t json_len,
      int32_t blob_count, const uint8_t *const *blob_ptrs, const int32_t *blob_lens
    );
    int32_t eventing_native_next_event(eventing_event_t *out_event); // blocks on condvar
    void    eventing_native_event_free(eventing_event_t *event);
    int32_t eventing_native_sqlite_tx_call(
      uint64_t invoke_id, uint64_t tx_id, uint32_t tx_op,
      const uint8_t *json_ptr, int32_t json_len,
      int32_t blob_count, const uint8_t *const *blob_ptrs, const int32_t *blob_lens,
      eventing_reply_t *out_reply
    );
    void    eventing_native_reply_free(eventing_reply_t *reply);
    int32_t eventing_native_sqlite_projection_complete(
      uint64_t invoke_id, const uint8_t *result_json_ptr, int32_t result_json_len
    );
    ```
  - **Memory ownership and safety:**
    - `eventing_native_submit` deep-copies `json_ptr` and every `blob_ptrs[i]` into a C heap node before returning, so Panama `Arena` / Scala Native `Zone` allocations are released immediately upon submit.
    - One host daemon thread (JVM daemon `Thread` / Scala Native `Thread` calling `@blocking def eventing_native_next_event(...)`) drains `eventing_native_next_event`, copies `json` and `blobs` into immutable Scala `String` and `Vector[IArray[Byte]]`, releases C memory via `eventing_native_event_free` in `finally`, and completes the matching Scala `Promise[BridgeReply]` or dispatches projection work onto Scala's `ExecutionContext`.
    - On Windows, the C shim uses `CRITICAL_SECTION`, `CONDITION_VARIABLE`, `CreateThread`, and `WriteFile` on the `@pipe.pipe()` `HANDLE`; on Unix (Linux/macOS), it uses `pthread_mutex_t`, `pthread_cond_t`, `pthread_create`, and POSIX `write(wake_fd, &b, 1)`.
  - **Kind-tagged numeric handles:** MoonBit stores open stores, pools, listeners, and leases in a single-threaded `Map[UInt64, HandleEntry]` keyed by monotonic `UInt64` IDs, validating expected handle kind on every operation and returning `{"err": {"storageError": {"reason": "invalid handle kind"}}}` on mismatch or closed handles. On JVM, each store registers a `java.lang.ref.Cleaner` action submitting an idempotent close/release if GC collects an unclosed store.
- **Rationale:** Satisfies every empirically observed constraint of MoonBit `1.0.0-rc1+3c0520448` (non-atomic RC, single-threaded `curr_loop`, no `exit(1)` termination, no duplicate `moonbit_init` symbols, no leaked `sqlite3_*` symbols, no foreign-pthread GC crashes in Scala Native) with one unified C ABI shared cleanly by both JVM Panama FFM and Scala Native.
- **Alternatives considered:**
  - *Direct `Linker.upcallStub` + Scala Native `CFuncPtr` callbacks from the MoonBit pthread:* Rejected because Scala Native Immix/Boehm GC crashes if an unregistered OS pthread allocates managed objects, and STW pauses would deadlock unless callbacks marshal back onto a registered thread anyway.
  - *Separate `.a`/`.so` per adapter (`libeventing_sqlite.a`, `libeventing_postgres.a`):* Rejected because statically linking two MoonBit `foreign_library` archives into one Scala Native binary fails with duplicate `moonbit_init` / `libmoonbitrun.o` symbols.

---

### NAT-2. Deadlock-free inline projection protocols (SQLite synchronous vs PostgreSQL asynchronous)

- **Owner / Call:** `Call`
- **Decision:** Support transactional inline projections on both SQLite and PostgreSQL without blocking or deadlocking the MoonBit event loop, as illustrated in [Inline projection interaction flows](#inline-projection-interaction-flows):
  1. **SQLite synchronous inline projection (`SqliteTransaction`):** Inside MoonBit's `SqliteInlineProjection::apply(tx, events)`, MoonBit stores `tx` under a transient `tx_id` and enters `shim_run_sqlite_projection(...)`, which emits a `SQLITE_PROJ_INVOKE` event to the host event queue and loops on a dedicated `g_tx_cmd_cv` condition variable. The Scala dispatcher hands the projection off to Scala's `ExecutionContext`, which runs the user's synchronous `(tx: SqliteTransaction, events) => Either[EventStoreError, Unit]` inside `try/catch` while holding a per-database `inInlineProjection` re-entrancy guard. Any `tx.execute` / `tx.query` / `tx.queryOne` call invokes `eventing_native_sqlite_tx_call`, pushing a `TX_OP` directly to `g_tx_cmd_cv`, where the paused MoonBit transaction coroutine executes `SqliteTransaction::*` synchronously and replies via `g_tx_reply_cv`. Re-entrant outer `db.*` calls are rejected immediately in Scala before crossing FFI; when the callback exits, Scala invalidates `tx` (rejecting stashed `tx` reuse) and calls `eventing_native_sqlite_projection_complete` to commit or roll back and release `SqliteDatabase.gate`.
  2. **PostgreSQL asynchronous inline projection and `withTransaction` (`PgTx`):** Inside MoonBit's `PgInlineProjection::apply(pg_tx, events)` (or `PgEventStore::with_transaction`), MoonBit creates a 1-element `@async.Queue[Result[Unit, EventStoreError]]`, stores `(pg_tx, completion_queue)` in `active_pg_txs[tx_id]`, emits a non-blocking `PG_PROJ_INVOKE` event, and **suspends** on `completion_queue.get()`. The MoonBit event loop stays completely free to service concurrent queries and async `PgTx` calls (`OP_PG_TX_EXECUTE`, `OP_PG_TX_QUERY`, `OP_PG_TX_APPEND`, `OP_PG_TX_LOAD_CHECKPOINT`, `OP_PG_TX_SAVE_CHECKPOINT`) submitted via normal `eventing_native_submit` calls. When the Scala `Future[Either[EventStoreError, Unit]]` finishes (or fails, caught via `.recover`), Scala invalidates `tx` and submits `OP_PG_PROJ_COMPLETE`, pushing the result into `completion_queue` to commit or roll back the PostgreSQL transaction cleanly.
- **Rationale:** Matches the actual synchronous `SqliteTransaction` vs asynchronous `PgTx` signatures in `pkgs/eventing-sqlite` and `pkgs/eventing-postgres`, prevents every class of event-loop or mutex deadlock, and guarantees failed or throwing projections always roll back.

#### Inline projection interaction flows

```mermaid
sequenceDiagram
  participant Scala as Scala Caller / EC
  participant Disp as Host Event Dispatcher
  participant Shim as C Shim (Queues + Pipe)
  participant Mbt as MoonBit Runtime Thread

  Note over Scala,Mbt: Asynchronous PostgreSQL inline projection (non-blocking)
  Scala->>Shim: eventing_native_submit(PG_APPEND)
  Shim->>Mbt: wake pipe -> spawn coroutine
  Mbt->>Mbt: BEGIN + INSERT events + suspend on completion_queue.get()
  Mbt->>Shim: push PG_PROJ_INVOKE(tx_id, events)
  Shim->>Disp: eventing_native_next_event -> PG_PROJ_INVOKE
  Disp->>Scala: invoke user (pgTx, events) => Future[Either[E, Unit]]
  Scala->>Shim: eventing_native_submit(PG_TX_EXECUTE, tx_id)
  Shim->>Mbt: wake pipe -> coroutine runs pg_tx.execute() concurrently
  Mbt->>Shim: push RESPONSE -> completes tx.execute Future
  Scala->>Shim: eventing_native_submit(PG_PROJ_COMPLETE, tx_id, Right(()))
  Shim->>Mbt: completion_queue.put(Ok(())) -> COMMIT -> push RESPONSE
  Shim->>Disp: completes append Future[Either[E, AppendResult]]
```

---

### JS-1. Scala.js `@JSImport` facades over `@moonrockz/eventing*/bridge`

- **Owner / Call:** `Call`
- **Decision:**
  - Configure Scala.js (`sbt-scalajs@1.22.0`) with `ModuleKind.ESModule` across all JS subprojects.
  - `eventing-indexeddb` (`JSPlatform` only) declares `@js.native @JSImport("@moonrockz/eventing-indexeddb/bridge", "indexedDbBridge")`, contains zero Node.js imports, verifies `indexedDbBridge.wireVersion == 1`, and wraps `IdbEnvironment`, `IndexedDbConfig`, `IndexedDbStore.open`, immutable `withInlineProjection`, `readProjection`, `subscribe`, `close`, `isClosed`, and `closeReason` using the pure Scala wire codecs from `eventing-core`.
  - `eventing-jsonl` (JS side) declares `@js.native @JSImport("@moonrockz/eventing-jsonl/bridge", "jsonlBridge")` for Node.js `>= 22.12.0`.
  - `eventing-sqlite` (JS side) declares `@js.native @JSImport("@moonrockz/eventing-sqlite/bridge", "sqliteBridge")` for Node.js `>= 22.12.0`, checks `process.env.MOONSQLITE_ENGINE` before `open` and resolves `@sqlite.org/sqlite-wasm/package.json` via `createRequire(import.meta.url)` when unset (matching `@moonrockz/eventing-sqlite`'s zero-config behavior and returning `Left(SqliteOpenError.DriverError(...))` if the peer package is absent), enforces `#inInlineProjection` re-entrancy and stale-`tx` guards in Scala, and delegates `SqliteConfig.file(...)` to MoonBit (returning `Left(SqliteOpenError.UnsupportedTargetStorage("js", _))`).
  - Workspace Scala.js tests link against `sdks/scala/js-deps/package.json` referencing the built local `sdks/ts/packages/*` packages (plus `fake-indexeddb@6.2.9` and `@sqlite.org/sqlite-wasm@3.54.1-build1`) using `NodeJSEnv` on the pinned `node@24.14.1`.
- **Rationale:** Reuses the battle-tested `bindings/js/` bundles directly without duplicating JS bridges, guarantees identical wire version checking (`WIRE_VERSION == 1`), and keeps browser bundles (`eventing-core`, `eventing-indexeddb`) free of Node.js imports.

---

### ADP-1. Full PostgreSQL Scala 3 surface on JVM and Scala Native

- **Owner / Call:** `Call`
- **Decision:** Expose the full `moonrockz/eventing-postgres` contract in `eventing-postgres` (`JVMPlatform`, `NativePlatform`) backed by `bindings/native/`:
  - Validated smart-constructor config types (`PgSchemaName`, `TablePrefix`, `PgChannelName`, `DurationMillis`, `AdvisoryLockKey`, `SqlState`, `PgConnectionConfig`, `PoolConfig`, `PgStoreConfig`, `GapPolicy`).
  - `PgPool` (`open`, `execute`, `query`, `idleCount`, `inUseCount`, `openCount`, `maxSize`, `isClosed`, `close`), `PgSchemaBootstrap` (`ensureSchema`, `ensureLayout`).
  - `PgEventStore` (`open`, `archiveStream`, `isStreamArchived`, `withInlineProjection`, `withTransaction`, `EventStore` impl), `PgCheckpointStore`, `PgSnapshotStore`, and `PgTx` (`execute`, `query`, `queryOne`, `appendInTx`, `loadCheckpoint`, `saveCheckpoint`).
  - `PgNotificationListener` (`connect`, `nextNotification(timeout)`, `backendPid`, `channel`, `isClosed`, `close`).
  - `PgLeaderCoordinator` (`tryAcquire`, `tryAcquireForProjection`) and `PgLeaderLease` (`verifyHeld`, `release`, `close`, `backendPid`, `lockKey`, `isReleased`).
  - `GapAwareCatchUp[E]` running the gap-aware catch-up loop over `PgEventStore` and `CheckpointStore` using `GapPolicy` and returning `GapCatchUpSummary` (`CatchUpStatus`).
  - Verified against real PostgreSQL Docker containers in `sdks/scala/modules/conformance/` (skipping explicitly locally when Docker is absent; failing when `EVENTING_REQUIRE_DOCKER=true` in CI).
- **Rationale:** Gives JVM and Scala Native backend services complete parity with MoonBit's production PostgreSQL adapter without needing JDBC drivers or HikariCP.

---

### PKG-1. JVM native binary packaging in `eventing-native-runtime`

- **Owner / Call:** `Owner`
- **Decision:** Bundle compressed platform-specific shared libraries (`libeventing_native.{so,dylib,dll}`) for `linux-x86_64`, `linux-aarch64`, `osx-aarch64`, and `windows-x86_64` directly inside the `eventing-native-runtime` JVM JAR under `META-INF/native/<os>-<arch>/` (~3.5 MB compressed total across all four targets), alongside SHA-256 checksums. At runtime, `NativeLibraryLoader` resolves the library in order: (1) explicit `-Deventing.native.lib=<path>` system property or `EVENTING_NATIVE_LIB` environment variable, (2) extracting the host-matched `META-INF/native/<os>-<arch>/` binary to a temp directory verified by SHA-256 and marked `deleteOnExit`. Document JDK 22+ and `--enable-native-access=ALL-UNNAMED` clearly in module READMEs.
- **Rationale:** `sbt` does not automatically resolve Maven OS-activated classifier profiles without third-party plugins. A single zero-config JAR (the proven `org.xerial:sqlite-jdbc` pattern) lets JVM users add one `libraryDependencies += "io.github.moonrockz.eventing" %% "eventing-sqlite" % "X.Y.Z"` line with zero extra build configuration while keeping an explicit override for Alpine/musl or custom native builds.
- **Alternatives considered:** Publishing four separate Maven classifier JARs (`linux-x86_64`, `linux-aarch64`, `osx-aarch64`, `windows-x86_64`). Rejected as default due to `sbt` consumer ergonomics, though easily switchable if binary size ever grows materially.

---

### PKG-2. Scala Native static archive (`libeventing_native.a`) distribution

- **Owner / Call:** `Owner`
- **Decision:** Package target-matched `libeventing_native.a` archives inside `eventing-native-runtime` (`META-INF/native/<os>-<arch>/libeventing_native.a`) and attach them to GitHub Releases. Inside this workspace (`sdks/scala/build.sbt`), `mise run build:scala` builds `libeventing_native.a` for the host target and wires `-L<dir>` into `nativeConfig.linkingOptions`. For external Maven Central Scala Native consumers, `sdks/scala/README.md` documents a copy-pasteable 8-line `sbt` task that extracts the host-matched `libeventing_native.a` from the `eventing-native-runtime` dependency JAR into `target/eventing-native/` and adds `-L` to `nativeConfig.linkingOptions` (with `nativeConfig ~= (_.withMultithreading(true))`).
- **Rationale:** Delivers fully self-contained single-binary Scala Native executables without requiring downstream consumers to install MoonBit, while deferring maintenance of a separate `sbt-eventing-native` auto-plugin until community adoption warrants it.
- **Alternatives considered:** Shipping a separate `sbt-eventing-native` plugin in this change, or loading `.so`/`.dylib` dynamically via `dlopen` on Scala Native. Rejected to keep scope focused and preserve Scala Native's static-binary advantage.

---

### VER-1. Lockstep versioning, `scripts/scala.mbtx`, and `mise` tasks

- **Owner / Call:** `Call`
- **Decision:**
  - Add `sdks/scala/version.sbt` (`ThisBuild / version := "X.Y.Z"`) and `sdks/scala/js-deps/package.json` (pinning `@moonrockz/eventing-{indexeddb,jsonl,sqlite}` in lockstep) to `scripts/versions.mbtx` (`check` and `set`, plus `scripts/features/versions.feature` and unit tests).
  - Add `scripts/scala.mbtx` (with unit tests per `CODING_STANDARDS.md`) and Windows-safe executable `mise` file tasks under `.config/mise/tasks/`:
    - `.config/mise/tasks/build/scala` (`mise run build:scala`): ensures JS bridges are built (`bindings/js/*`), builds `bindings/native/bridge/` (static `.a` and `-fPIC` symbol-filtered shared library), stages native binaries into `sdks/scala/native-libs/<os>-<arch>/`, installs `sdks/scala/js-deps/`, and runs `sbt compile`.
    - `.config/mise/tasks/lint/scala` (`mise run lint:scala`): verifies `bindings/js/wire/vectors_data.mbt` matches `vectors.json`, runs `sbt scalafmtCheckAll`, runs `sbt "Test / compile"` with `-Werror` across JVM/JS/Native, verifies `eventing-core` POM has zero third-party runtime dependencies, and verifies `libeventing_native.{so,dylib,dll}` exports only `eventing_native_*` symbols.
    - `.config/mise/tasks/test/scala` (`mise run test:scala`): runs MUnit unit tests, golden wire vector tests, primitive parity tests, `DeciderRunner`/`CatchUpRunner` parity tests, and the shared Scala `EventStore` conformance suite across JVM, Scala.js (Node.js with `fake-indexeddb` and `@sqlite.org/sqlite-wasm`), and Scala Native (including PostgreSQL Docker tests when Docker is available or `EVENTING_REQUIRE_DOCKER=true`).
    - `.config/mise/tasks/pack/scala` (`mise run pack:scala`): runs `sbt publishLocal` into an isolated local Ivy/Maven repository, then compiles and runs an external consumer `sbt` project outside `sdks/scala/` across JVM, Scala.js, and Scala Native verifying every `io.github.moonrockz.eventing` artifact resolves strictly from the local staging repo (zero Maven Central lookups for `io.github.moonrockz.eventing`).
    - `.config/mise/tasks/release/publish-maven` (`mise run release:publish-maven`): invokes `sbt ci-release` (Sonatype Central Portal via `sbt-ci-release@1.12.1`) with `--dry-run` support and idempotent already-published version checks.
  - **Test locations (documented exception to `openspec/config.yaml`):** Four-target MoonBit PostgreSQL wire property laws live in `tests/scala-bridge-laws/` (inside the MoonBit `tests/` module). Scala runtime tests (unit, wire, parity, and cross-platform conformance) live in `sdks/scala/` because `tests/` is a MoonBit workspace module in `moon.work`.

---

### REL-1. CI (`ci-ok`) and gated Sonatype Central Portal release workflow

- **Owner / Call:** `Owner`
- **Decision:**
  - **`.github/workflows/ci.yml`:** Add a `scala` job (`needs: [lint]`, with Docker available and `EVENTING_REQUIRE_DOCKER: 'true'`, caching `~/.cache/coursier` and `~/.sbt`) running `mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, and `mise run pack:scala`, and add `scala` to `ci-ok`'s `needs`.
  - **`.github/workflows/release.yml`:**
    - Add a dedicated multi-platform native build matrix (`scala-native-libs`, `needs: [validate]`) compiling `libeventing_native.{a,so,dylib,dll}` on `ubuntu-latest` (`linux-x86_64`), `ubuntu-24.04-arm` (`linux-aarch64`), `macos-15` (`osx-aarch64`), and `windows-latest` (`windows-x86_64`), uploading the four platform bundles as artifacts.
    - Add a `maven` job (`needs: [validate, scala-native-libs]`) that downloads all four platform native bundles into `sdks/scala/native-libs/`, runs `mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, and `mise run pack:scala`, and uploads the staged Maven repository bundle + static `.a` archives as artifacts.
    - Add a `workflow_dispatch` boolean input `publish_maven` (default `false` until the `io.github.moonrockz` Sonatype Central Portal namespace, `SONATYPE_USERNAME`, `SONATYPE_PASSWORD`, `PGP_PASSPHRASE`, and `PGP_SECRET` secrets are configured).
    - `publish` needs `[validate, windows, site, npm, maven]`; when `!inputs.dry_run && inputs.publish_maven`, it verifies Maven/PGP secrets before any irreversible publish step and runs `mise run release:publish-maven`.
    - Update `scripts/release.mbtx` (`release:github` `--include-maven`, `release:status`, and release notes install snippets for `build.sbt`).
- **Rationale:** Guarantees every PR and every release dry-run proves multi-platform native compilation, cross-platform Scala tests, and isolated consumer packaging before any Maven Central release is enabled.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Multi-threaded JVM or Scala Native callers corrupt MoonBit's non-atomic RC or global `curr_loop` | All MoonBit code executes strictly on one dedicated daemon thread (`moonbit-eventing-rt`); external threads communicate exclusively via mutex-guarded C queues and OS pipe wakeups (NAT-1). |
| Foreign OS pthread upcall crashes Scala Native Immix/Boehm GC or deadlocks STW safepoints | Zero-upcall event-queue C ABI: Scala Native drains events from a registered Scala `Thread` using `@blocking` C wait (`eventing_native_next_event`), never running Scala code on the MoonBit pthread (NAT-1). |
| Uncaught MoonBit error inside `run_async_main` calls `exit(1)` and terminates the JVM | The top-level loop and every spawned task coroutine catch all MoonBit errors and return externally tagged `storageError` replies; verified by fault-injection tests (NAT-1). |
| Exported `sqlite3_*` or `mi_*` symbols collide with `sqlite-jdbc` or other native libs in the same JVM | Shared-library linking applies an explicit export filter (`--version-script` / `-exported_symbol` / `.def`) exposing only `eventing_native_*` symbols, enforced by `mise run lint:scala` (NAT-1, VER-1). |
| Re-entrant SQLite or blocking PostgreSQL inline projections deadlock the event loop or SQLite gate | SQLite uses a nested `TxOp` loop with Scala-side `inInlineProjection` and stale-`tx` guards; PostgreSQL suspends the transaction coroutine on `@async.Queue` so `PgTx` calls run concurrently (NAT-2). |
| Pure Scala 3 `eventing-core` validation rules drift from `pkgs/eventing/` | Shared golden vectors (`bindings/js/wire/vectors.json`), cross-implementation boundary parity tests against MoonBit, and the shared 5-store Scala conformance suite run on every CI build (COR-1, WIR-1). |
| JDK 24+ prints warnings or rejects restricted Panama FFM calls without `--enable-native-access` | `eventing-core` and `eventing-testing` require zero native access (`--release 17`); native adapter READMEs and CI/test JVM options explicitly configure `--enable-native-access=ALL-UNNAMED` (COR-1, PKG-1). |
| Windows `@pipe.pipe()` uses Win32 `HANDLE` instead of POSIX `int` fd | The C shim abstracts Unix (`int` + `write` + `pthread`) and Windows (`HANDLE` + `WriteFile` + `CRITICAL_SECTION` / `CreateThread`) cleanly and is verified by the Windows native release matrix (NAT-1, REL-1). |

## Migration Plan

No breaking changes to existing MoonBit or TypeScript consumers. Existing `pkgs/*`, `bindings/js/`, and `sdks/ts/` behavior remains untouched (with `bindings/js/wire/vectors.json` extended additively with a `"postgres"` key). After merging this change, every PR runs the `scala` CI job inside `ci-ok`, and every release dry-run builds and validates all four platform native libraries and local Maven artifacts. Once the `io.github.moonrockz` namespace and Sonatype Central Portal / GPG signing secrets are configured on GitHub Actions, maintainers enable `publish_maven=true` when dispatching `.github/workflows/release.yml` to publish `io.github.moonrockz.eventing` artifacts alongside mooncakes.io and npm.
