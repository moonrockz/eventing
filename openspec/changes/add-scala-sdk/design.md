# Design

## Context

`moonrockz/eventing` (`v0.5.0`) is a MoonBit multi-module workspace containing five published libraries (`pkgs/eventing`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`, `pkgs/eventing-jsonl`, `pkgs/eventing-indexeddb`), a private JavaScript bridge module (`bindings/js/`), a published TypeScript npm SDK (`sdks/ts/`), a documentation site (`apps/site`), and private test suites (`tests`). See [proposal.md](proposal.md) for motivation and scope, and the capability specs in [specs/scala-native-bridge/spec.md](specs/scala-native-bridge/spec.md), [specs/scala-core-sdk/spec.md](specs/scala-core-sdk/spec.md), and [specs/scala-storage-adapters/spec.md](specs/scala-storage-adapters/spec.md) for normative requirements.

### Empirical findings from the pinned MoonBit `1.0.0-rc1+3c0520448` native FFI probe

Before designing the JVM and Scala Native bridge, we built and executed a throwaway native `foreign_library` on Linux x86_64 linking `pkgs/eventing`, `pkgs/eventing-jsonl`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`, and `moonbitlang/async@0.22.11` with the pinned MoonBit toolchain (`1.0.0-rc1+3c0520448`, `moon 0.1.20261126`), `clang 23.1.3`, and OpenJDK Temurin `27.0.1.1`, and inspected the installed MoonBit runtime and `moonbitlang/async` sources directly. Every Linux x86_64 observation below was verified empirically; macOS arm64, Linux arm64, and Windows x86_64 linking and runtime execution are verified via dedicated per-platform smoke tests in the release matrix (`REL-1`):

1. **Static archive output, PIC compilation, and symbol hygiene:**
   - `pkgtype(kind: "foreign_library")` on `--target native` always produces a static archive (`_build/native/release/build/<module>/<pkg>/<pkg>.a`), never a shared library directly, and generates no C header file.
   - The archive bundles `libmoonbitrun.o`, `<pkg>.o`, all 26 `runtime-*.o` objects, `moonbit_simdutf.o`, `simdutf.o`, and any dependency C stubs (`moonsqlite`'s `sqlite3.c` and `stub.c`).
   - `options(link: { "native": { "cc-flags": "-fPIC" } })` applies `-fPIC` only to package `.o` files, NOT to `runtime-*.o` (which failed shared linking on Linux x86_64 with `R_X86_64_PC32 against symbol stderr@@GLIBC_2.2.5`).
   - Compiling all objects with `-fPIC` (Linux/macOS via compiler wrapper with `cc` + `ar` on `PATH`; Windows x86_64 code is RIP-relative/PIC by default) and linking against MoonBit's already-PIC `$MOON_HOME/lib/{libmoonbitrun.o,moonbit_simdutf.o,simdutf.o}` yielded a **3.0 MB** static archive (`bridge.a`), a **2.4 MB** unstripped `.so` depending only on `libc.so.6` and `libm.so.6`, and a **2.2 MB** standalone `clang` binary.
   - `libmoonbitrun.o` exports zero global `malloc`, `free`, `calloc`, `realloc`, or `main` symbols (all mimalloc symbols are `mi_*`-prefixed), avoiding allocator collisions with the JVM or Scala Native GC.
   - However, an unfiltered `.so` exports 976 dynamic symbols (including `sqlite3_*` and `mi_*`), and an unfiltered static `.a` also exposes `sqlite3_*`, `mi_*`, and `moonbit_*` (colliding with other SQLite/mimalloc users or a second MoonBit archive). Therefore, the native bridge MUST be **one unified artifact** with symbol filtering applied to BOTH the shared library (`--version-script` / `-exported_symbols_list` / `.def`) AND the static archive (`ld -r` + symbol localization on Linux/macOS), exposing only `eventing_native_*` symbols.
2. **Single-threaded MoonBit RC, `ExternalEventLoop`, and signal/deadlock hygiene:**
   - `$MOON_HOME/include/moonbit_runtime.h` updates reference counts non-atomically (`moonbit_header_->rc += 1u << 5`), and `$MOON_HOME/lib/runtime/runtime.c` maintains unsynchronized process-global `static` structures for `possible_roots` and `deferred_free`. `moonbitlang/async@0.22.11` stores one process-global `curr_loop : Ref[EventLoop?]` (so `moon test` cannot host a second event loop inside the same process; C-ABI tests run from a standalone C or Scala host executable).
   - `moonbitlang/async` exports public `@async.set_external_event_loop(&@external_loop_integration.ExternalEventLoop)` (`poll(timeout?)`, `get_wakeup_callback_for_foreign_thread()`, `terminate()`), allowing a single cross-platform C mutex + condition variable (`pthread_cond_t` on Unix; `CONDITION_VARIABLE` on Windows) to wake the MoonBit event loop on BOTH host request submissions and MoonBit async I/O completions—eliminating OS pipes (`pipe(2)` / Windows overlapped named pipes) completely.
   - Inspecting `$MOON_HOME/lib/core/async/internal/event_loop/event_loop.mbt` and `runtime/signal.c` revealed that `with_event_loop` calls `setup_signal_handler()`, which by default captures `SIGINT`, `SIGTERM`, and `SIGHUP` (or Win32 Ctrl-C/Close events) and cancels `main`, causing `run_async_main` to call `terminate_process_by_signal`. Calling `@signal.set_global_cancellation_signals([])` before starting the loop prevents MoonBit from masking or capturing `SIGINT`/`SIGTERM`/`SIGHUP`, preserving JVM shutdown hooks and Ctrl-C handling. Calling `@async.set_deadlock_handler(...)` installs a non-panicking diagnostic handler instead of the default `panic()`.
   - Note on remaining runtime signal interactions: `moonbitlang/async` calls `signal(SIGPIPE, SIG_IGN)` (benign on JVM/Native); once `set_global_cancellation_signals([])` is called, MoonBit's internal `sigwait` thread waits only on `SIGUSR2` sent via `pthread_kill` to itself (not colliding with HotSpot's signal handlers). Also note `run_async_main` is marked `#doc(hidden)` in MoonBit `1.0.0-rc1` (tracked in Risks & Trade-offs as a pinned-toolchain coupling) and `run_with_external_loop` does not invoke the deadlock handler, so `actor_main`, `poll`, and `terminate` must be total/non-raising.
   - Inspecting `pkgs/eventing-sqlite/pkg.generated.mbti` and `database.mbt` confirmed that `SqliteInlineProjection::apply` is `async` (running inside `with_immediate_transaction_async` while holding `SqliteDatabase.gate : @async.Mutex`), and only `SqliteTransaction::*` methods are synchronous. Both SQLite and PostgreSQL inline projections can therefore use the exact same non-blocking `@async.Queue` coroutine suspension without ever blocking the MoonBit event loop.
3. **Existing JS bridge contract (`bindings/js/` and `sdks/ts/`):**
   - `@moonrockz/eventing-indexeddb/bridge`, `@moonrockz/eventing-jsonl/bridge`, and `@moonrockz/eventing-sqlite/bridge` all export ESM `"import"` entries (`sqlite` wraps `raw.cjs` via `createRequire`) exposing `WIRE_VERSION = 1` and typed bridge objects returning `BridgeReply` (`{ wireVersion: 1, json, blobs, handle? }`).
   - `MOONSQLITE_ENGINE` auto-resolution lives in `@moonrockz/eventing-sqlite`'s main entry, not its `./bridge` entry, so the Scala.js SQLite adapter performs the same check before calling `sqliteBridge.open`.
4. **Local developer environment and pinned toolchain additions:**
   - Observed locally: `java` Temurin `27.0.1.1`, `scala` `3.10.1`, `clang` `23.1.3`, `node` `24.14.1`, `bun` `1.4.5`, `zig` `0.17.1`, MoonBit `1.0.0-rc1+3c0520448`; `sbt` is not currently installed or pinned.
   - Verified on Maven Central / mise / npm: `.config/mise/config.toml` pins `java = "temurin-25.0.5.1+2.0.LTS"` and `sbt = "1.13.2"`; `sdks/scala/` targets Scala `3.3.9` LTS (TASTy forward-compatible through 3.10+), `sbt-scalajs@1.22.0`, `sbt-scala-native@0.5.11`, `sbt-scalajs-crossproject@1.4.0`, `sbt-scala-native-crossproject@1.4.0`, `sbt-scalafmt@2.6.2`, `sbt-ci-release@1.12.1`, `munit@1.3.6`, and `munit-scalacheck@1.3.1`. Scala Native requires system `clang`/LLVM `>= 14` (documented as a prerequisite alongside `mise install`; pre-installed on GitHub Actions Linux/macOS runners and local workstations).

## Goals / Non-Goals

**Goals:**
- Provide an idiomatic, zero-dependency Scala 3 (`3.3.9` LTS) core (`eventing-core`, `eventing-testing`) cross-compiled across `JVMPlatform` (`--release 17`), `JSPlatform`, and `NativePlatform` under `io.github.moonrockz.eventing`.
- Share the exact `WIRE_VERSION = 1` externally tagged camelCase JSON format (`{"variant": {}}` for unit variants; `{"ok": null}` for unit success) and committed golden wire vectors across MoonBit, TypeScript, and Scala 3 (JVM, JS, Native).
- Reuse `bindings/js/` ESM bridge bundles directly on Scala.js via `@JSImport` facades, and expose JSONL, SQLite, and PostgreSQL on JVM (JDK 22+ Panama FFM) and Scala Native 0.5 through one unified, symbol-isolated, deadlock-free native MoonBit runtime actor with per-session event queues.
- Verify every adapter through one shared Scala `EventStore` conformance suite, MoonBit four-target wire property laws, cross-implementation MoonBit primitive parity checks, real PostgreSQL Docker tests, per-platform native binary smoke tests across all 4 release targets, and isolated external `sbt` consumer packaging checks.

**Non-Goals:**
- Re-implementing durable storage engines (IndexedDB, JSONL, SQLite, PostgreSQL) in Scala.
- Providing Cats Effect, ZIO, or Pekko wrappers in this change (deferred to follow-up modules on top of `eventing-core`).
- Supporting Scala 2.13 or JDK versions older than JDK 22 for the Panama FFM native adapters (`eventing-core` and `eventing-testing` target JVM `--release 17`).
- Modifying any existing public MoonBit library package under `pkgs/`.

## Decisions

### Architecture and Platform Support Matrix

A concrete journey illustrates how all pieces connect: a Scala 3 service constructs a validated `StreamId("order-1")`, creates a `ProposedEvent` holding a binary `IArray[Byte]` payload, and appends it with an inline projection. On **Scala 3 pure core**, `StreamId("order-1")` validates in pure Scala (using MoonBit's exact Unicode `White_Space` predicate) with zero FFI overhead and returns `Right(streamId)`. On **Scala.js**, `IndexedDbEventStore.append` encodes the request with the pure Scala wire codec (`WIRE_VERSION = 1`), copies `IArray[Byte]` into a fresh `Uint8Array`, calls `@JSImport("@moonrockz/eventing-indexeddb/bridge")`, and decodes the `BridgeReply` into `Future[Either[EventStoreError, AppendResult]]`. On **JVM (JDK 22+ Panama FFM)** and **Scala Native 0.5**, `SqliteEventStore.append` or `PgEventStore.append` submits the same wire JSON plus binary sidecar slices into `eventing_native_submit(session_id, ...)`, wakes the single dedicated MoonBit event-loop thread via `ExternalEventLoop`'s condition variable, runs the real MoonBit storage engine and `@async.Queue`-suspended transactional inline projection without stalling any other store, and completes the Scala `Promise[BridgeReply]` via a non-parasitic executor after copying from the session's zero-upcall event queue.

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
    JSB["indexeddb/ + jsonl/ + sqlite/ (ESM JS bundles)"]
  end

  subgraph BRG_NAT["bindings/native (private moonrockz/eventing-native-bridge)"]
    WP["postgres_wire/ (4-target pure: sql + moondb + wire)"]
    NB["bridge/ (native foreign_library -> localized .a & filtered .so/.dylib/.dll)"]
  end

  subgraph SCALA["sdks/scala (io.github.moonrockz.eventing)"]
    SC["eventing-core (JVM 17 / JS / Native, 0 deps)"]
    ST["eventing-testing (JVM 17 / JS / Native)"]
    SR["eventing-native-runtime (JVM 22 FFM / Native C-FFI)"]
    SI["eventing-indexeddb (JS)"]
    SJ["eventing-jsonl (JS / JVM / Native)"]
    SS["eventing-sqlite (JS / JVM / Native)"]
    SP["eventing-postgres (JVM / Native)"]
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
- **Rationale:** Calling native FFI across a thread/condvar boundary for every `StreamId("order-1")` construction would add latency, force native binary distribution and `--enable-native-access` onto pure domain libraries, and block JDK 17–21 or musl users from adopting `eventing-core`. Pure Scala 3 keeps `eventing-core` zero-dependency while preserving exact MoonBit behavioral equivalence through three automated safeguards: (1) shared golden wire vectors (`bindings/js/wire/vectors.json`), (2) a live cross-implementation primitive parity test comparing Scala smart constructors against MoonBit (`OP_CORE_VALIDATE_PRIMITIVE` on JVM/Native and `@moonrockz/eventing/bridge` on JS) on every boundary input including Unicode `White_Space` and 64-bit `Long` extremes, and (3) one shared Scala `EventStore` conformance suite executed identically on `InMemoryEventStore` and all durable MoonBit-backed stores.
- **Alternatives considered:** Backing `eventing-core` domain parsers and `InMemoryEventStore` through `core_bridge` (JS) and `libeventing_native` (JVM/Native). Rejected as default because JVM/Native FFI carries native binary packaging and thread-boundary costs that JS does not.

---

### COR-2. Idiomatic Scala 3 DMMF types, immutability, lossless JSON AST, Unicode parity, and `Future` async boundary

- **Owner / Call:** `Call`
- **Decision:**
  - **Opaque domain primitives & exact Unicode parity:** All 15 primitives use Scala 3 `opaque type` with smart constructors returning `Either[E, T]` (`StreamId.apply(raw: String): Either[StreamIdError, StreamId]`), total constructors where valid by construction (`StreamVersion.first`, `Timestamp.zero`), `Ordering` / `CanEqual` givens, `Long` for 64-bit values (`StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `Timestamp`), and `Int` for 32-bit values (`BatchSize`, `SchemaVersion`, `RetryPolicy.maxAttempts`). Whitespace trimming/rejection uses an exact port of MoonBit's Unicode `White_Space` predicate (`lib/core/builtin/char.mbt`, including U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028–U+2029, U+202F, U+205F, U+3000, and NOT Java's `Character.isWhitespace` which differs on U+00A0/U+202F and U+001C–U+001F), guaranteeing identical acceptance/rejection across JVM, Scala.js, and Scala Native.
  - **Discriminated unions & testing errors:** Model all closed sum types and errors as Scala 3 `enum` ADTs (`ExpectedVersion`, `Payload`, `PayloadKind`, `ReadDirection`, `CommandOutcome[S, E, R]`, `CodecError`, `EventStoreError`, `OverflowError`, `BddAssertionError`, `FakeClockError`, `SequentialIdGeneratorError`, and all 15 primitive error enums) with exhaustive pattern matching (`-Werror`, `-Wunused:all`).
  - **Deep immutability & lossless wire semantics:**
    - `BinaryPayload` stores an immutable `IArray[Byte]` (`BinaryPayload.fromBytes(bytes: Array[Byte], contentType: ContentType)` clones ingress bytes via `IArray.unsafeFromArray(bytes.clone())`; `BinaryPayload.fromIArray` avoids extra copies; `toByteArray: Array[Byte]` returns a fresh copy on every call).
    - `JsonValue` is an immutable zero-dependency Scala 3 `enum` (`Null`, `Bool(value: Boolean)`, `Num(value: Double, repr: Option[String] = None)` rejecting `NaN`/`Infinity` at construction and preserving raw numeric text on parse—matching MoonBit's `Json::Number(Double, repr~ : String?)` so large integers `> 2^53` and high-precision decimals survive round-trips losslessly, with a deterministic cross-platform finite number formatter when `repr` is `None`), `Str(value: String)`, `Arr(values: Vector[JsonValue])`, `Obj(fields: Vector[(String, JsonValue)])`) paired with a compact RFC 8259 parser/serializer (~450 LOC, zero external JSON library dependencies).
    - `EventMetadata` stores custom key-value entries in an immutable insertion-ordered `scala.collection.immutable.ListMap[String, String]` (inherently immune to mutation and JS `__proto__` pollution, while preserving exact insertion order past 4 entries to match MoonBit's ordered `Map` and wire `custom` arrays).
  - **Async boundary:** `EventStore`, `CheckpointStore`, and `SnapshotStore` return `scala.concurrent.Future[Either[EventStoreError, A]]` (typed domain/storage errors in `Either`, never failed `Future`s for expected domain/storage faults; `ExecutionContext` passed explicitly via `using ExecutionContext`).
  - **`Clock`, `ClockWriteCoordinator`, and timestamp transport:** `Clock.system`, `Clock.fixed(ts)`, and `Clock.custom(fn: () => Timestamp)` mirror TypeScript semantics. For `Clock.system` and `Clock.fixed`, MoonBit uses its native system/fixed clock directly with zero host serialization. Under `Clock.custom(fn)`, `fn()` is always sampled inside `try/catch` before crossing FFI (failing closed with `Left(EventStoreError.StorageError(reason))` without invoking MoonBit if `fn()` throws) and transmitted as `"timestamp": "<int64-decimal>"` on the request JSON:
    - For **IndexedDB, JSONL, and SQLite** (where MoonBit binds `Clock` at store open), a per-store `ClockWriteCoordinator` serializes `append` and `checkpointStore.save` so the per-store `Ref[Timestamp]` cannot race across concurrent calls.
    - For **PostgreSQL**, `PgEventStore(pool~, config=config.with_clock(Clock::fixed(ts)))` and `PgCheckpointStore(pool~, config=...)` are public, zero-allocation-cost views over the shared `PgPool`; each `append`, `archiveStream`, `checkpointStore.save`, `PgTx.appendInTx`, and `PgTx.saveCheckpoint` stamps its own per-request `Clock::fixed(ts)` directly without holding a store-wide clock lock across `withTransaction` (preventing deadlocks if a `withTransaction` callback calls an outer `store.append` on another pool connection). `GapAwareCatchUp` runs its polling loop in pure Scala (`ADP-1`) and reads `Clock` directly so time advances naturally on every poll.
- **Rationale:** Zero third-party dependencies avoid transitive diamond conflicts (`circe`, `cats`, `zio`, `jackson`) in downstream Scala 3 services while providing exact MoonBit behavioral, numeric, ordering, and Unicode parity.

---

### WIR-1. Wire codec reuse, four-target `postgres_wire`, bridge-level error envelope, and shared golden vectors

- **Owner / Call:** `Call`
- **Decision:**
  - Keep `bindings/js/wire/`, `bindings/js/jsonl_wire/`, and `bindings/js/sqlite_wire/` in place without breaking `ts-js-bridge` or `sdks/ts/`. `bindings/native/` imports `moonrockz/eventing-js-bridge/wire` (four-target) and, in its `native`-only `bridge/` package, imports `jsonl_wire` and `sqlite_wire` directly so core, JSONL, and SQLite wire codecs keep a single source of truth.
  - Add a **four-target** pure package `bindings/native/postgres_wire/` (`wasm`, `wasm-gc`, `js`, `native`) importing ONLY four-target packages: `moonrockz/eventing-js-bridge/wire`, `moonrockz/eventing-postgres/sql`, `moonbitstack/moondb` (for `@moondb.Value`/`@moondb.Row` directly, NOT via `+native+js` `sqlite_wire`), and `moonbitlang/core/json`. It encodes and decodes:
    - All `@sql` types (`PgSchemaName`, `TablePrefix`, `PgChannelName`, `DurationMillis`, `AdvisoryLockKey`, `SqlState`, `PgXid8`, `PgTxSnapshot`, `PgConnectionConfig`, `PoolConfig`, `PgStoreConfig` via an explicit `ClockModeDto` since `Clock` is a function, `PgParam`, `PgQuery`, `RawSql`, `PgSql`, `EventNotification`, `GapPolicy`, `CatchUpStatus`, `PendingGap`, `SkippedGap`, `PgConfigError`, `PgConnectionConfigError`, `EventNotificationError`, `PgSnapshotError`, `SqlStateError`) and `@moondb.Row` / `@moondb.Value` / `@moondb.ExecResult`.
    - Pure wire DTOs for the `+native+wasm` root `moonrockz/eventing-postgres` types (`LeaseAcquisitionDto`, `NotificationPollResultDto`, `GapCatchUpSummaryDto`, `PgCoordinatorErrorDto`, `PgListenerErrorDto`). The `native`-only `bindings/native/bridge/` package maps those root types to/from the four-target DTOs.
  - **Distinct bridge-level error envelope:** Distinguish infrastructure/bridge faults from adapter domain errors by returning `{"bridgeErr": {"code": "invalidHandle" | "wrongHandleKind" | "handleClosed" | "wireMismatch" | "sessionClosed" | "invalidUtf8" | "internal", "reason": "..."}}` separately from domain `{"ok": ...}` / `{"err": ...}` replies. Each Scala adapter maps `bridgeErr` cleanly into its operation's specific error type (`EventStoreError.StorageError`, `SqliteOpenError.DriverError`, `JsonlOpenError.IoError`, `PgCoordinatorError`, `PgListenerError`, etc.).
  - Extend `bindings/js/wire/vectors.json` non-breakingly with a top-level `"postgres"` section and regenerate `bindings/js/wire/vectors_data.mbt` via `scripts/ts.mbtx sync-vectors`. Both `tests/scala-bridge-laws/` (four-target QuickCheck property tests) and `sdks/scala/` wire tests (JVM, JS, Native) iterate every vector in `vectors.json` and assert canonical round-trip parity with `WIRE_VERSION = 1`.
  - Generalize `scripts/validate-packages.mbtx` to reject any `pkgs/*` import of ANY module whose `moon.mod` lives under `bindings/`, while preserving `private = true` enforcement on `bindings/*/moon.mod` and excluding `bindings/native/` from mooncakes publication.
- **Rationale:** Keeps `postgres_wire/` genuinely four-target and QuickCheck-tested without violating `pkgs/eventing-postgres` (`+native+wasm`) or `sqlite_wire` (`+native+js`) target gates, and cleanly separates bridge transport errors from domain errors.

---

### NAT-1. Unified native `foreign_library`, `ExternalEventLoop`, signal hygiene, and per-session zero-upcall C ABI

- **Owner / Call:** `Call`
- **Decision:**
  - Build **one** unified `native`-only `foreign_library` package `bindings/native/bridge/` combining `moonrockz/eventing`, `moonrockz/eventing-jsonl`, `moonrockz/eventing-sqlite`, and `moonrockz/eventing-postgres` into:
    - **Symbol-localized static archive (`libeventing_native.a`):** staged under `sdks/scala/native-libs/static/<os>-<arch>/`. On Linux (`ld -r --whole-archive` + `objcopy --keep-global-symbols=exports.txt`) and macOS (`ld -r -all_load -exported_symbols_list exports.macos`), internal `sqlite3_*`, `mi_*`, and `moonbit_*` symbols are localized so `libeventing_native.a` exports ONLY `eventing_native_*` symbols and never collides with other native libraries linked into a Scala Native binary.
    - **Symbol-filtered shared library (`libeventing_native.{so,dylib,dll}`):** staged in a **separate** directory `sdks/scala/native-libs/shared/<os>-<arch>/` (preventing Scala Native `-L` from ever picking `.so`/`.dylib` over `.a`). Platform build rules:
      - *Linux (`linux-x86_64`, `linux-aarch64`):* compiled with `-fPIC` (targeting glibc 2.28 via pinned `zig cc -target <arch>-linux-gnu.2.28` in release builds, verified via `objdump -T` glibc version ceiling), linked with `-shared -Wl,--whole-archive <pkg>.a -Wl,--no-whole-archive -Wl,--version-script=exports.map -lm -lpthread -ldl`.
      - *macOS (`osx-aarch64`):* compiled with `-fPIC`, linked with `-dynamiclib -Wl,-force_load,<pkg>.a -Wl,-exported_symbols_list,exports.macos -lm -lpthread`.
      - *Windows (`windows-x86_64`):* RIP-relative/PIC by default, linked with `/DLL /WHOLEARCHIVE:<pkg>.a /DEF:exports.def` (plus `ws2_32.lib advapi32.lib bcrypt.lib`).
  - **Single MoonBit runtime thread via `ExternalEventLoop` & signal hygiene:**
    - On first `eventing_native_open_session()`, `pthread_once` / `InitOnceExecuteOnce` spawns one dedicated daemon OS thread (`moonbit-eventing-rt`) with an explicit **4 MB stack size** (`pthread_attr_setstacksize` / `CreateThread` stack parameter, avoiding macOS's 512 KB secondary-thread default).
    - Inside `moonbit-eventing-rt`, the entry point calls:
      1. `moonbit_init()`,
      2. `@signal.set_global_cancellation_signals([])` (preventing MoonBit from capturing `SIGINT`/`SIGTERM`/`SIGHUP` or Win32 Ctrl-C/Close; MoonBit's internal `sigwait` thread then waits only on self-sent `SIGUSR2`, avoiding HotSpot collisions),
      3. `@async.set_deadlock_handler(...)` (harmless defense-in-depth no-op; note `run_with_external_loop` does not run the deadlock detector),
      4. `@async.set_external_event_loop(bridge_ext_loop)` where `bridge_ext_loop` wraps a single cross-platform C mutex, condition variable (`pthread_cond_t` on Unix; `CONDITION_VARIABLE` on Windows), and a mutex-guarded **`wakeup_pending`** flag (preventing missed wakeups as required by `ExternalEventLoop`),
      5. `@async.run_async_main(actor_main)` where `actor_main` catches every error so it NEVER raises (preventing `run_async_main`'s `exit(1)` path).
    - `bridge_ext_loop.poll(timeout?)` and `terminate()` are total (NEVER raise into `with_event_loop`'s `panic()`): `poll(Some(0))` checks and clears `wakeup_pending` and returns immediately without blocking; `poll(Some(t))` / `poll(None)` wait on the condvar only while `!wakeup_pending`, woken immediately by EITHER `eventing_native_submit` OR MoonBit's foreign-thread I/O wakeup callback (`get_wakeup_callback_for_foreign_thread()`). Zero OS pipes are used on Unix or Windows.
    - Every spawned task coroutine wraps its body in a total `catch` block returning a structured `bridgeErr` or domain `err` reply.
  - **Per-session isolated event queues & explicit C ABI struct layout (`bindings/native/bridge/eventing_native.h`):**
    - Each runtime instance (e.g., per JVM classloader or Scala Native process) calls `eventing_native_open_session()` to receive a unique `uint64_t session_id` backed by its own mutex/condvar outbound event queue and owned handle set, eliminating cross-classloader event stealing. `eventing_native_close_session(session_id)` marks the session closed, closes any handles owned by that session asynchronously on the MoonBit thread, and wakes its blocked `eventing_native_next_event` waiter cleanly with `EVENTING_EVENT_SHUTDOWN`.
    - Explicit C struct layout (standard C alignment, documented field offsets for Panama `MemoryLayout.structLayout` and Scala Native `CStruct10`):
      ```c
      typedef struct {
        uint64_t session_id;   // offset 0
        uint64_t req_id;       // offset 8 (or invoke_id for projection invoke events)
        uint64_t aux_id;       // offset 16 (tx_id for projection invoke events, else 0)
        uint32_t kind;         // offset 24: 1=RESPONSE, 2=SQLITE_PROJ_INVOKE, 3=PG_PROJ_INVOKE, 4=SHUTDOWN
        int32_t  json_len;     // offset 28
        uint8_t *json_ptr;     // offset 32 (C-heap owned, freed by eventing_native_event_free)
        int32_t  blob_count;   // offset 40
        int32_t  _pad0;        // offset 44 (explicit 8-byte alignment padding)
        uint8_t **blob_ptrs;   // offset 48 (C-heap array of blob_count pointers)
        int32_t *blob_lens;    // offset 56 (C-heap array of blob_count byte lengths)
      } eventing_event_t;      // sizeof == 64 bytes on 64-bit platforms

      uint64_t eventing_native_open_session(void);
      int32_t  eventing_native_close_session(uint64_t session_id);
      int32_t  eventing_native_wire_version(void);
      int32_t  eventing_native_submit(
        uint64_t session_id, uint64_t req_id, uint32_t op, uint64_t handle_id,
        const uint8_t *json_ptr, int32_t json_len,
        int32_t blob_count, const uint8_t *const *blob_ptrs, const int32_t *blob_lens
      );
      int32_t  eventing_native_next_event(uint64_t session_id, eventing_event_t *out_event);
      void     eventing_native_event_free(eventing_event_t *event);
      ```
  - **Memory ownership, strict UTF-8, non-parasitic dispatch, and `Cleaner` safety:**
    - `eventing_native_submit` deep-copies `json_ptr` and every `blob_ptrs[i]` into a C heap node before returning; caller `Arena`/`Zone` memory is freed immediately. All Scala strings crossing the C ABI are encoded with strict UTF-8 (`CodingErrorAction.REPORT`, rejecting lone surrogates before crossing FFI).
    - One host daemon dispatcher thread per session (`Thread` on JVM; Scala Native `Thread` calling `@blocking def eventing_native_next_event(...)`) drains `eventing_native_next_event`, copies `json` and `blobs` into immutable Scala `String` and `Vector[IArray[Byte]]`, frees C memory via `eventing_native_event_free` in `finally`, and hands `promise.trySuccess(...)` / projection execution off to an internal non-parasitic callback executor so user callbacks (even under `ExecutionContext.parasitic`) can NEVER block or stall the dispatcher thread.
    - On JVM, every opened native handle is wrapped in a shared `NativeHandleOwner` referenced by the parent store/database/pool AND every derived view (`eventStore`, `checkpointStore`, `snapshotStore`); a `java.lang.ref.Cleaner` action is registered on `NativeHandleOwner` so GC only closes a handle after the parent AND all derived views become unreachable. A JVM shutdown hook calls `eventing_native_close_session(sessionId)` to drain cleanly.
    - MoonBit stores open handles in a single-threaded `Map[UInt64, HandleEntry]` keyed by monotonic `UInt64` IDs paired with their owning `session_id` and expected handle kind; mismatches return `{"bridgeErr": {"code": "invalidHandle" | "wrongHandleKind" | "handleClosed", ...}}`.
- **Rationale:** Solves every MoonBit `1.0.0-rc1` native constraint cleanly with a tiny 6-function zero-upcall C ABI, zero OS pipe platform bugs, zero classloader event collisions, zero signal hijacking, and zero blocking of the MoonBit event loop.

---

### NAT-2. Unified non-blocking `@async.Queue` inline projection protocol (SQLite & PostgreSQL)

- **Owner / Call:** `Call`
- **Decision:** Use the **exact same non-blocking `@async.Queue` coroutine suspension protocol** for BOTH SQLite inline projections (`SqliteInlineProjection::apply`, which is `async` inside `with_immediate_transaction_async`) AND PostgreSQL inline projections / `withTransaction` (`PgInlineProjection::apply`, `PgEventStore::with_transaction`):
  1. **MoonBit side (unified for SQLite and PostgreSQL):** When MoonBit invokes an inline projection or transaction callback, it creates a per-transaction `@async.Queue[TxCommand]`, stores it in `active_txs[tx_id]` (tagged as `SqliteTx` or `PgTx`), emits `SQLITE_PROJ_INVOKE` or `PG_PROJ_INVOKE` (carrying `tx_id` and encoded `events`) to the caller's session queue, and enters a `while true` loop wrapped in `@async.with_timeout(callback_timeout_ms)` (default `30_000` ms, configurable) suspending on `tx_queue.get()`:
     - When a host submits a transaction op (`OP_SQLITE_TX_EXECUTE`, `OP_SQLITE_TX_QUERY`, `OP_SQLITE_TX_QUERY_ONE`; or `OP_PG_TX_EXECUTE`, `OP_PG_TX_QUERY`, `OP_PG_TX_QUERY_ONE`—each carrying an externally tagged statement variant `{"query": PgQuery}` | `{"rawSql": {"sql": RawSql, "params": [...]}}` | `{"prepared": {"sql": PgSql, "params": [...]}}`—plus `OP_PG_TX_APPEND`, `OP_PG_TX_LOAD_CHECKPOINT`, `OP_PG_TX_SAVE_CHECKPOINT`), the MoonBit dispatcher pushes it onto `active_txs[tx_id]` instead of touching the DB connection concurrently.
     - The suspended transaction coroutine wakes up, executes that command sequentially on its `SqliteTransaction` or `PgTx` (strict FIFO serialization — preventing concurrent `PgConn` protocol desynchronization!), pushes the normal `RESPONSE(req_id, ...)` to the session queue, and suspends again.
     - When the host submits `OP_SQLITE_PROJ_COMPLETE` or `OP_PG_PROJ_COMPLETE` (or when `callback_timeout_ms` expires), the coroutine removes `tx_id` from `active_txs` and returns `Ok(())` (commit) or `Err(err)` (rollback, releasing `SqliteDatabase.gate` or returning the `PgConn` to `PgPool`).
     - Meanwhile, the MoonBit event loop remains **100% non-blocking**, freely servicing other SQLite databases, JSONL stores, PostgreSQL pools, `LISTEN`, and leases concurrently!
  2. **Scala side guards:**
     - **SQLite (`JVM` / `Native`):** Runs the user's synchronous `(tx: SqliteTransaction, events) => Either[EventStoreError, Unit]` on a dedicated elastic/unbounded projection executor (`Executors.newVirtualThreadPerTaskExecutor()` on JDK 22+ JVM; cached daemon thread pool on Scala Native, never on the dispatcher thread—preventing pool starvation when many databases project simultaneously), binding the active `dbHandleId` in a **`ThreadLocal[Set[Long]]`** (so only same-thread re-entrant outer `db.*` calls are rejected immediately with `Left(EventStoreError.StorageError("re-entrant SQLite call inside inline projection"))`, while unrelated concurrent threads calling `db.append` wait normally on MoonBit's `SqliteDatabase.gate`!). Each `tx.execute`/`tx.query`/`tx.queryOne` awaits only that projection thread's own `Future`; in `finally`, Scala marks `tx` inactive (rejecting stashed `tx` reuse), pops the `ThreadLocal`, and submits `OP_SQLITE_PROJ_COMPLETE` (rolling back cleanly if the callback threw).
     - **SQLite (`JS`):** Single-threaded JS event loop retains the per-database `inInlineProjection` guard and stale-`tx` check matching `@moonrockz/eventing-sqlite`.
     - **PostgreSQL (`JVM` / `Native`):** Invokes `(tx: PgTx, events) => Future[Either[EventStoreError, Unit]]` on the caller's `ExecutionContext` (handed off off the dispatcher thread), attaches `.recover` + `.andThen` to mark `tx` inactive and submit `OP_PG_PROJ_COMPLETE`, and relies on MoonBit's per-`tx_id` `@async.Queue` FIFO serialization + `callback_timeout_ms` safety net against abandoned `Future`s.
- **Rationale:** Completely eliminates event-loop stalling and cross-store deadlocks in SQLite, guarantees strict per-connection FIFO serialization on `PgConn`, handles abandoned `Future`s via bounded rollback timeouts, and deletes three extra C-ABI functions (`eventing_native_sqlite_tx_call`, `eventing_native_reply_free`, `eventing_native_sqlite_projection_complete`).

#### Inline projection interaction flow

```mermaid
sequenceDiagram
  participant Scala as Scala Caller / Callback Pool
  participant Disp as Host Session Dispatcher
  participant Shim as C Shim (ExternalEventLoop + Session Queue)
  participant Mbt as MoonBit Runtime Thread

  Note over Scala,Mbt: Unified non-blocking @async.Queue suspension (SQLite & PostgreSQL)
  Scala->>Shim: eventing_native_submit(session, APPEND)
  Shim->>Mbt: signal ExternalEventLoop condvar -> spawn coroutine
  Mbt->>Mbt: BEGIN + INSERT + suspend on tx_queue.get() (with timeout)
  Mbt->>Shim: push PROJ_INVOKE(session, tx_id, events)
  Shim->>Disp: eventing_native_next_event(session)
  Disp->>Scala: hand off off-dispatcher to callback executor
  Scala->>Shim: eventing_native_submit(session, TX_EXECUTE, tx_id)
  Shim->>Mbt: route to tx_queue (FIFO serialized on that tx; loop stays free)
  Mbt->>Shim: push RESPONSE -> off-dispatcher completes tx Future
  Scala->>Shim: eventing_native_submit(session, PROJ_COMPLETE, tx_id, Right(()))
  Shim->>Mbt: tx_queue receives Complete -> COMMIT -> push RESPONSE
  Shim->>Disp: completes append Future[Either[E, AppendResult]]
```

---

### JS-1. Scala.js `@JSImport` facades over `@moonrockz/eventing*/bridge`

- **Owner / Call:** `Call`
- **Decision:**
  - `eventing-core` and `eventing-testing` do not force a consumer linker `ModuleKind`; `sdks/scala/build.sbt` configures `ModuleKind.ESModule` for workspace Scala.js tests, and adapter READMEs document that consumers of `eventing-indexeddb`, `eventing-jsonl`, and `eventing-sqlite` on Scala.js MUST configure `scalaJSLinkerConfig ~= (_.withModuleKind(ModuleKind.ESModule))` (because `@moonrockz/eventing*/bridge` exports use ESM `"import"` conditions) and install the matching `@moonrockz/eventing-<adapter>@X.Y.Z` npm package (plus `@sqlite.org/sqlite-wasm` for SQLite).
  - Place the workspace private npm manifest at **`sdks/scala/package.json`** (an ancestor directory of `sdks/scala/modules/*/js/target/...`) with `"private": true` and `"file:../ts/packages/eventing*"` local dependencies (plus `fake-indexeddb@6.2.9` and `@sqlite.org/sqlite-wasm@3.54.1-build1`) so Node.js ESM bare-specifier resolution locates `sdks/scala/node_modules/@moonrockz/*` automatically during `sbt` Scala.js tests without `NODE_PATH` hacks. Because it uses `file:` links to the lockstep-versioned `sdks/ts/packages/*`, `scripts/versions.mbtx` does not need to rewrite `sdks/scala/package.json`.
  - `eventing-indexeddb` (`JSPlatform` only) declares `@js.native @JSImport("@moonrockz/eventing-indexeddb/bridge", "indexedDbBridge")`, contains zero Node.js imports, verifies `indexedDbBridge.wireVersion == 1`, and wraps `IdbEnvironment`, `IndexedDbConfig`, `IndexedDbStore.open`, immutable `withInlineProjection`, `readProjection`, `subscribe`, `close`, `isClosed`, and `closeReason`.
  - `eventing-jsonl` (JS side) declares `@js.native @JSImport("@moonrockz/eventing-jsonl/bridge", "jsonlBridge")` for Node.js `>= 22.12.0`.
  - `eventing-sqlite` (JS side) declares `@js.native @JSImport("@moonrockz/eventing-sqlite/bridge", "sqliteBridge")` for Node.js `>= 22.12.0`, checks `process.env.MOONSQLITE_ENGINE` before `open` and resolves `@sqlite.org/sqlite-wasm/package.json` via `createRequire(import.meta.url)` when unset (returning `Left(SqliteOpenError.DriverError(...))` if absent), enforces `inInlineProjection` re-entrancy and stale-`tx` guards in Scala, and delegates `SqliteConfig.file(...)` to MoonBit (returning `Left(SqliteOpenError.UnsupportedTargetStorage("js", _))`).
- **Rationale:** Reuses the shipped `bindings/js/` ESM bundles directly with zero Node.js ESM path hacks and clean consumer documentation.

---

### ADP-1. Full PostgreSQL Scala 3 surface on JVM and Scala Native

- **Owner / Call:** `Call`
- **Decision:** Expose the full `moonrockz/eventing-postgres` contract in `eventing-postgres` (`JVMPlatform`, `NativePlatform`) backed by `bindings/native/`:
  - Validated smart-constructor config types (`PgSchemaName`, `TablePrefix`, `PgChannelName`, `DurationMillis`, `AdvisoryLockKey`, `SqlState`, `PgXid8`, `PgTxSnapshot`, `PgConnectionConfig`, `PoolConfig`, `PgStoreConfig`, `GapPolicy`).
  - `PgPool` (`open`, `execute`, `query`, `idleCount`, `inUseCount`, `openCount`, `maxSize`, `isClosed`, `close`), `PgSchemaBootstrap` (`ensureSchema`, `ensureLayout`).
  - `PgEventStore` (`open`, `archiveStream`, `isStreamArchived`, `withInlineProjection`, `withTransaction`, `EventStore` impl), `PgCheckpointStore`, `PgSnapshotStore`, and FIFO-serialized `PgTx` (`execute`, `query`, `queryOne`, `executeSql`, `querySql`, `queryOneSql`, `appendInTx`, `loadCheckpoint`, `saveCheckpoint`).
  - `PgNotificationListener` (`connect`, `nextNotification(timeout)`, `backendPid`, `channel`, `isClosed`, `close`).
  - `PgLeaderCoordinator` (`tryAcquire`, `tryAcquireForProjection`) and `PgLeaderLease` (`verifyHeld`, `release`, `close`, `backendPid`, `lockKey`, `isReleased`).
  - **`GapAwareCatchUp[E]` without callbacks across FFI (preserving zero edits to `pkgs/`):** Because `PgEventStore::read_all_with_snapshot` and its row-decoder helpers are private inside `pkgs/eventing-postgres`, `bindings/native/bridge/` implements `OP_PG_READ_ALL_WITH_SNAPSHOT` directly over the public `store.pool().query(...)` and `store.layout()` APIs using the exact 16-column MVCC `WITH snap AS (SELECT pg_snapshot_xmin(pg_current_snapshot())::text, pg_snapshot_xmax(pg_current_snapshot())::text), batch AS (...)` query and decoding rows with the public `@sql.decode_pg_payload`, `@sql.decode_pg_metadata`, `@sql.PgTxSnapshot::parse`, and `@eventing.*` constructors (verified by a Docker parity test comparing `OP_PG_READ_ALL_WITH_SNAPSHOT` + Scala `GapAwareCatchUp` against MoonBit's `GapAwareCatchUp` on identical PostgreSQL data). `eventing-postgres` runs `GapAwareCatchUp[E]` in pure Scala using a faithful port of `pkgs/eventing-postgres/sql`'s pure `SequenceGapTracker` state machine (verified against MoonBit's `SequenceGapTracker` via dedicated `OP_PG_GAP_STEP` parity tests), directly invoking the user's `EventCodec[E]`, `CheckpointStore`, handler, and `Clock` (so `Clock.custom` advances naturally on every poll without freezing!). *(Owner note: if preferred, we can alternatively relax the non-goal and expose `pub async fn PgEventStore::read_all_with_snapshot` directly in `pkgs/eventing-postgres`.)*
  - Verified against real PostgreSQL Docker containers in `sdks/scala/modules/conformance/` (skipping explicitly locally when Docker is absent; failing when `EVENTING_REQUIRE_DOCKER=true` in CI).
- **Rationale:** Gives JVM and Scala Native backend services complete parity with MoonBit's production PostgreSQL adapter without JDBC drivers, HikariCP, or cross-FFI handler callbacks.

---

### PKG-1. JVM native binary packaging in `eventing-native-runtime`

- **Owner / Call:** `Owner`
- **Decision:** Bundle compressed platform-specific shared libraries (`libeventing_native.{so,dylib,dll}`) for `linux-x86_64`, `linux-aarch64`, `osx-aarch64`, and `windows-x86_64` directly inside the `eventing-native-runtime` JVM JAR under `META-INF/native/shared/<os>-<arch>/` (~3.5 MB compressed total across all four targets), alongside SHA-256 checksums. At runtime, `NativeLibraryLoader` resolves the library in order: (1) explicit `-Deventing.native.lib=<path>` system property or `EVENTING_NATIVE_LIB` environment variable, (2) extracting the host-matched `META-INF/native/shared/<os>-<arch>/` binary into a content-addressed directory (`<tmpdir>/eventing-native-<sha256-prefix>/libeventing_native.<ext>`, honoring `-Deventing.native.tmpdir` / `EVENTING_NATIVE_TMPDIR` for `noexec` `/tmp` environments, verifying SHA-256, reusing existing verified files across runs, and sweeping stale versions rather than relying on Windows `deleteOnExit` for loaded DLLs). Document JDK 22+ and `--enable-native-access=ALL-UNNAMED` clearly in module READMEs.
- **Rationale:** `sbt` does not automatically resolve Maven OS-activated classifier profiles without third-party plugins. A single zero-config JAR (the proven `org.xerial:sqlite-jdbc` pattern) lets JVM users add one `libraryDependencies += "io.github.moonrockz.eventing" %% "eventing-sqlite" % "X.Y.Z"` line with zero extra build configuration while supporting `noexec` `/tmp`, Windows DLL locking, and custom/musl overrides cleanly.
- **Alternatives considered:** Publishing four separate Maven classifier JARs (`linux-x86_64`, `linux-aarch64`, `osx-aarch64`, `windows-x86_64`). Rejected as default due to `sbt` consumer ergonomics.

---

### PKG-2. Scala Native static archive (`libeventing_native.a`) distribution

- **Owner / Call:** `Owner`
- **Decision:** Package target-matched `libeventing_native.a` archives inside `eventing-native-runtime` under **`META-INF/native/static/<os>-<arch>/libeventing_native.a`** (strictly separate from `shared/`, with symbol localization on Linux and macOS; Windows static archives are not symbol-localized) and attach them to GitHub Releases. Inside this workspace (`sdks/scala/build.sbt`), `mise run build:scala` builds `libeventing_native.a` for the host target into `sdks/scala/native-libs/static/<os>-<arch>/` and wires that static-only directory (or explicit archive path) plus OS system flags (`-lm`, `-lpthread`, `-ldl` on Linux; `-lm`, `-lpthread` on macOS) into `nativeConfig.linkingOptions`. For external Maven Central Scala Native consumers, `sdks/scala/README.md` documents a copy-pasteable 8-line `sbt` task that extracts the host-matched `META-INF/native/static/<os>-<arch>/libeventing_native.a` from the `eventing-native-runtime` dependency JAR into `target/eventing-native-static/` and adds `-L` plus system link flags to `nativeConfig.linkingOptions` (with `nativeConfig ~= (_.withMultithreading(true))`). Note `moonpostgres` is pure MoonBit (`moontls`) with zero OpenSSL runtime dependency.
- **Rationale:** Delivers self-contained single-binary Scala Native executables without symbol collisions, dynamic-link accidents, or requiring MoonBit on consumer machines, while deferring a separate `sbt-eventing-native` plugin until adoption warrants it.
- **Alternatives considered:** Shipping a separate `sbt-eventing-native` plugin in this change, or loading `.so`/`.dylib` dynamically via `dlopen` on Scala Native. Rejected to keep scope focused and preserve Scala Native's static-binary advantage.

---

### VER-1. Lockstep versioning, `scripts/scala.mbtx`, and `mise` tasks

- **Owner / Call:** `Call`
- **Decision:**
  - Add `sdks/scala/version.sbt` (`ThisBuild / version := "X.Y.Z"`, taking precedence over `sbt-dynver`) to `scripts/versions.mbtx` (`check` and `set`, plus `scripts/features/versions.feature` and unit tests). `sdks/scala/package.json` uses `"file:../ts/packages/eventing*"` links for local workspace testing and stays private/unversioned.
  - Add `scripts/scala.mbtx` (with unit tests per `CODING_STANDARDS.md`) and Windows-safe executable `mise` file tasks under `.config/mise/tasks/`:
    - `.config/mise/tasks/build/scala` (`mise run build:scala`): runs `mise run build:ts` first (building `bindings/js/*` AND compiling `sdks/ts/packages/*/dist/` via `bun install` + `tsc`, required before `sdks/scala/package.json` `file:` links can resolve `./dist/...`), builds `bindings/native/bridge/` (symbol-localized static `.a` staged in `sdks/scala/native-libs/static/<os>-<arch>/` and `-fPIC` symbol-filtered shared library staged in `sdks/scala/native-libs/shared/<os>-<arch>/`), runs `npm install` in `sdks/scala/`, and runs `sbt compile`.
    - `.config/mise/tasks/lint/scala` (`mise run lint:scala`): verifies `bindings/js/wire/vectors_data.mbt` matches `vectors.json`, asserts `sbt "show version"` matches `moon.mod`, runs `sbt scalafmtCheckAll`, runs `sbt "Test / compile"` with `-Werror` across JVM/JS/Native, verifies `eventing-core` POM has zero third-party runtime dependencies, and verifies both `libeventing_native.{so,dylib,dll}` AND `libeventing_native.a` (on Linux/macOS) export only `eventing_native_*` symbols.
    - `.config/mise/tasks/test/scala` (`mise run test:scala`): runs with `Test / fork := true` on JVM (`--enable-native-access=ALL-UNNAMED`), executing MUnit unit tests, golden wire vector tests, live cross-implementation MoonBit primitive parity tests (`OP_CORE_VALIDATE_PRIMITIVE` on JVM/Native; `@moonrockz/eventing/bridge` on JS), `DeciderRunner`/`CatchUpRunner` parity tests, JVM `SIGTERM` subprocess test, and the shared Scala `EventStore` conformance suite across JVM, Scala.js (Node.js with `fake-indexeddb` and `@sqlite.org/sqlite-wasm`), and Scala Native (including PostgreSQL Docker tests when Docker is available or `EVENTING_REQUIRE_DOCKER=true`).
    - `.config/mise/tasks/pack/scala` (`mise run pack:scala`): runs `mise run pack:ts` (producing local `@moonrockz/eventing*@X.Y.Z` `.tgz` tarballs since `X.Y.Z` is unpublished before release), runs `sbt publishLocal` into an isolated local Ivy/Maven repository, and compiles/runs an external consumer `sbt` project outside `sdks/scala/` across JVM, Scala.js (`ESModule`, installing the local `.tgz` tarballs), and Scala Native (linking statically against the extracted `libeventing_native.a`) verifying every `io.github.moonrockz.eventing` artifact resolves strictly from the local staging repo.
    - `.config/mise/tasks/release/publish-maven` (`mise run release:publish-maven`): imports `PGP_SECRET` into `gpg` (explicitly replacing the GPG setup `sbt ci-release` would otherwise run), verifies `sbt "show version"` matches target `X.Y.Z` (`sdks/scala/build.sbt` sets `ThisBuild / publishTo := localStaging.value` and Sonatype Central Portal credentials from `SONATYPE_USERNAME`/`SONATYPE_PASSWORD`), runs `sbt "publishSigned; sonaRelease"` directly (with `--dry-run` validating local staging without uploading), and verifies the published version is accepted on Sonatype Central Portal rather than silently no-oping.
  - **Test locations (documented exception to `openspec/config.yaml`):** Four-target MoonBit PostgreSQL wire property laws live in `tests/scala-bridge-laws/` (inside the MoonBit `tests/` module). Standalone native C-ABI tests live under `bindings/native/bridge/c_tests/` (since `moon test` already initializes `curr_loop`). Scala runtime tests (unit, wire, parity, and cross-platform conformance) live in `sdks/scala/` because `tests/` is a MoonBit workspace module in `moon.work`.

---

### REL-1. CI (`ci-ok`) and gated Sonatype Central Portal release workflow

- **Owner / Call:** `Owner`
- **Decision:**
  - **`.github/workflows/ci.yml`:** Add a `scala` job (`needs: [lint]`, with Docker available and `EVENTING_REQUIRE_DOCKER: 'true'`, caching `~/.cache/coursier` and `~/.sbt`) running `mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, and `mise run pack:scala`, and add `scala` to `ci-ok`'s `needs`.
  - **`.github/workflows/release.yml`:**
    - Add a dedicated multi-platform native build & smoke-test matrix (`scala-native-libs`, `needs: [validate]`) compiling `libeventing_native.{a,so,dylib,dll}` on `ubuntu-latest` (`linux-x86_64`, glibc <= 2.28 via Zig), `ubuntu-24.04-arm` (`linux-aarch64`, glibc <= 2.28 via Zig), `macos-15` (`osx-aarch64`), and `windows-latest` (`windows-x86_64`). **Every** matrix runner executes a native runtime smoke test on its own freshly built binary (loading via JDK 25 Panama FFM, checking `eventing_native_wire_version() == 1`, verifying symbol exports are `eventing_native_*`-only, and running an in-memory SQLite open + append + read round-trip) before uploading its platform bundle.
    - Add a `maven` job (`needs: [validate, scala-native-libs]`) that downloads all four verified platform native bundles into `sdks/scala/native-libs/{shared,static}/`, runs `mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, and `mise run pack:scala`, and uploads the staged Maven repository bundle + static `.a` archives as artifacts.
    - Add a `workflow_dispatch` boolean input `publish_maven` (default `false` until the `io.github.moonrockz` Sonatype Central Portal namespace, `SONATYPE_USERNAME`, `SONATYPE_PASSWORD`, `PGP_PASSPHRASE`, and `PGP_SECRET` secrets are configured).
    - `publish` needs `[validate, windows, site, npm, maven]`; when `!inputs.dry_run && inputs.publish_maven`, it verifies Maven/PGP secrets before any irreversible publish step and runs `mise run release:publish-maven` (`sbt "publishSigned; sonaRelease"` with explicit version check and post-publish verification).
    - Update `scripts/release.mbtx` (`release:github` `--include-maven`, `release:status`, and release notes install snippets for `build.sbt`).
- **Rationale:** Proves every single shipped OS/arch binary loads and runs cleanly on real hardware before publication, avoids `sbt ci-release`'s silent no-op when dispatched without a git tag, and keeps Linux binaries compatible with glibc 2.28+ distributions.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Multi-threaded JVM or Scala Native callers corrupt MoonBit's non-atomic RC or global `curr_loop` | All MoonBit code executes strictly on one dedicated 4 MB-stack daemon thread (`moonbit-eventing-rt`) driven by `@async.set_external_event_loop`; external threads communicate exclusively via mutex-guarded C queues and condvar wakeups (NAT-1). |
| Foreign OS pthread upcall crashes Scala Native Immix/Boehm GC or deadlocks STW safepoints | Zero-upcall per-session event-queue C ABI: Scala Native drains events from a registered Scala `Thread` using `@blocking` C wait (`eventing_native_next_event`), handing completions off to a non-parasitic executor (NAT-1). |
| MoonBit `with_event_loop` captures `SIGINT`/`SIGTERM`/`SIGHUP` or `poll`/`main` raises into `exit(1)`/`panic()` | Call `@signal.set_global_cancellation_signals([])` before starting the loop (leaving `SIGINT`/`SIGTERM`/`SIGHUP` intact; `sigwait` waits only on self-sent `SIGUSR2`); require total non-raising `actor_main`, `ExternalEventLoop::poll` (with `wakeup_pending` flag and non-blocking `Some(0)`), and `terminate`; verify JVM `SIGTERM` shutdown hooks in a subprocess test; track `#doc(hidden)` `run_async_main` coupling on toolchain upgrades (NAT-1). |
| Exported `sqlite3_*`, `mi_*`, or `moonbit_*` symbols collide with other native libs in JVM or Scala Native | Shared libraries (`--version-script` / `-exported_symbols_list` / `.def` on all platforms) and static archives on Linux/macOS (`ld -r` + symbol localization; Windows static archives are not symbol-localized) export only `eventing_native_*`, verified by `mise run lint:scala` and per-platform release smoke tests (NAT-1, PKG-2, VER-1). |
| Inline projections stall the MoonBit event loop, desynchronize `PgConn`, leak abandoned transactions, or trigger false re-entrancy across threads | Both SQLite and PostgreSQL inline projections suspend on per-`tx_id` `@async.Queue` (FIFO serialized, bounded by `callback_timeout_ms`, never blocking the MoonBit event loop); SQLite JVM/Native uses `ThreadLocal[Set[Long]]` re-entrancy detection rather than a shared boolean (NAT-2). |
| Two JVM classloaders share one native library and steal each other's events | Per-session `eventing_native_open_session()` / `close_session()` isolate outbound event queues and handle ownership per runtime instance; `Test / fork := true` is enabled in `sdks/scala/build.sbt` (NAT-1). |
| Pure Scala 3 `eventing-core` validation, Unicode whitespace, JSON number precision, or metadata ordering drifts from `pkgs/eventing/` | Exact MoonBit Unicode `White_Space` port, `JsonValue.Num(value, repr)` text preservation, `ListMap` metadata ordering, live cross-implementation MoonBit primitive parity tests, shared `vectors.json` golden tests, and the 5-store Scala conformance suite run on every CI build (COR-1, COR-2, WIR-1). |
| Linux shared library built on `ubuntu-latest` requires glibc 2.39 and fails on RHEL 8 / Debian 11 / AL2023 | Build Linux release binaries with pinned Zig targeting `glibc 2.28` (`x86_64-linux-gnu.2.28` / `aarch64-linux-gnu.2.28`) and verify max glibc symbol versions in `scala-native-libs` (REL-1). |
| `noexec` `/tmp` or Windows loaded-DLL `deleteOnExit` breaks classpath extraction | Content-addressed extraction (`<tmpdir>/eventing-native-<sha256-prefix>/`) with `-Deventing.native.tmpdir` / `EVENTING_NATIVE_TMPDIR` override, SHA-256 verification, reuse, and stale-dir cleanup (PKG-1). |
| `sbt ci-release` silently skips publishing on untagged `workflow_dispatch` runs | `release:publish-maven` runs `sbt "publishSigned; sonaRelease"` directly with `version.sbt` checked against `moon.mod` and verifies publication rather than using tag-gated `ci-release` (VER-1, REL-1). |

## Migration Plan

No breaking changes to existing MoonBit or TypeScript consumers. Existing `pkgs/*`, `bindings/js/`, and `sdks/ts/` behavior remains untouched (with `bindings/js/wire/vectors.json` extended additively with a `"postgres"` key). After merging this change, every PR runs the `scala` CI job inside `ci-ok`, and every release dry-run builds, smoke-tests across all four platforms, and validates local Maven artifacts. Once the `io.github.moonrockz` namespace and Sonatype Central Portal / GPG signing secrets are configured on GitHub Actions, maintainers enable `publish_maven=true` when dispatching `.github/workflows/release.yml` to publish `io.github.moonrockz.eventing` artifacts alongside mooncakes.io and npm.
