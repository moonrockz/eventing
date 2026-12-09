# Design

## Context

`moonrockz/eventing` (`v0.4.0`) is a MoonBit multi-module workspace with five published libraries (`pkgs/eventing`, `pkgs/eventing-sqlite`, `pkgs/eventing-postgres`, `pkgs/eventing-jsonl`, `pkgs/eventing-indexeddb`), a private documentation site (`apps/site`), and private test suites (`tests`). See `proposal.md` for motivation and scope.

Key observed constraints verified against the pinned MoonBit `1.0.0-rc1+3c0520448` toolchain, workspace scripts, and `moondb`/`moonsqlite` source:

1. **Pure core rule (`scripts/validate-packages.mbtx`):** `pkgs/eventing/moon.mod` must maintain zero external dependencies and build/test on `wasm`, `wasm-gc`, `js`, and `native`.
2. **MoonBit JS `foreign_library` (`pkgtype(kind: "foreign_library")` + `#export_name`):**
   - Multiple `foreign_library` packages in a workspace module (`private = true`, `preferred_target = "js"`, `supported_targets = "js"`) build cleanly via `moon build --target js --release` into `_build/js/release/build/moonrockz/eventing-js-bridge/<pkg>/<pkg>.js` (or `.cjs` for `format: "cjs"`), and generate `pkg.generated.mbti` via `moon info`.
   - **Verified compiler quirks:**
     - MoonBit's generated `.d.ts` files type tuples `(A, B)` as `[A, B]` while emitting `{ _0, _1 }` at runtime, and type structs and `Promise` as `any`. Public JS/TS bridge contracts must therefore use JS-native objects built in `extern "js"` glue and hand-written `.d.ts`/`.ts` bridge modules.
     - Uncaught JS exceptions thrown by JS callbacks invoked from MoonBit bypass MoonBit `catch` AND `defer` blocks (which would leave `SqliteDatabase.gate` mutexes held forever). Every JS callback invoked from MoonBit must run inside an `extern "js"` try/catch trampoline.
     - On `js`, `Int64` is backed by `bigint` with unsigned 64-bit wraparound arithmetic (`BigInt.asUintN(64, ...)`), `Int32` accepts JS floats/`NaN`/out-of-range numbers without rejecting them, and `Bytes` is `Uint8Array` (mutable by JS callers).
3. **Actual MoonBit adapter APIs:**
   - `pkgs/eventing-indexeddb/core`: `IndexedDbSchemaVersion` is `Int64` (max `9007199254740991L`); `IndexedDbOpenError::Unavailable(reason~ : String)` carries a `reason` string; `IdbProjectionOp` has two variants (`Put(store~, key~, value~)` and `Delete(store~, key~)`); `IdbEnvironment` holds `{ indexedDB, IDBKeyRange }` (`BroadcastChannel` is always read from `globalThis`); `IndexedDbStore::close` closes the shared underlying open `IDBDatabase` and `BroadcastChannel`.
   - `pkgs/eventing-jsonl/core`: `JsonlConfig` has `root_dir`, `layout` (`SingleLog` | `PerStream`), `sync_policy` (`NoSync` | `Data` | `Full`), `recovery_policy` (`RepairTornTail` | `Strict`), `lock_timeout`, and `stale_lock_ttl`.
   - `pkgs/eventing-sqlite`: uses `moonbitstack/moonsqlite` (which calls CJS `require("node:fs")`, `require("node:path")`, and `require(path.join(dist, "node.mjs"))`, requiring Node >=22.12.0 default `require(esm)`, and caches its boot promise on `globalThis.__moonsqlite`), supports `SqliteStorage::Memory` only on `js`, and uses `@moondb.Value` (12 variants: `Null`, `Bool`, `Int`, `Int64`, `Double`, `Text`, `Blob`, `Time`, `Numeric`, `Uuid`, `Json`, `Array`) and `@moondb.Row { columns, values }`.
4. **Future Scala.js reuse (`add-scala-sdk`, Maven group `io.github.moonrockz.eventing`):** The `./bridge` subpath, `BridgeReply` contract, and golden wire vectors built here will be reused directly by Scala.js `@JSImport` facades in Change 2.

## Goals / Non-Goals

**Goals:**
- Expose `moonrockz/eventing`, `moonrockz/eventing-indexeddb`, `moonrockz/eventing-jsonl`, and `moonrockz/eventing-sqlite` as four strict-TypeScript ESM npm packages (`@moonrockz/eventing`, `@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, `@moonrockz/eventing-sqlite`).
- Keep MoonBit as the single source of truth for domain validation, optimistic concurrency, idempotency, event storage, checkpoints, snapshots, and adapter behavior, with defensive validation, kind-checked handles, and byte copying enforced **inside** the MoonBit bridge so direct `./bridge` callers (including Scala.js) inherit full safety.
- Enforce Domain Modeling Made Functional in TypeScript: opaque branded domain types, smart constructors returning externally tagged camelCase `Result<T, E>`, `bigint` for 64-bit values, copy-on-read binary payloads, deep-frozen `JsonValue`, null-safe `EventMetadata`, and `#private` native handles.
- Verify all four TypeScript stores through one shared TypeScript `EventStore` conformance suite, MoonBit four-target wire property laws in `tests/ts-bridge-laws/`, golden wire vectors, real Chromium Playwright browser tests for IndexedDB, and isolated local-tarball `npm pack` consumer checks.

**Non-Goals:**
- Re-implementing storage engines or wire formats separately in TypeScript.
- CommonJS package consumers (`"type": "module"`, ESM-only packages).
- Adding Scala 3 / Scala.js / Scala Native / JVM Panama FFM bindings in this change (Change 2 `add-scala-sdk`).
- Modifying any existing public MoonBit library package under `pkgs/`.

## Decisions

### Architecture Overview

```mermaid
flowchart TB
  subgraph MB["MoonBit Workspace (pkgs/)"]
    CORE["pkgs/eventing (4-target, 0 deps)"]
    IDB["pkgs/eventing-indexeddb (js + 4-target core/)"]
    JSONL["pkgs/eventing-jsonl (+native+wasm+js + 4-target core/)"]
    SQLITE["pkgs/eventing-sqlite (+native+js)"]
  end

  subgraph BRG["bindings/js (private moonrockz/eventing-js-bridge)"]
    W0["wire/ (4-target pure)"]
    WI["indexeddb_wire/ (4-target pure)"]
    WJ["jsonl_wire/ (4-target pure)"]
    WS["sqlite_wire/ (+native+js)"]
    BC["core_bridge/ (js ESM, sync only)"]
    BI["indexeddb/ (js ESM)"]
    BJ["jsonl/ (js ESM)"]
    BS["sqlite/ (js CJS)"]
  end

  subgraph TS["sdks/ts/packages (ESM npm packages)"]
    TSE["@moonrockz/eventing (., ./memory, ./testing, ./bridge)"]
    TSI["@moonrockz/eventing-indexeddb (., ./bridge)"]
    TSJ["@moonrockz/eventing-jsonl (., ./bridge)"]
    TSS["@moonrockz/eventing-sqlite (., ./bridge)"]
  end

  CORE --> W0
  W0 --> WI & WJ & WS
  IDB --> WI & BI
  JSONL --> WJ & BJ
  SQLITE --> WS & BS
  W0 --> BC
  WI --> BI
  WJ --> BJ
  WS --> BS

  BC --> TSE
  BI --> TSI
  BJ --> TSJ
  BS --> TSS
  TSE -.peerDependencies.-> TSI & TSJ & TSS
```

---

### BRG-1. Private `bindings/js/` module with split wire codecs and `foreign_library` packages

- **Owner / Call:** `Call`
- **Decision:** Add a private MoonBit workspace module `bindings/js/` (`name = "moonrockz/eventing-js-bridge"`, `version = "<workspace>"`, `private = true`, `preferred_target = "js"`) to `moon.work` with **eight** focused packages:
  - **Wire codec packages (pure data serialization, no `foreign_library`):**
    1. `bindings/js/wire/` (all four targets; imports ONLY `moonrockz/eventing` and `moonbitlang/core/json`): core domain primitives, payloads, metadata, envelopes, options, `AppendResult`, `StoredEvent`, `Snapshot`, `EventStoreError`, `CodecError`, `BlobTable`, `WireEnvelope`, and embedded `vectors_data.mbt` synced with `vectors.json`.
    2. `bindings/js/indexeddb_wire/` (all four targets; imports `bindings/js/wire` + `moonrockz/eventing-indexeddb/core`): `IndexedDbConfig` fields, `IndexedDbOpenError`, `IndexedDbConfigError`, `IdbDurability`, `IdbProjectionValue`, `IdbProjectionOp`, `IdbProjectionSnapshot`, `IndexedDbCloseReason`, and `CommitNotification`.
    3. `bindings/js/jsonl_wire/` (all four targets; imports `bindings/js/wire` + `moonrockz/eventing-jsonl/core`): `JsonlConfig` fields, `JsonlLayout`, `SyncPolicy`, `RecoveryPolicy`, `JsonlConfigError`, and `JsonlOpenError`.
    4. `bindings/js/sqlite_wire/` (`supported_targets = "+native+js"`; imports `bindings/js/wire` + `moonrockz/eventing-sqlite` + `moonbitstack/moondb`): `SqliteConfig` fields, `SqliteConfigError`, `SqliteOpenError`, all 12 `@moondb.Value` variants, and `@moondb.Row`.
  - **`js`-only `foreign_library` entry packages (`supported_targets = "js"`, `pkgtype(kind: "foreign_library")`):**
    5. `bindings/js/core_bridge/` (`format: "esm"` — named `core_bridge` to avoid `@core` import alias clashes): synchronous domain constructors, `ExpectedVersion::matches`, `SnapshotPolicy`, `InMemoryEventStore::*_sync`, `InMemoryCheckpointStore::*_sync`, `InMemorySnapshotStore::*_sync`, and `version()` (delegating to `@eventing.version()`). Imports zero `moonbitlang/async` or host-runtime APIs.
    6. `bindings/js/indexeddb/` (`format: "esm"`): IndexedDB config/store/inline-projection/subscribe exports.
    7. `bindings/js/jsonl/` (`format: "esm"`): JSONL config/store exports.
    8. `bindings/js/sqlite/` (`format: "cjs"`): SQLite config/store/inline-projection/query/execute exports.
  - Extend `scripts/validate-packages.mbtx`: add `"bindings"` to `member_roots`, require `private = true` on every `bindings/*/moon.mod`, and reject any `moon.mod` under `pkgs/` that imports `moonrockz/eventing-js-bridge`. Keep `bindings/js/` excluded from `scripts/publish.mbtx` and `scripts/release.mbtx`'s `public_modules`.
  - Compiled release artifacts live at `_build/js/release/build/moonrockz/eventing-js-bridge/<pkg>/<pkg>.js` (and `sqlite/sqlite.cjs`).
- **Rationale:** Separating wire packages by target capability lets `wire/`, `indexeddb_wire/`, and `jsonl_wire/` be tested on all four targets (`wasm`, `wasm-gc`, `js`, `native`) and `sqlite_wire/` on `+native+js`, while keeping `pkgs/eventing/` zero-dependency and preventing browser bundles from pulling in Node.js or SQLite code.

---

### BRG-2. Concrete `BridgeReply` contract, kind-tagged handles, and `./bridge` module layout

- **Owner / Call:** `Call`
- **Decision:**
  - Every `#export_name` function returns a JS-native `BridgeReply<H>` object (or `Promise<BridgeReply<H>>` for async adapter calls), constructed via a small `extern "js"` builder rather than MoonBit tuples or structs:
    ```ts
    export const WIRE_VERSION = 1 as const;

    export interface BridgeReply<H = never> {
      readonly wireVersion: 1;
      readonly json: string;                  // JSON-encoded {"ok": ...} | {"err": ...}
      readonly blobs: readonly Uint8Array[];  // defensive binary sidecar copies
      readonly handle?: H;                    // present only when ok creates/derives a handle
    }
    ```
  - Unit success encodes as `{"ok": null}` in `json` (never `undefined`, which `JSON.stringify` drops).
  - **Kind-tagged handles:** Every handle returned by a bridge is wrapped in a frozen JS tag object `{ readonly __kind: "<HandleKind>", readonly __inner: <moonbit-struct> }` (for example `"InMemoryEventStore"`, `"IndexedDbStore"`, `"JsonlStore"`, `"SqliteDatabase"`, `"SqliteTransaction"`, `"IdbSubscription"`). Every bridge export checks `handle?.__kind === expectedKind` before unwrapping `__inner`, returning `{ err: { storageError: { reason: "invalid handle kind" } } }` instead of throwing `TypeError` if a direct `./bridge` caller mixes handles across adapters.
  - **Concrete `./bridge` file layout:** Do **not** ship MoonBit's auto-generated `.d.ts` or `moonbit.d.ts`. Instead, each npm package contains:
    - `src/bridge/raw.d.ts` (or `src/bridge/raw.d.cts` for `eventing-sqlite`): hand-written ambient declarations matching the staged MoonBit bundle (`raw.js` / `raw.cjs`).
    - `src/bridge/index.ts`: real TypeScript source compiled by `tsc -b` to `dist/bridge/index.js` + `dist/bridge/index.d.ts`. It exports runtime `export const WIRE_VERSION = 1 as const;` and re-exports the typed bridge functions from `./raw.js` (or via `createRequire(import.meta.url)("./raw.cjs")` in `eventing-sqlite`).
    - During `mise run build:ts`, the compiled MoonBit release bundle (`core_bridge.js`, `indexeddb.js`, `jsonl.js`, `sqlite.cjs`) is copied and renamed to `dist/bridge/raw.js` (or `dist/bridge/raw.cjs` for SQLite) right beside `dist/bridge/index.js`.
    - `package.json` `"exports"` maps `"./bridge": { "types": "./dist/bridge/index.d.ts", "import": "./dist/bridge/index.js" }`.
  - Every TypeScript store and subscription class stores the opaque bridge handle inside an ES2022 `#handle` private field.
  - **Stability policy for `./bridge`:** `./bridge` is a versioned low-level interface locked to the exact `@moonrockz/*` semver release (for sibling adapters and Scala.js in this workspace); any breaking wire change increments `WIRE_VERSION`.
- **Rationale:** Eliminates MoonBit `.d.ts` tuple/struct/Promise mismatches, provides real runtime `WIRE_VERSION` and matched `.js`/`.d.ts` filenames, prevents cross-adapter handle confusion for direct `./bridge` callers (including Scala.js), and lets JS GC reclaim unreachable handles natively.

---

### BRG-3. Guarded JS callback trampolines, `Clock` concurrency policy, and MoonBit-side defensive validation

- **Owner / Call:** `Call`
- **Decision:**
  1. **Guarded JS callback trampolines (`extern "js"`):** Every JS callback invoked from MoonBit (`IndexedDbInlineProjection.keysToRead`, `IndexedDbInlineProjection.project`, SQLite inline projection callback, and `IndexedDbStore.subscribe` listener) runs inside an `extern "js"` `try { ... } catch (e) { ... }` trampoline that:
     - Converts any thrown JS value into a data-only failure reply (`{ ok: false, error: formatJsError(e) }`) so NO JS exception ever unwinds past MoonBit `catch` or `defer` blocks (guaranteeing `SqliteDatabase.gate` mutexes and IndexedDB/SQLite transactions always roll back and release cleanly).
     - For synchronous callbacks (`keysToRead`, `project`, and SQLite inline projections), detects thenables (`value != null && typeof value.then === "function"`) and returns `{ ok: false, error: "synchronous inline projection callback returned a Promise/thenable" }` before aborting or rolling back the transaction cleanly.
     - For `subscribe` listeners, catches and isolates listener throws so a buggy listener never crashes the `BroadcastChannel` handler or prevents other listeners from receiving the notification.
  2. **`Clock` and `IdGenerator` policy:**
     - `Clock` supports `Clock.system()`, `Clock.fixed(timestamp)`, and `Clock.custom(fn: () => Timestamp)` (plus `FakeClock` in `@moonrockz/eventing/testing`, which holds an SDK-owned validated `Timestamp` slot).
     - `Clock.system()`, `Clock.fixed(ts)`, and `FakeClock` are **total and non-throwing** inside MoonBit (`system` reads `BigInt(Date.now())`; `fixed`/`FakeClock` read the validated `Timestamp` slot directly — no per-store write serialization needed).
     - When a store is configured with `Clock.custom(fn)`:
       - Each underlying open database/store handle owns a dedicated MoonBit `Ref[Timestamp]` clock slot (created at store open) and one shared TypeScript async serialization queue (`#clockWriteQueue`) shared across `eventStore()`, `checkpointStore()`, and any views derived via `withInlineProjection(...)`.
       - Every clock-reading write operation (`eventStore.append` **and** `checkpointStore.save`) chains onto the shared `#clockWriteQueue` (after any synchronous `#inInlineProjection` re-entrancy check) so two concurrent writes on the same database handle never overwrite each other's clock slot while awaiting IndexedDB/JSONL/SQLite I/O.
       - Inside the serialized critical section, **before** invoking MoonBit, the TypeScript wrapper calls `fn()` inside `try/catch` and verifies the returned value is an authentic branded `Timestamp`. If `fn` throws or returns an invalid value, it immediately resolves to `{ err: { storageError: { reason } } }` **without calling MoonBit or opening any transaction/lock**. When valid, it writes the sampled timestamp into the store's clock slot and executes the MoonBit write, releasing `#clockWriteQueue` in `finally`.
     - `IdGenerator` **never crosses the JS FFI boundary**: `DeciderRunner` runs in TypeScript (TS-2) and stamps concrete validated `EventId` values onto each `ProposedEvent` before calling `store.append`.
  3. **MoonBit-side defensive integer & byte validation:**
     - Inside `bindings/js/wire/` and every bridge entry point, MoonBit defensively copies every incoming and outgoing `Bytes` buffer (`clone_bytes` / `Bytes::makei`), parses `Int64` from decimal strings (`parse_int64_decimal`, rejecting anything outside `[-2^63, 2^63 - 1]`), and validates `Int32` from JSON numbers (rejecting non-integers, `NaN`, `Infinity`, and values outside `[-2^31, 2^31 - 1]`).
     - TypeScript smart constructors also perform fast client-side bounds checks (`Number.isInteger`, `INT32_MIN..INT32_MAX`, `INT64_MIN..INT64_MAX`) and `Uint8Array.from(...)` copying, giving double defense for direct `./bridge` callers (including Scala.js).
- **Rationale:** Closes the verified `catch`/`defer` bypass and `TypeError: Cannot convert to BigInt` bugs, prevents SQLite gate deadlocks, eliminates concurrent `Clock.custom` races across `append` and `checkpointStore.save`, and keeps custom clocks fail-closed.

---

### DTO-1. Single camelCase externally tagged union convention and embedded golden wire vectors

- **Owner / Call:** `Owner` (explicit owner preference for externally tagged unions)
- **Decision:** Use **camelCase externally tagged objects everywhere** — identically on both the MoonBit wire JSON and the public TypeScript API. Every unit enum variant encodes consistently as a single-key object with an empty object payload (`{"strict": {}}`, `{"noSync": {}}`, `{"any": {}}`, `{"null": {}}`) — zero bare-string special cases:
  - `Result<T, E>`: `{ readonly ok: T } | { readonly err: E }` (`Result.isOk(r)` checks `"ok" in r`, never truthiness; unit `ok` is `{"ok": null}` on wire and `{ ok: undefined }` in TS).
  - `ExpectedVersion`: `{ readonly any: Record<string, never> } | { readonly noStream: Record<string, never> } | { readonly streamExists: Record<string, never> } | { readonly exact: StreamVersion }`.
  - `Payload`: `{ readonly json: JsonValue } | { readonly binary: BinaryPayload }` (on wire: `{"json": <val>}` or `{"binary": {"blobIndex": 0, "contentType": "..."}}`).
  - `ReadDirection`: `{ readonly forward: Record<string, never> } | { readonly backward: Record<string, never> }`.
  - `CommandOutcome<S, E, R>`: `{ readonly accepted: { readonly state: S; readonly events: readonly StoredEvent<E>[] } } | { readonly noOp: { readonly state: S } } | { readonly rejected: { readonly rejection: R } }`.
  - `EventStoreError`: `{ readonly concurrencyConflict: { readonly streamId: StreamId; readonly expected: ExpectedVersion; readonly actual?: StreamVersion } } | { readonly duplicateEventId: { readonly streamId: StreamId; readonly eventId: EventId } } | { readonly codecError: CodecError } | { readonly invalidStream: { readonly streamId: StreamId; readonly reason: string } } | { readonly storageError: { readonly reason: string } }`.
  - `BddAssertionError`: `{ readonly eventsMismatch: { readonly expected: string; readonly actual: string } } | { readonly unexpectedEvents: { readonly actual: string } } | { readonly unexpectedRejection: { readonly expected: string; readonly actual: string } } | { readonly expectedRejection: { readonly expected: string; readonly actual: string } } | { readonly rejectionMismatch: { readonly expected: string; readonly actual: string } }`.
  - Adapter unions match actual MoonBit enums verbatim in camelCase:
    - **IndexedDB:** `IndexedDbOpenError` (`unavailable: { reason }`, `unsupportedSchemaVersion: { found, maxSupported }`, `versionTooLow: { requested, existing }`, `blocked: { reason }`, `upgradeAborted: { reason }`, `missingProjectionStore: { name }`, `missingEventingStores: { reason }`, `storageError: { reason }`); `IdbDurability` (`strict: {}` | `relaxed: {}` | `default: {}`); `IdbProjectionValue` (`json: JsonValue` | `binary: BinaryProjectionValue`); `IdbProjectionOp` (`put: { store, key, value }` | `delete: { store, key }`); `IndexedDbCloseReason` (`explicit: {}` | `versionChange: {}` | `abnormal: {}`).
    - **JSONL:** `JsonlLayout` (`singleLog: {}` | `perStream: {}`); `SyncPolicy` (`noSync: {}` | `data: {}` | `full: {}`); `RecoveryPolicy` (`repairTornTail: {}` | `strict: {}`); `JsonlOpenError` (`layoutMismatch` | `unsupportedFormatVersion` | `corruptManifest` | `corruptLog` | `lockTimeoutExceeded` | `ioError`).
    - **SQLite:** `SqliteStorage` (`memory: {}` | `file: { path, journalMode }`); `FileJournalMode` (`wal: {}` | `delete: {}`); `SqliteOpenError` (`unsupportedTargetStorage` | `unsupportedSchemaVersion` | `driverError`); `SqliteValue` (all 12 `@moondb.Value` variants: `null: {}`, `bool: boolean`, `int: number`, `int64: bigint`, `double: number` [wire encodes finite doubles as JSON numbers and `"NaN"` / `"Infinity"` / `"-Infinity"` strings for non-finite IEEE-754 values], `text: string`, `blob: BinaryValue`, `time: string`, `numeric: string`, `uuid: BinaryValue`, `json: string`, `array: readonly SqliteValue[]`); `SqliteRow`: `{ readonly columns: readonly string[]; readonly values: readonly SqliteValue[]; get(index: number): Result<SqliteValue, EventStoreError>; byName(name: string): SqliteValue | undefined }`.
  - **Golden wire vectors across all four MoonBit targets (no filesystem on `wasm`/`wasm-gc`):** Commit `bindings/js/wire/vectors.json` as the canonical source of truth AND commit a generated `bindings/js/wire/vectors_data.mbt` exporting `pub let golden_vectors_json : String` (regenerated by `moonx scripts/toolchain.mbtx scripts/ts.mbtx sync-vectors`). `tests/ts-bridge-laws/` reads `@wire.golden_vectors_json` purely in memory across `wasm`, `wasm-gc`, `js`, and `native`; TypeScript tests read `bindings/js/wire/vectors.json`; and `mise run lint:ts` checks that `vectors_data.mbt` is byte-for-byte in sync with `vectors.json`.
  - Under `exactOptionalPropertyTypes: true`, optional object fields are omitted when absent on both wire JSON and TS option objects (and optional accessors return `T | undefined`).
- **Rationale:** One casing and uniform `{"variant": {}}` unit encoding eliminate schema-aware key translation bugs, handle non-finite SQLite doubles losslessly in JSON, and let `wasm`/`wasm-gc` tests verify the exact same golden vectors as TypeScript and Scala.js.

---

### DTO-2. Deep immutability and numeric precision in TypeScript

- **Owner / Call:** `Call`
- **Decision:**
  - **64-bit `bigint`:** `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `Timestamp`, and `IndexedDbSchemaVersion` are branded `bigint` values (`Int64`, with `IndexedDbSchemaVersion` bounded `[1n, 9007199254740991n]`). Wire JSON carries `Int64` as decimal strings (`"9007199254740993"`).
  - **32-bit `number`:** `BatchSize`, `SchemaVersion`, `RetryPolicy.maxAttempts`, `BusyTimeout`, `LockTimeout`, `StaleLockTtl`, and `SqliteValue.int` are `number` validated as exact 32-bit integers (`Number.isInteger(n) && n >= -2147483648 && n <= 2147483647`).
  - **Immutable binary payloads (`BinaryPayload` / `BinaryValue`):** Holds its copied `Uint8Array` in a `#bytes` private field and exposes `readonly byteLength: number` and `toBytes(): Uint8Array` (returning a fresh `Uint8Array.from(this.#bytes)` copy on every read; `BinaryPayload` also exposes `readonly contentType: ContentType`). The same copy-on-read pattern applies to `IdbProjectionValue` `binary` and `SqliteValue` `blob`/`uuid`.
  - **Immutable JSON payloads:** `Payload.json(value)` validates JSON-serializability (rejecting `NaN`, `Infinity`, functions, symbols, `undefined` object values) and returns a defensively deep-cloned, recursively `Object.freeze`d `JsonValue`.
  - **Prototype-safe `EventMetadata`:** Stores custom entries in a private `Map<string, string>` (immune to `"__proto__"` keys) and exposes `get(key)`, `contains(key)`, `entries(): readonly (readonly [string, string])[]`, `toMap(): Map<string, string>`, `withCustom`, `withoutCustom`, `withCorrelationId`, and `withCausationId`.
- **Rationale:** Prevents in-place mutation of `StoredEvent`/`Snapshot` bytes or JSON objects and eliminates prototype pollution via user metadata keys.

---

### TS-1. Workspace tooling (`bun` + `node --test` + `tsc`), package layout, and build resolution

- **Owner / Call:** `Call`
- **Decision:**
  - **Package manager & test runner:** Use **Bun (`bun@1.4.5`, already pinned in `.config/mise/config.toml` and `apps/site`)** for `sdks/ts/` dependency installation with a committed `sdks/ts/bun.lock` (`bun install --frozen-lockfile`), **`node --test`** over compiled JS for running unit/conformance/browser tests, and **`npm pack` / `npm install` / `npm publish`** for real npm tarball verification and publication. Pin `"playwright": "1.64.1"` in `sdks/ts/package.json` to match `apps/site/package.json` so CI shares `~/.cache/ms-playwright`.
  - **TypeScript build layout:**
    - `sdks/ts/tsconfig.base.json` sets `strict: true`, `exactOptionalPropertyTypes: true`, `noUncheckedIndexedAccess: true`, `target: "ES2023"`, `module: "NodeNext"`, `moduleResolution: "NodeNext"`, `declaration: true`, `declarationMap: false`, `sourceMap: false`.
    - `mise run build:ts` runs:
      1. `moon build --target js --release` for `bindings/js/{core_bridge,indexeddb,jsonl,sqlite}`.
      2. Copies each compiled bundle from `_build/js/release/build/moonrockz/eventing-js-bridge/<pkg>/` into `sdks/ts/packages/<name>/dist/bridge/raw.js` (and `raw.cjs` for `eventing-sqlite`), plus copies `src/bridge/raw.d.{ts,cts}` into `dist/bridge/`.
      3. Runs `tsc -b` across `sdks/ts/` (which compiles `src/bridge/index.ts` → `dist/bridge/index.js` + `dist/bridge/index.d.ts` resolving `./raw.js` / `./raw.cjs` cleanly against `src/bridge/raw.d.{ts,cts}`).
  - **Package metadata & dependency pins:**
    - Every package ships its own `LICENSE` (copied from repo root) and `README.md`, sets `"files": ["dist", "README.md", "LICENSE"]`, `"type": "module"`, and explicit `"engines"`: `>=20.0.0` on `@moonrockz/eventing` and `@moonrockz/eventing-indexeddb`, `>=22.12.0` on `@moonrockz/eventing-jsonl` and `@moonrockz/eventing-sqlite`.
    - `"sideEffects": false` on `@moonrockz/eventing`, `@moonrockz/eventing-indexeddb`, and `@moonrockz/eventing-jsonl` (omitted on `@moonrockz/eventing-sqlite` since opening may set `MOONSQLITE_ENGINE`).
    - All three adapter packages declare `"@moonrockz/eventing": "<X.Y.Z>"` in **`peerDependencies`** (updated in lockstep by `scripts/versions.mbtx`) and `"@moonrockz/eventing": "workspace:*"` in **`devDependencies`** (for local workspace typechecking/testing, never rewritten by `versions.mbtx` and ignored by npm consumers on install).
- **Rationale:** Single committed lockfile, zero extra bundler or test-runner bloat, clean `tsc -b` resolution for `./bridge`, and zero duplicate-install brand mismatches.

---

### TS-2. Hybrid execution split and MoonBit behavioral parity

- **Owner / Call:** `Call`
- **Decision:**
  - All 15 domain primitive parsers, `ExpectedVersion.matches`, `SnapshotPolicy.shouldSnapshot`, wire codecs, and all four `EventStore`/`CheckpointStore`/`SnapshotStore` implementations execute in MoonBit through `bindings/js/`.
  - Generic higher-order functional abstractions (`Decider<C, S, E, R>`, `View<S, E>`, `Reactor<E, C>`, `EventCodec<E>`, `Upcaster`, `SnapshotCodec<S>`, `DeciderRunner<C, S, E, R>`, `CatchUpRunner<E>`, `projectStream`, `given(...)`, `FakeClock`, `SequentialIdGenerator`) live in TypeScript so user domain types `C, S, E, R` and custom TypeScript `EventStore` implementations remain natively typed and composable.
  - **Parity safeguard:** `sdks/ts/tests/parity.test.ts` mirrors every behavioral scenario in `tests/core-acceptance/` (optimistic concurrency retry count and exhaustion, `NoOp` and `Rejected` skipping append, snapshot read + interval cadence save, upcaster pipeline ordering, `CatchUpRunner` batch pagination + checkpoint resume + `streamType` filter) so any behavioral drift from MoonBit fails CI.
  - **BDD comparison (`given`):** `thenEvents` and `thenRejected` use deterministic structural deep equality (supporting primitives, `bigint`, `Uint8Array`, arrays, plain objects, `Map`, `Set`) with an optional custom `equals?: (a, b) => boolean` override, returning `Result<void, BddAssertionError>`.
  - **Test locations (documented exception to `openspec/config.yaml`):** MoonBit four-target wire round-trip and boundary property laws live in `tests/ts-bridge-laws/` (part of the MoonBit `tests/` module). TypeScript runtime tests (unit, parity, 4-store conformance, and Chromium Playwright browser tests) live under `sdks/ts/tests/` because `tests/` is a MoonBit workspace module in `moon.work`.

---

### ADP-1. `@moonrockz/eventing-indexeddb` synchronous inline projections, `IdbEnvironment`, and close semantics

- **Owner / Call:** `Call`
- **Decision:**
  - Wraps `bindings/js/indexeddb` (ESM, zero Node.js imports).
  - Exposes `IdbEnvironment.global()`, `IdbEnvironment.unavailable()`, and `IdbEnvironment.custom({ indexedDB, IDBKeyRange })` (constructed in `bindings/js/indexeddb/` via `extern "js"` to match the opaque `{ indexedDB, IDBKeyRange }` host object read by `pkgs/eventing-indexeddb/idb_js.mbt` without modifying `pkgs/eventing-indexeddb/`; `BroadcastChannel` is always read from `globalThis`).
  - `IndexedDbStore.withInlineProjection(projection)` returns a new immutable `IndexedDbStore` view sharing the underlying open database handle. Closing any view closes the shared `IDBDatabase` and `BroadcastChannel`, so every derived view observes `isClosed() === true` and the same `closeReason()`.
  - `keysToRead(events)` and `project(events, snapshot)` are strictly synchronous functions guarded by the BRG-3 trampoline (rejecting throws and thenables cleanly).
  - Verified in Node.js (`fake-indexeddb`) and in real Chromium Playwright over localhost HTTP (two tabs testing `BroadcastChannel` sync, sequential inline projection read-your-own-writes, binary payload immutability, and throwing/async projection callback recovery).

---

### ADP-2. `@moonrockz/eventing-jsonl` Node.js ESM adapter

- **Owner / Call:** `Call`
- **Decision:** Wraps `bindings/js/jsonl` (ESM using MoonBit's `await import("node:fs/promises")`). Exposes `JsonlRootDir`, `LockTimeout`, `StaleLockTtl`, `JsonlLayout` (`singleLog` | `perStream`), `SyncPolicy` (`noSync` | `data` | `full`), `RecoveryPolicy` (`repairTornTail` | `strict`), `JsonlConfig`, and `JsonlStore` (`open`, `eventStore`, `checkpointStore`, `snapshotStore`, `isClosed`, `close`), verified on real Node.js filesystems across close and reopen.

---

### ADP-3. `@moonrockz/eventing-sqlite` CJS isolation, engine resolution, and synchronous inline projections

- **Owner / Call:** `Call`
- **Decision:**
  - `bindings/js/sqlite/` builds with `format: "cjs"` and is staged as `dist/bridge/raw.cjs` alongside `dist/bridge/raw.d.cts`. `src/bridge/index.ts` loads it via `createRequire(import.meta.url)("./raw.cjs")` and re-exports it cleanly as ESM.
  - Declares `"@sqlite.org/sqlite-wasm": "3.54.1-build1"` in `peerDependencies` (matching the exact pinned prerelease build verified in CI).
  - Before `SqliteDatabase.open(...)`, if `process.env.MOONSQLITE_ENGINE` is unset, `@moonrockz/eventing-sqlite` resolves `@sqlite.org/sqlite-wasm/package.json` inside `try/catch` via `createRequire(import.meta.url)` and sets `process.env.MOONSQLITE_ENGINE` to its `dist/` directory. (Documented in README: `process.env.MOONSQLITE_ENGINE` is process-global and inherited by child processes.) If the peer package is missing, `open` returns `{ err: { driverError: { reason } } }` cleanly instead of throwing.
  - **Synchronous inline projection contract & re-entrancy / stale-`tx` guards:**
    - Inline projections have the strictly synchronous TypeScript signature:
      `(tx: SqliteTransaction, events: readonly StoredEvent<Payload>[]) => Result<void, EventStoreError>`
      where `tx.execute`, `tx.query`, and `tx.queryOne` are synchronous methods returning `Result<..., EventStoreError>`.
    - The BRG-3 trampoline rejects any thrown exception OR returned thenable (rolling back the SQLite transaction and releasing `gate` cleanly).
    - `SqliteDatabase` sets `#inInlineProjection = true` strictly for the synchronous duration of the callback (so unrelated concurrent async callers are never falsely rejected). Every outer `db.*` / `eventStore.*` / `checkpointStore.*` / `snapshotStore.*` method checks `#inInlineProjection` synchronously on entry — **before** enqueuing onto `#clockWriteQueue` — immediately returning `{ err: { storageError: { reason: "re-entrant database call inside inline projection; use the transaction handle" } } }`.
    - `SqliteTransaction` tracks `#active = true` and flips `#active = false` in `finally` when the callback returns, so any stashed `tx` handle invoked later returns `{ err: { storageError: { reason: "SQLite transaction handle is no longer active" } } }` instead of touching a closed transaction.
  - Exposes all 12 `@moondb.Value` variants (`SqliteValue`) and `SqliteRow`. `SqliteConfig.file(...)` is typed and returns `{ err: { unsupportedTargetStorage: { target: "js", reason } } }` on `open`.
  - Unit tests explicitly delete `process.env.MOONSQLITE_ENGINE` (restoring in `finally`) to test zero-config resolution, AND run the missing-peer test in a fresh child Node.js process (`execFileSync(process.execPath, ...)`) inside an isolated temp directory whose module resolution tree omits `@sqlite.org/sqlite-wasm` so `globalThis.__moonsqlite` boot-promise caching cannot mask missing-peer behavior.

---

### PKG-1. Lockstep versioning (`scripts/versions.mbtx`), `scripts/ts.mbtx`, Windows-safe mise paths, and `pack:ts`

- **Owner / Call:** `Call`
- **Decision:**
  - Extend `scripts/versions.mbtx` (and `scripts/features/versions.feature` + unit tests) to check and update `"version": "X.Y.Z"` in all four `sdks/ts/packages/*/package.json` files and `"@moonrockz/eventing": "X.Y.Z"` in the three adapter `peerDependencies` (leaving `"workspace:*"` in `devDependencies` untouched).
  - Update `scripts/release.mbtx` `prepare` to refresh `sdks/ts/bun.lock` (`bun install --lockfile-only` in `sdks/ts`) after `versions.mbtx set`, and update release notes / `release:status` to cover npm packages alongside mooncakes.
  - Add `scripts/ts.mbtx` (with unit tests per `CODING_STANDARDS.md`) and Windows-safe executable mise file tasks (zero colons in filenames, matching existing `.config/mise/tasks/<group>/<name>` layout):
    - `.config/mise/tasks/build/ts` (`mise run build:ts`): `bun install --frozen-lockfile` in `sdks/ts`, builds `bindings/js/*`, stages bridge bundles as `dist/bridge/raw.{js,cjs}` + `raw.d.{ts,cts}`, and runs `tsc -b`.
    - `.config/mise/tasks/lint/ts` (`mise run lint:ts`): verifies `vectors_data.mbt` matches `vectors.json` (`ts.mbtx sync-vectors` regenerates it), runs strict TypeScript typechecking (`tsc --noEmit` per package and test tsconfig, avoiding `TS6310` with `-b --noEmit`), and verifies `bindings/js/core_bridge/` and `bindings/js/indexeddb/` emitted bundles contain no forbidden Node.js imports (`node:fs`, `require(`, `@sqlite.org/sqlite-wasm`).
    - `.config/mise/tasks/test/ts` (`mise run test:ts`): runs unit tests, `parity.test.ts`, 4-store TypeScript `EventStore` conformance suite (`node --test`), and real Chromium Playwright browser tests for `@moonrockz/eventing-indexeddb`.
    - `.config/mise/tasks/pack/ts` (`mise run pack:ts`): packs all four `@moonrockz/*` packages via `npm pack --pack-destination <out>`, installs the four `.tgz` tarballs into an isolated temp directory outside the repository (providing third-party test peers `typescript`, `fake-indexeddb`, `@sqlite.org/sqlite-wasm` from the local workspace/cache or npm), verifies via `npm ls --json` that every `@moonrockz/*` package resolved exclusively to its local `file:` tarball (never fetched from the npm registry), and runs `tsc --noEmit` + a consumer smoke test against all four packages.
    - `.config/mise/tasks/release/publish-npm` (`mise run release:publish-npm`): publishes the pre-validated `.tgz` tarballs in dependency order (`@moonrockz/eventing` first, then the three adapters) using `npm publish <tarball> --access public`, skipping any package version already present on npm (`npm view <pkg>@<ver> version`) for idempotent reruns, and supporting `--dry-run`.

---

### PKG-2. CI (`ci-ok`) and Release workflow integration

- **Owner / Call:** `Call`
- **Decision:**
  - **`.github/workflows/ci.yml`:** Add a `ts` job (`needs: [lint]`) that caches Playwright Chromium (matching `apps/site/bun.lock` / `sdks/ts/bun.lock`), runs `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, and `mise run pack:ts`, and is included in `ci-ok`'s `needs`.
  - **`.github/workflows/release.yml`:**
    - Add a dedicated **`npm`** job (`needs: [validate]`, matching `windows` and `site` structure) that caches Playwright Chromium, runs `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, and `mise run pack:ts -- --out <artifact-dir>`, and uploads the four validated `.tgz` files as the `npm-tarballs` artifact.
    - Add a `workflow_dispatch` boolean input `publish_npm` (default `false` until `@moonrockz` npm org + `NPM_TOKEN` are configured).
    - `publish` needs `[validate, windows, site, npm]`, downloads `npm-tarballs`, and runs in deterministic order:
      1. `mise run release:publish` (mooncakes.io)
      2. If `inputs.publish_npm`: writes a temporary `.npmrc` with `//registry.npmjs.org/:_authToken=${NODE_AUTH_TOKEN}` (failing fast if `NPM_TOKEN` secret is empty) and runs `mise run release:publish-npm -- <tarball-dir>` on the exact validated `.tgz` tarballs.
      3. `mise run release:github` (GitHub Release + site archive)
      4. Dispatch `site.yml`
    - All publish steps are idempotent on rerun (already-published mooncakes modules and npm versions are skipped cleanly).

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| JS callback throwing inside MoonBit bypasses `catch`/`defer` and deadlocks SQLite `gate` | Every JS callback runs inside an `extern "js"` try/catch trampoline (BRG-3); SQLite inline projections are strictly synchronous with `#inInlineProjection` re-entrancy and `#active` stale-`tx` guards (ADP-3). |
| Concurrent writes under `Clock.custom` race on the per-store clock slot | Stores configured with `Clock.custom` serialize `append` and `checkpointStore.save` through a per-store async queue and fail closed before invoking MoonBit (BRG-3), verified by a concurrent-append test. |
| MoonBit `.d.ts` mis-types tuples, structs, and `Promise`, or `./bridge` callers mix handles | All bridge exports return a JS-native `BridgeReply` with kind-tagged handles, re-exported by a compiled `src/bridge/index.ts` exporting `WIRE_VERSION = 1` over `dist/bridge/raw.{js,cjs}` (BRG-2). |
| Direct `./bridge` callers (Scala.js) pass invalid floats, `NaN`, or out-of-range `Int64`, or mutate `Uint8Array` | Defensive byte copying, handle-kind checks, and exact `Int32`/`Int64` decimal parsing run inside MoonBit (`bindings/js/wire/`), not only in TypeScript wrappers (BRG-3). |
| `peerDependencies` mismatch causes duplicate `@moonrockz/eventing` installs | Adapter packages use exact `peerDependencies` pins updated in lockstep by `scripts/versions.mbtx` and `"workspace:*"` in `devDependencies`, verified by `pack:ts` `npm ls` check (TS-1, PKG-1). |
| `versions.mbtx set` breaks `bun install --frozen-lockfile` on release branches | `scripts/release.mbtx prepare` refreshes `sdks/ts/bun.lock` via `bun install --lockfile-only` before commit (PKG-1). |
| `globalThis.__moonsqlite` caches boot promise across tests in one Node process | The missing-peer test runs in a dedicated child Node.js process (`execFileSync`) with `@sqlite.org/sqlite-wasm` absent (ADP-3). |

## Migration Plan

No breaking changes to existing MoonBit consumers. After merging this change, releases validate all four npm tarballs on every `dry_run=true` and `dry_run=false` run via the `npm` job. Once the `@moonrockz` npm scope and `NPM_TOKEN` repository secret are configured, maintainers enable `publish_npm=true` when dispatching `.github/workflows/release.yml` to publish `@moonrockz/eventing`, `@moonrockz/eventing-indexeddb`, `@moonrockz/eventing-jsonl`, and `@moonrockz/eventing-sqlite` alongside mooncakes.io modules.
