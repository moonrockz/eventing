# Design: IndexedDB Event Store (`add-indexeddb-event-store`)

## Context

See [proposal.md](proposal.md) for motivation and affected modules. `moonrockz/eventing` currently ships three durable opt-in storage adapters (`eventing-sqlite`, `eventing-postgres`, `eventing-jsonl`) sharing the Phase 1 `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts. None of them runs natively against browser-managed storage (`globalThis.indexedDB`).

Three platform and toolchain constraints govern this design:
1. **IndexedDB transaction auto-commit vs. `moonbitlang/async`:** On the `js` target, `moonbitlang/async` reschedules ready tasks via `setTimeout(0, reschedule)`. Any MoonBit `await` between IndexedDB requests lets the microtask queue drain and auto-commits the `IDBTransaction` early, breaking atomicity.
2. **IndexedDB key types and `ArrayBuffer` return values:** IndexedDB does not accept `BigInt`, JS `Number` loses integer precision above `2^53 - 1`, and binary keys read back from cursors arrive as `ArrayBuffer` (not `Uint8Array`).
3. **MoonBit `moon info` / `moon doc` target selection:** `moon info` and `moon doc` run on a module's `preferred_target` (default `wasm`). A `js`-only root package needs `preferred_target = "js"` in `pkgs/eventing-indexeddb/moon.mod` so `pkg.generated.mbti` and API docs are generated.

## Goals / Non-Goals

**Goals:**
- Implement 100% of event store, concurrency, idempotency, read, checkpoint, snapshot, and sequential inline projection logic once in pure four-target `moonrockz/eventing-indexeddb/core` as a synchronous transaction state machine (`IdbTransactionProgram`) shared identically by `InMemoryIdbBackend` (4 targets) and `BrowserIdbBackend` (`js`).
- Keep `pkgs/eventing-indexeddb` (`supported_targets = "js"` in `moon.pkg`, `preferred_target = "js"` in `moon.mod`) 100% browser-bundler clean (zero `node:*` imports, zero `process.env` reads, injectable `IDBFactory`).
- Pass the Phase 1 `EventStore` conformance suite on `InMemoryIdbBackend` (all 4 targets) and `fake-indexeddb` (Node `js`), plus real Chromium Playwright verification (reload durability, inline projections, two-tab `BroadcastChannel`, cross-tab concurrency).
- Keep `pkgs/eventing/moon.mod` untouched with zero external dependencies.

**Non-Goals:**
- `native`, `wasm`, or `wasm-gc` browser host bindings for `indexedDB`.
- Async callbacks inside an active `IDBTransaction`.
- Automatic historical backfill for newly added inline projections (use `CatchUpRunner` over `read_all` when backfilling).
- Firefox/WebKit Playwright CI legs (CI verifies Node `fake-indexeddb` and Chromium Playwright; binary-key usage follows IndexedDB 2.0).

## Architecture Overview

```mermaid
flowchart TB
  App[Browser / Worker / JS App] --> Store[IndexedDbStore - js root]
  Store --> Core[moonrockz/eventing-indexeddb/core - 4 targets]
  Core --> Prog[IdbTransactionProgram - pure synchronous state machine]
  Core --> InMem[InMemoryIdbBackend - 4 targets]
  Store --> Browser[BrowserIdbBackend - single-tx JS callback interpreter]
  Store --> Sync[BroadcastNotifier - local fan-out + BroadcastChannel]
  Core --> Eventing[moonrockz/eventing - zero-dep 4-target core]
  Browser --> IDB[(IDBFactory / globalThis.indexedDB)]
  Sync --> BC((globalThis.BroadcastChannel))
```

## Decisions

### IDB-1. Pure four-target `core/` engine + `js`-only root shell (`Call`)
- **Choice:** Set `preferred_target = "js"` in `pkgs/eventing-indexeddb/moon.mod`. Keep `pkgs/eventing-indexeddb/core/` pure across all four targets (`wasm`, `wasm-gc`, `js`, `native`), depending only on `moonrockz/eventing` and MoonBit core. Restrict only `pkgs/eventing-indexeddb/moon.pkg` with `supported_targets = "js"` (depending on `moonrockz/eventing`, `moonrockz/eventing-indexeddb/core`, and `moonbitlang/async/js_async`).
- **Rationale:** Matches `eventing-jsonl/core` and `eventing-postgres/sql`, ensures `moon info` writes `pkgs/eventing-indexeddb/pkg.generated.mbti` and `moon doc` generates API pages for both root and `core`, and keeps all domain logic testable across all four targets.

### TX-1. Pure synchronous `IdbTransactionProgram` shared by `InMemoryIdbBackend` and `BrowserIdbBackend` (`Owner`)
- **Choice:** Define a pure synchronous transaction state machine in `core/` so NO domain logic (optimistic concurrency, `StreamType` check, idempotent retry, global position allocation, or sequential inline projection execution) is ever duplicated in JS:
  - `IdbTxMode`: `ReadOnly` | `ReadWrite(IdbDurability)`
  - `IdbTxRequest`: `Get(store~, key~)` | `GetByIndex(store~, index~, key~)` | `ReadCursor(store~, index~, range~, direction~, limit~)` | `Put(store~, key~, value~)` | `Delete(store~, key~)`
  - `IdbTxStep`: `Batch(requests~ : ReadOnlyArray[IdbTxRequest], next~ : (ReadOnlyArray[IdbTxResponse]) -> IdbTxStep)` | `Complete` | `Abort(@eventing.EventStoreError)` (monomorphic concrete step type so `IdbBackend::run_tx` avoids generic trait methods and crosses JS FFI cleanly without polymorphism gymnastics)
  - `pub(open) trait IdbBackend`: executes one `IdbTxStep` program atomically (`async fn run_tx(self, stores~ : ReadOnlyArray[String], mode~ : IdbTxMode, start~ : () -> IdbTxStep) -> Unit raise @eventing.EventStoreError`) plus synchronous `is_closed`, `close_reason`, and `close` (so `defer store.close()` is non-cancellable).
  - `core/` implements `IndexedDbEventStore[B : IdbBackend]`, `IndexedDbCheckpointStore[B : IdbBackend]`, and `IndexedDbSnapshotStore[B : IdbBackend]` directly over `IdbBackend`.
  - `InMemoryIdbBackend` interprets `IdbTxStep` synchronously in pure MoonBit (rolling back its staged copy on `Abort`).
  - `BrowserIdbBackend` opens ONE `db.transaction(stores, mode, { durability })` and loops synchronously over `IdbTxStep::Batch` using chained `IDBRequest.onsuccess` callbacks (ZERO `await`s inside the transaction!). Every MoonBit continuation `next` is a non-raising closure returning a data-only `IdbTxStep[T]` (any `EventStoreError` raised inside an inline projection is caught inside MoonBit and returned as `IdbTxStep::Abort(err)` so no MoonBit `raise` ever crosses a JS FFI boundary). On `Abort`, JS calls `tx.abort()` and resolves the outer Promise with a data-only `JsIdbReply`.
- **Rationale:** Guarantees 100% behavioral equivalence between four-target conformance tests (`InMemoryIdbBackend`) and production `js` (`BrowserIdbBackend`), prevents IndexedDB premature auto-commit, and satisfies the functional-core rule in `CODING_STANDARDS.md`.
- **Alternatives considered:** Async `get`/`put` methods on `IdbBackend` (rejected: `moonbitlang/async` reschedules via `setTimeout(0)`, auto-committing `IDBTransaction` mid-append); re-implementing append rules in JS (rejected: duplicates domain logic and breaks functional core).

### KEY-1. Lossless 8-byte big-endian `Bytes` keys with `ArrayBuffer` wrapping and `Bytes` copy (`Call`)
- **Choice:** Encode non-negative `Int64` values (`GlobalPosition`, `StreamVersion`) into fixed 8-byte unsigned big-endian `Bytes` via `encode_int64_key` / `decode_int64_key`.
- **JS FFI safeguards:**
  - Because IndexedDB returns binary keys from `cursor.key` / `primaryKey` as `ArrayBuffer` (not `Uint8Array`), `BrowserIdbBackend` always wraps returned binary keys via `new Uint8Array(buf)` and also stores decimal-string `global_position` / `stream_version` fields on the record DTO so record decoding never depends on cursor key types.
  - Before every `store.put(...)`, `BrowserIdbBackend` copies MoonBit `Bytes` slices into a standalone `Uint8Array` (`new Uint8Array(bytes)`) so IndexedDB structured clone never retains a larger underlying `ArrayBuffer`.
  - All `Int64` values cross FFI exclusively as decimal `String` fields or 8-byte key `Bytes` (never raw JS `Number` or MoonBit `Int64`).

### IDB-2. Zero-redundant-state object store layout, `Clock`, `IdbDurability`, and open-time guards (`Owner`)
- **Choice:** Store ONLY canonical source-of-truth records (no redundant derived `stream:<id>` heads or `next_global_position` counters, matching `eventing-sqlite` and `CODING_STANDARDS.md` §2):
  - `eventing_meta` (out-of-line key `"schema"`): `{ schema_format_version: 1 }`.
  - `eventing_events` (keyPath `"global_pos_key"`, 8-byte `Uint8Array`):
    - Unique index `by_stream_version` on `["stream_id", "stream_version_key"]`
    - Unique index `by_event_id` on `"event_id"`
    - Non-unique index `by_stream_type_pos` on `["stream_type", "global_pos_key"]` (when `stream_type` is `None`, omit the property so IndexedDB skips indexing it without error)
    - Record DTO fields: `global_pos_key` (8-byte `Uint8Array`), `global_position` (decimal `Int64` string), `stream_id` (`String`), `stream_type` (optional `String`), `stream_version_key` (8-byte `Uint8Array`), `stream_version` (decimal `Int64` string), `event_id` (`String`), `event_type` (`String`), `schema_version` (`Int32`), `recorded_at` (decimal `Int64` ms string from `IndexedDbConfig.clock`), `metadata` (`{ correlation_id?, causation_id?, custom: { ... } }`), `payload` (`{ json: <json_string> }` or `{ binary: { content_type: <string>, bytes: <Uint8Array> } }`).
  - `eventing_checkpoints` (out-of-line key `projection_name : String`): `{ position: <decimal Int64 string> }`.
  - `eventing_snapshots` (out-of-line key `stream_id : String`): `{ stream_version: <decimal Int64 string>, schema_version: <Int32>, recorded_at: <decimal Int64 ms string>, payload: <externally tagged Payload DTO> }`.
  - User projection stores: out-of-line string keys (`createObjectStore(name)` with no `keyPath`), storing externally tagged `{ json: <json_string> }` or `{ binary: <Uint8Array> }` so `Json` integers above `2^53 - 1` stay lossless.
- **Deriving head/tail inside `append`:** Derive stream head (`version` + `stream_type`) with one `openCursor(bound([stream_id, MIN], [stream_id, MAX]), "prev")` on `by_stream_version`, and derive global tail with one `openCursor(null, "prev")` on `eventing_events`. Use `openCursor(..., "prev")` for `ReadDirection::Backward` stream reads (works identically in Chromium and `fake-indexeddb`).
- **Config & Durability:** `IndexedDbConfig` takes `database : IndexedDbName`, `clock : @eventing.Clock`, `schema_version : IndexedDbSchemaVersion` (`1..=9_007_199_254_740_991`), `durability : IdbDurability` (`Strict` default | `Relaxed` | `Default`), `projection_stores : ReadOnlyArray[ProjectionStoreSpec]`, and `broadcast_channel : BroadcastChannelName?`. `ObjectStoreName` rejects empty strings, control chars, and reserved internal store names (`eventing_meta`, `eventing_events`, `eventing_checkpoints`, `eventing_snapshots`); `IndexedDbConfig` rejects duplicate projection store names (`DuplicateStoreName`).
- **Schema upgrade & open-time guards:**
  - Inside `onupgradeneeded`: if `eventing_meta` already exists, read `eventing_meta.get("schema")` FIRST; if `schema_format_version > 1`, call `tx.abort()` immediately before creating or touching any store so `UnsupportedSchemaVersion` leaves the database 100% unmodified. Otherwise create any missing internal stores/indexes and declared projection stores, and write `eventing_meta.put({ schema_format_version: 1 }, "schema")` when absent.
  - Note on version upgrades: users bump `IndexedDbSchemaVersion` whenever they add new projection stores; a future library release that changes internal schema format will bump `max_supported` and document the minimum `IndexedDbSchemaVersion` bump.
  - After open (when `onupgradeneeded` did not run): verify all four internal stores exist (`MissingEventingStores`), verify every declared projection store exists (`MissingProjectionStore(name)`), and run a read-only check on `eventing_meta["schema"]` (`UnsupportedSchemaVersion`).
  - Map `VersionError` → `IndexedDbOpenError::VersionTooLow`, `onblocked` → `Blocked`, aborted upgrade → `UpgradeAborted`, missing `indexedDB` → `Unavailable`.
  - Map `ConstraintError` on unique indexes during `append` to `EventStoreError::DuplicateEventId`, and catch synchronous `DataCloneError` from `put`, aborting the transaction into `EventStoreError::StorageError`.
  - Attach `db.onversionchange` (close handle, set `IndexedDbCloseReason::VersionChange`) and `db.onclose` (set `IndexedDbCloseReason::Abnormal` if not already closed). Note: if a MoonBit task is cancelled while an IndexedDB transaction is in flight, its commit outcome is unknown; callers should retry idempotently with the same `EventId` batch.

### PROJ-1. Sequential declarative transactional inline projections (`Owner`)
- **Choice:** Define in `core/`:
  - `pub(all) enum IdbProjectionValue { Json(Json); Binary(Bytes) }`
  - `pub struct IdbProjectionKey { priv store : ObjectStoreName; priv key : String }` (keys are free-text strings ordered by UTF-16 code units in IndexedDB)
  - `pub struct IdbProjectionSnapshot` (immutable lookup `get(self, key : IdbProjectionKey) -> IdbProjectionValue?`)
  - `pub(all) enum IdbProjectionOp { Put(store~ : ObjectStoreName, key~ : String, value~ : IdbProjectionValue); Delete(store~ : ObjectStoreName, key~ : String) }`
  - `pub(open) trait IndexedDbInlineProjection` with:
    - `keys_to_read(self, events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> ReadOnlyArray[IdbProjectionKey]` (default `[]`)
    - `project(self, events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]], snapshot : IdbProjectionSnapshot) -> ReadOnlyArray[IdbProjectionOp] raise @eventing.EventStoreError`
  - Plus `IndexedDbInlineProjectionFn` convenience wrapper for closure-based projections.
- **Sequential execution inside `IdbTransactionProgram`:** After the events are staged/written in the active `readwrite` transaction, `IdbTransactionProgram` steps through registered projections `[P1, P2, ...]` one by one:
  1. Call `Pi.keys_to_read(recorded_events)` → validate every requested store is declared (else `Abort(StorageError)`) → issue `Get` requests on the active transaction.
  2. Build immutable `IdbProjectionSnapshot` from responses → call `Pi.project(recorded_events, snapshot)`.
  3. If `Pi.project` raises `err : @eventing.EventStoreError`, immediately return `Abort(err)` (propagating the projection's exact error unchanged and rolling back events + all earlier projection writes).
  4. Validate every emitted op targets a declared projection store (else `Abort(StorageError)`), then issue all `Put`/`Delete` requests for `Pi` on the active transaction before advancing to `P(i+1)`.
  - Because IndexedDB executes requests on one `IDBTransaction` in strict submission order, `P(i+1)`'s `Get` requests observe all `Put`/`Delete` writes committed by `Pi`! `InMemoryIdbBackend` executes the exact same `IdbTransactionProgram` and observes identical sequential visibility.
- **New projections:** Newly declared projection stores start empty and receive events appended after registration; historical backfills use `CatchUpRunner` over `read_all`.

```mermaid
sequenceDiagram
  participant Store as IndexedDbEventStore
  participant Prog as IdbTransactionProgram (core)
  participant TX as IDBTransaction (readwrite, Strict)
  participant BC as BroadcastNotifier

  Store->>TX: Begin readwrite tx (meta, events, declared proj stores)
  TX->>Prog: Step 1: prev cursors (stream head + global tail)
  alt Precondition / StreamType mismatch
    TX->>Prog: Check by_event_id for idempotent retry
    alt Exact retry match
      Prog-->>TX: Complete(existing AppendResult)
    else Mismatch
      Prog-->>TX: Abort(ConcurrencyConflict / InvalidStream)
    end
  else Valid new non-empty batch
    TX->>Prog: Check batch event_ids in by_event_id
    Prog->>TX: Put events
    loop For each projection P_i in registration order
      Prog->>TX: Get(P_i.keys_to_read) [sees P_1..P_{i-1} writes]
      TX->>Prog: Snapshot -> P_i.project(events, snapshot)
      alt Error or undeclared store
        Prog-->>TX: Abort(error) -> tx.abort()
      else Ops valid
        Prog->>TX: Put / Delete ops for P_i
      end
    end
    Prog-->>TX: Complete(AppendResult)
    TX-->>Store: tx.oncomplete (flushed)
    Store->>BC: Local fan-out + postMessage(CommitNotification)
  end
```

### SYNC-1. Same-tab + cross-tab `BroadcastChannel` notifications (`Call`)
- **Choice:** When `IndexedDbConfig` provides `Some(BroadcastChannelName)`:
  - Maintain an in-process subscriber list on `IndexedDbStore` AND open `new globalThis.BroadcastChannel(name)` if `typeof globalThis.BroadcastChannel === "function"`.
  - Call `channel.unref?.()` in JS so open channels never keep Node's event loop alive during `moon test --target js`.
  - Expose `is_broadcast_available(self) -> Bool` so callers can detect whether cross-tab transport is active.
  - After `tx.oncomplete` of a newly committed non-empty batch, deliver `CommitNotification` synchronously to local subscribers (so same-tab `CatchUpRunner` sees local commits, since `BroadcastChannel` does not echo to the posting instance) AND call `channel.postMessage(dto)`.
  - Parse every incoming `BroadcastChannel` `onmessage` payload as untrusted input via smart constructors, silently dropping malformed messages and messages whose `database != config.database.text()`.
  - Subscribers register synchronous callbacks `(CommitNotification) -> Unit` (e.g. setting an async wakeup signal / queue for `CatchUpRunner`) and receive an `IdbSubscription` handle with idempotent `unsubscribe()`. Close the channel on `IndexedDbStore::close()`.

### TEST-1. Injected `IDBFactory`, split conformance suites, and Chromium Playwright verification (`Owner`)
- **Choice:**
  1. **Zero Node/env code in published package:** `IndexedDbStore::open(config, idb_factory?=None)` defaults to `globalThis.indexedDB` and accepts an explicit injected JS `IDBFactory` + `IDBKeyRange` handle for tests — zero `process.env` or `node:*` imports in `pkgs/eventing-indexeddb/`.
  2. **Four-target tests:** `pkgs/eventing-indexeddb/core`, `tests/indexeddb-laws/`, and `tests/indexeddb-conformance/` (`InMemoryIdbBackend`) run across `wasm`, `wasm-gc`, `js`, and `native`.
  3. **Node `js` tests (`fake-indexeddb`):** `tests/indexeddb-js-conformance/` and `tests/indexeddb-acceptance/` (`supported_targets = "js"`) install `fake-indexeddb` from `EVENTING_FAKE_IDB` via a test-only JS helper (failing loudly when unset so tests never pass silently), running in `mise run test -- js` and cached in CI (`~/.cache/eventing/fake-indexeddb/`).
  4. **Real Chromium Playwright browser suite (`mise run test:indexeddb:browser`):** Add a dedicated `tests/indexeddb-browser-harness/` package (`supported_targets = "js"`, excluded from `moon test` via no `_test.mbt` files — built as an ESM entry with `moon build --target js`) and a Playwright Chromium script + `scripts/test-indexeddb-browser.mbtx` reusing `apps/site/node_modules/playwright` and the shared CI Chromium cache. Early spike confirms `moonbitlang/async` JS output loads cleanly in Chromium ESM with no Node globals.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| `moonbitlang/async` JS output referencing Node globals (`process` / `Buffer`) in Chromium | Verify in Group 2/4 browser ESM spike before building the full Playwright suite; if `moonbitlang/async` touches Node globals, isolate the `js` async bridge to pure `@js_async.Promise` / `js_async` without Node runtime modules. |
| `fake-indexeddb` vs. Chromium differences on compound `Uint8Array` keys, `durability: "strict"`, or `versionchange` | Run full Phase 1 conformance on `fake-indexeddb` AND real Chromium Playwright multi-tab + reload tests in `ci-ok`. |
| `IDBTransaction` auto-commit on microtask drain | `TX-1` runs the entire `IdbTransactionProgram` synchronously inside chained `IDBRequest.onsuccess` callbacks with zero `await`s mid-transaction. |
| Open `BroadcastChannel` hanging Node `moon test --target js` | Call `channel.unref?.()` on creation and close every store in `defer` blocks across all tests. |
| Browser quota exhaustion (`QuotaExceededError`) or Private Browsing blocked IndexedDB | Catch all `DOMException` / `DataCloneError` errors inside JS FFI replies and map into typed `EventStoreError::StorageError` / `IndexedDbOpenError::Unavailable`. |

## Migration Plan

Additive opt-in module only — no breaking changes to existing modules. Register `./pkgs/eventing-indexeddb` in `moon.work`, `tests/moon.mod`, `scripts/publish.mbtx`, `scripts/release.mbtx`, `site/site.json`, and CI workflows. Ship in the next minor release once merged.
