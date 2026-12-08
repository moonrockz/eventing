# Design

## Context

See [proposal.md](proposal.md) for motivation and scope. `moonrockz/eventing` (`pkgs/eventing/`) defines the zero-dependency four-target core traits (`EventStore`, `CheckpointStore`, `SnapshotStore`), typed `EventStoreError`, and the seven-check shared conformance suite in `tests/event-store-conformance/`.

### Observed toolchain and runtime findings

Before locking this design, we audited `moonbitlang/async@0.22.11/fs`, `moonbitlang/jsonl@0.2.1`, `moonbitlang/core/json`, `moonbitlang/core/encoding/base64`, and `moon-lander-logging-hosting-async@0.17.0`:

- **`moonbitlang/jsonl@0.2.1` is native-only and read-only:** Its published package targets `native` only and reads streams over `@async/io`. Building a pure four-target JSONL codec directly on `moonbitlang/core/json`, `moonbitlang/core/encoding/utf8`, and `moonbitlang/core/encoding/base64` requires zero external dependencies and runs on `wasm`, `wasm-gc`, `js`, and `native`.
- **Full 64-bit `Int64` JSON fidelity in core:** `moonbitlang/core/json` provides `Json::number(Double, repr? : String)` and `parse(..., preserve_number_repr? : Bool)`, allowing `GlobalPosition`, `StreamVersion`, and `Timestamp` to serialize as human-readable JSON integers and decode losslessly up to `Int64::MAX_VALUE`.
- **`moonbitlang/async@0.22.11/fs` covers `native` and `wasm` with OS locking:** `File::lock(Exclusive | Shared)`, `File::try_lock`, `File::unlock`, `File::sync(only_data~)`, `File::size`, `File::read_at`, `@fs.open(..., append=true, sync=...)`, and `@fs.rename(..., replace=true)` are implemented on both `native` (Unix `flock`, Windows `LockFileEx` at sentinel offset `0xffffffff_fffffffe`) and `wasm` (Moonrun host imports).
- **No `ftruncate` host import on `wasm`:** `moonbitlang/async@0.22.11/fs` exposes no `File::truncate` method, and the Moonrun `"moonbitlang/async"` wasm host exports no truncate job. Consequently, `wasm` must repair torn tails via atomic prefix rewrite (`tmp + sync + rename`).
- **Node.js `js` pattern (`moon-lander-logging-hosting-async@0.17.0`):** `moonbitlang/async/fs` does not implement the `js` target, and `wasm-gc` has no standard OS filesystem host ABI. Isolating OS filesystem runtime code to `supported_targets = "native+wasm+js"` with a bundled `node:fs/promises` adapter on `js` (via `@js_async.Promise::wait`) gives real disk persistence on `native`, `wasm`, and `js`, while Node.js lacks OS `flock` and uses atomic exclusive `"wx"` lockfiles.

## Goals / Non-Goals

**Goals:**

- Keep the entire JSONL codec, filename encoder, torn-tail classifier, `LogIndex`, and `EventStore` / `CheckpointStore` / `SnapshotStore` engine pure and four-target (`wasm`, `wasm-gc`, `js`, `native`) inside `pkgs/eventing-jsonl/core` behind an open `JsonlFileSystem` port.
- Provide a zero-C-stub OS filesystem runtime in `pkgs/eventing-jsonl/` (`supported_targets = "native+wasm+js"`) backed by `moonbitlang/async@0.22.11/fs` on `native`+`wasm` and a bundled `node:fs/promises` adapter on `js`.
- Support both `JsonlLayout::SingleLog` (`events.jsonl`) and `JsonlLayout::PerStream` (canonical `streams/<SafeFileStem>.jsonl` only) over one shared lazy byte-offset `LogIndex` with strict `manifest.json` layout/version checks.
- Guarantee atomic multi-event batch persistence, externally tagged JSON unions, lossless 64-bit integers and binary payloads, cross-process tail synchronization, and safe streaming torn-tail recovery.
- Verify with four-target QuickCheck property laws, the full seven-check shared Phase 1 conformance suite (all four targets via `InMemoryFileSystem` + real disk on `native`, `wasm`, `js` for both layouts), and Gherkin acceptance scenarios.

**Non-Goals:**

- Transactional inline projections, log compaction/retention, or live `@fs.Watcher` push notifications (see [proposal.md](proposal.md)).
- Shipping C native-stubs (`ftruncate` / `SetEndOfFile`) or a fake in-memory OS filesystem on `wasm-gc`.
- Modifying `pkgs/eventing/` (`moonrockz/eventing`) traits or adding any external dependency to `pkgs/eventing/moon.mod`.

## Decisions

We carry one worked example across every stage: a `PerStream` store at `/data/sessions` holding stream `"session/Agent:42"` (`StreamType("agent_session")`). A native server process appends event 1 (`session.started.v1`), then appends a 2-event batch (`tool.called.v1` + binary `tool.completed.v1`). Meanwhile, a `wasm` `.mbtx` verification script opens the same directory concurrently, tails the new bytes, reads via `CatchUpRunner`, and checkpoints `"session-audit"` to `GlobalPosition(3)`.

### PKG-1. Four-target pure engine + `native+wasm+js` OS runtime split (`Owner`)

**Constraint:** `moonrockz/eventing` must retain zero external dependencies, `wasm-gc` has no OS filesystem host ABI, and Node.js `js` support is needed alongside `native` and `wasm` (see [specs/jsonl-format-and-config/spec.md](specs/jsonl-format-and-config/spec.md) and [specs/jsonl-runtime-and-recovery/spec.md](specs/jsonl-runtime-and-recovery/spec.md)).

**Decision:** Add `pkgs/eventing-jsonl` as a workspace member in `moon.work` split into a four-target core package and a target-gated OS runtime root package:

| Path | Package | `supported_targets` | Contents and dependencies |
| --- | --- | --- | --- |
| `pkgs/eventing-jsonl/core/` | `moonrockz/eventing-jsonl/core` | All four (`wasm`, `wasm-gc`, `js`, `native`) | Pure config smart constructors, externally tagged JSONL codec, batch framing, torn-tail classifier, `SafeFileStem`, `manifest.json` codec, `JsonlFileSystem` trait, `InMemoryFileSystem`, shared `LogIndex`, and `JsonlStore[FS]` / `JsonlEventStore[FS]` / `JsonlCheckpointStore[FS]` / `JsonlSnapshotStore[FS]`. Depends only on `moonrockz/eventing` and MoonBit core. |
| `pkgs/eventing-jsonl/` | `moonrockz/eventing-jsonl` | `"native+wasm+js"` (commented in `moon.pkg`) | `OsFileSystem` (`files_native_wasm.mbt` on `["native", "wasm"]` via `moonbitlang/async@0.22.11/fs`; `files_js.mbt` + bundled `node:fs/promises` adapter on `["js"]` via `@js_async`), `JsonlStore::open(config)`, and re-exports of core config/error types. Zero `.c` stubs. |
| `tests/jsonl-laws/` | `moonrockz/eventing-tests/jsonl-laws` | All four | QuickCheck property laws for smart constructors, externally tagged JSON round-trips, `Int64` boundary values, `SafeFileStem` safety/uniqueness, and torn-tail/mid-file classification. |
| `tests/jsonl-conformance/` | `moonrockz/eventing-tests/jsonl-conformance` | Four-target `mem_conformance_test.mbt` + `native+wasm+js` OS disk tests | Executes all 7 shared Phase 1 conformance checks against `InMemoryFileSystem` (all 4 targets) and OS disk (`native`, `wasm`, `js`) for both `SingleLog` and `PerStream`. |
| `tests/jsonl-acceptance/` | `moonrockz/eventing-tests/jsonl-acceptance` | `"native+wasm+js"` | Gherkin acceptance scenarios (`moonrockz/moonspec`) verifying reopen durability, manifest guards, torn-tail repair vs. `Strict`, mid-file corruption failure, cross-handle sync, safe filenames, and lock contention. |

**Alternatives considered:** Putting all logic in a `native+wasm` package without `JsonlFileSystem` or `js` support. Rejected because `JsonlFileSystem` enables full engine testing and custom host bridges on `wasm-gc` while Node.js `js` support is needed immediately.

### CFG-1. Validated JSONL configuration smart constructors (`Call`)

**Constraint:** Domain Modeling Made Functional forbids raw strings, raw timeout integers, and implicit layout assumptions (see [specs/jsonl-format-and-config/spec.md](specs/jsonl-format-and-config/spec.md)).

**Decision:** Define immutable types with private fields and typed `suberror` failures in `moonrockz/eventing-jsonl/core`:

- `JsonlRootDir::JsonlRootDir(String) -> JsonlRootDir raise JsonlConfigError`: rejects empty strings, leading/trailing whitespace, and ASCII control characters (`< 0x20` or `0x7F`).
- `JsonlLayout`: `pub(all) enum JsonlLayout { SingleLog; PerStream }`. Required explicitly in `JsonlConfig::directory(root, clock~, layout~)` with no silent default.
- `SyncPolicy`: `pub(all) enum SyncPolicy { Data; Full; NoSync }`. Defaults to `Data` (`fdatasync`).
- `RecoveryPolicy`: `pub(all) enum RecoveryPolicy { RepairTornTail; Strict }`. Defaults to `RepairTornTail`.
- `LockTimeout::LockTimeout(Int32) -> LockTimeout raise JsonlConfigError`: bounds `0..=3_600_000` ms, default `5_000` ms.
- `StaleLockTtl::StaleLockTtl(Int32) -> StaleLockTtl raise JsonlConfigError`: bounds `1_000..=3_600_000` ms, default `30_000` ms (used by the `js` `"wx"` lease lockfile).
- `JsonlConfig`: immutable configuration built via `JsonlConfig::directory(root, clock~, layout~)` and immutable `with_sync_policy`, `with_recovery_policy`, `with_lock_timeout`, and `with_stale_lock_ttl` transitions.
- `JsonlOpenError`: typed `suberror` distinguishing `LayoutMismatch(expected~, found~)`, `UnsupportedFormatVersion(found~, max_supported~)`, `CorruptManifest(reason~)`, and `IoError(reason~)`.

**Alternatives considered:** Defaulting `layout` to `SingleLog` or `PerStream`. Rejected because changing layout on an existing directory is incompatible; requiring explicit selection prevents accidental layout mismatches.

### WIRE-1. Externally tagged JSONL wire format, lossless `Int64`, and `SafeFileStem` (`Owner`)

**Constraint:** Records must be human- and `git`-readable JSON Lines, preserve `Payload::Json`, `Payload::Binary`, `EventMetadata`, and full `Int64` precision across all four targets, use externally tagged JSON unions, and support arbitrary validated `StreamId` and `ProjectionName` characters safely across Linux, macOS, and Windows (see [specs/jsonl-format-and-config/spec.md](specs/jsonl-format-and-config/spec.md)).

**Decision:**

1. **Externally tagged `payload` union** (used identically in event lines and snapshot files):
   - `Payload::Json(v)` encodes as `{"json": <v>}`.
   - `Payload::Binary(bytes, content_type~)` encodes as `{"binary": {"content_type": "<type/subtype>", "data_base64": "<std-base64>"}}` using `moonbitlang/core/encoding/base64`.
   - Decoder requires a JSON object with **exact key count 1** matching `"json"` or `"binary"`; empty objects, unknown keys, or multi-key objects fail with a typed `JsonlFormatError`.
2. **Event line schema (`"v": 1`):**
   - Required fields: `v`, `global_position`, `stream_id`, `stream_version`, `event_id`, `event_type`, `schema_version`, `recorded_at`, `payload`.
   - Optional fields omitted when absent/empty: `stream_type`, `metadata` (`{"correlation_id"?, "causation_id"?, "custom"?}`), and `batch` (`{"index": <i>, "size": <n>}`, emitted only when `size > 1`).
   - Example lines for `"session/Agent:42"`:
     ```json
     {"v":1,"global_position":1,"stream_id":"session/Agent:42","stream_type":"agent_session","stream_version":1,"event_id":"evt-1","event_type":"session.started.v1","schema_version":1,"recorded_at":1733600000000,"payload":{"json":{"model":"gemini"}}}
     {"v":1,"global_position":2,"stream_id":"session/Agent:42","stream_type":"agent_session","stream_version":2,"event_id":"evt-2","event_type":"tool.called.v1","schema_version":1,"recorded_at":1733600005000,"batch":{"index":0,"size":2},"payload":{"json":{"tool":"read_file"}}}
     {"v":1,"global_position":3,"stream_id":"session/Agent:42","stream_type":"agent_session","stream_version":3,"event_id":"evt-3","event_type":"tool.completed.v1","schema_version":1,"recorded_at":1733600005000,"batch":{"index":1,"size":2},"payload":{"binary":{"content_type":"application/octet-stream","data_base64":"AAEC/w=="}}}
     ```
3. **Lossless 64-bit integer numbers:** Encode `Int64` fields with `Json::number(v.to_double(), repr=v.to_string())` and decode with `@json.parse(line, preserve_number_repr=true)`, parsing the exact decimal string `repr` into `Int64`.
4. **Manifest, checkpoints, and snapshots:**
   - `manifest.json`: `{"format_version":1,"layout":"single_log"|"per_stream"}`.
   - `checkpoints/<SafeFileStem>.json`: `{"v":1,"projection_name":"...","global_position":3,"updated_at":1733600006000}`.
   - `snapshots/<SafeFileStem>.json`: `{"v":1,"stream_id":"...","stream_version":3,"schema_version":1,"recorded_at":1733600006000,"payload":{"json":...}}`.
5. **Cross-platform `SafeFileStem`:** Derive `<slug>--<16-hex-fnv1a64>` from the UTF-8 bytes of the exact identifier:
   - Lowercase ASCII slug keeping `[a-z0-9_-]`, collapsing other runs to `-`, trimming leading/trailing `-`, capping at 48 ASCII chars (fallback `"id"`).
   - Always suffix `"--"` plus 16 lowercase hex digits of 64-bit FNV-1a over the raw UTF-8 identifier bytes (so `"session/Agent:42"` becomes `session-agent-42--<16hex>`, `"Session-A"` and `"session-a"` never collide on case-insensitive APFS/NTFS, bare Windows reserved names like `CON`/`NUL` cannot occur, and stem length is always `<= 66` chars).
   - Original canonical identifier is always stored inside the JSON content; decoding never reverses filenames.

**Alternatives considered:** Internally tagged `"payload_kind"` + split `"batch_size"`/`"batch_index"` fields; or percent-encoding raw `StreamId`s into filenames. Rejected internally tagged unions to maintain consistent externally tagged JSON conventions across `moonrockz` repositories and eliminate invalid flat-field combinations; rejected raw percent-encoding because 256-char Unicode identifiers expand past 255-byte filesystem filename limits and fail Windows reserved-name checks.

### STOR-1. Canonical `SingleLog` and `PerStream` storage over one shared lazy `LogIndex` (`Owner`)

**Constraint:** Both `SingleLog` and `PerStream` must guarantee atomic single-file batch appends, global `GlobalPosition` ordering for `read_all`, global `EventId` uniqueness, idempotent retry matching, and low RAM usage for large session transcripts (see [specs/jsonl-event-store/spec.md](specs/jsonl-event-store/spec.md)).

**Decision:**

- **Canonical files on disk (zero redundant derived files):**
  - `SingleLog`: `<root>/events.jsonl` holds all events in physical `GlobalPosition` order.
  - `PerStream`: `<root>/streams/<SafeFileStem>.jsonl` holds each stream's events; each event line carries its store-assigned `global_position`, and no separate `global.idx.jsonl` is written to disk. Every `append` writes to **exactly one file** with **one `sync`**, eliminating dual-write split-brain.
- **Shared incremental `LogIndex` with lazy byte-offset reads:**
  - Tracks `watermarks : Map[String, Int64]` (`file_path -> synced_bytes`), per-stream head (`StreamVersion`, `StreamType?`, and indices into `global_records`), `known_event_ids : Map[EventId, Unit]`, `global_records : Array[IndexedRecord]` (sorted ascending by `GlobalPosition`), and `max_global_position : GlobalPosition?`.
  - Each `IndexedRecord` stores lightweight coordinates plus `(file_path, byte_offset, byte_length)` and does **not** retain event payloads in RAM.
  - `read_stream` and `read_all` compute the exact matching slice from `LogIndex` and fetch only those byte ranges via `JsonlFileSystem::read_range(path, offset~, length~)`, returning freshly decoded, isolated `StoredEvent[Payload]` values.
  - On idempotent retry (`NoStream` or `Exact(v)`), `LogIndex` compares incoming `EventId`s against the committed slice at the expected starting version in O(batch_len) without touching disk; if matched (and `StreamType` is consistent), it reads only those committed byte ranges to return the exact original `AppendResult`.

#### Directory and data-flow diagram (`STOR-1`)

```mermaid
flowchart LR
  Caller["Caller / DeciderRunner / CatchUpRunner"] --> Store["JsonlStore[FS] (Mutex + Cross-Process Lock)"]
  Store --> Index["Shared LogIndex (watermarks + byte offsets + EventId set)"]
  Store --> Manifest["manifest.json (v1 + layout guard)"]
  Store --> Single["SingleLog: events.jsonl"]
  Store --> Per["PerStream: streams/<stem>.jsonl"]
  Store --> CP["checkpoints/<stem>.json (atomic rename)"]
  Store --> Snap["snapshots/<stem>.json (atomic rename)"]
```

**Alternatives considered:** Persisting a separate `global.idx.jsonl` alongside `streams/*.jsonl` in `PerStream` mode. Rejected because dual-file writes introduce a crash split-brain window, double `fsync` latency per append, and cause git merge conflicts across unrelated streams.

### LOCK-1. Two-tier serialization, cross-process locking, and incremental tail sync (`Owner`)

**Constraint:** Concurrent async tasks within one process and concurrent OS processes (`native` server + `wasm` `.mbtx` scripts, or multiple Node.js `js` workers) must serialize cleanly with bounded waits and never act on stale in-memory indices (see [specs/jsonl-runtime-and-recovery/spec.md](specs/jsonl-runtime-and-recovery/spec.md)).

**Decision:**

1. **Tier 1 (In-process):** Every `JsonlStore` owns an exclusive in-process FIFO async gate (`@async.Mutex` in the OS runtime; deterministic mutex/gate in `core`) so concurrent coroutines inside one process never interleave lock acquisition, index mutation, or `close()`.
2. **Tier 2 (Cross-process):**
   - **`native` + `wasm` (`moonbitlang/async@0.22.11/fs`):** Open persistent `<root>/store.lock` (never unlinked, preventing POSIX inode-unlink lock races) and acquire `File::lock(Shared)` for reads or `File::lock(Exclusive)` for writes and recovery, wrapped in `@async.with_timeout_opt(lock_timeout.millis(), ...)`. Kernel releases locks automatically on crash/`SIGKILL`.
   - **`js` (Node.js via bundled `node:fs/promises` adapter):** Acquire atomic `<root>/store.lock.exclusive` via `open(path, "wx")` writing `{"pid": <pid>, "acquired_at_ms": <now>}`, retry with bounded jittered backoff until `LockTimeout`, reclaim stale lockfiles when `process.kill(pid, 0)` raises `ESRCH` or `now - acquired_at_ms > stale_lock_ttl`, and unlink on release.
3. **Incremental tail sync under lock:** On every read or write after acquiring the lock:
   - In `SingleLog`: check `file_size("events.jsonl")`.
   - In `PerStream`: list `streams/*.jsonl` and check each file's `file_size`.
   - If `size == synced_bytes`: 0 bytes read.
   - If `size > synced_bytes`: call `read_range(path, offset=synced_bytes)` and parse only newly appended lines, inserting into `LogIndex` (preserving ascending `GlobalPosition` order).
   - If `size < synced_bytes` (e.g., another process ran torn-tail repair): reset watermark for that file and rebuild `LogIndex` cleanly.

#### Cross-process append and tail-sync sequence (`LOCK-1`)

```mermaid
sequenceDiagram
  participant Server as Native Server (Handle A)
  participant Lock as store.lock (OS flock)
  participant Disk as streams/session-agent-42--hash.jsonl
  participant Script as Wasm .mbtx Script (Handle B)

  Server->>Lock: lock(Exclusive)
  Server->>Disk: file_size() -> sync tail -> append [evt-2, evt-3] + fdatasync
  Server->>Lock: unlock()
  Script->>Lock: lock(Shared)
  Script->>Disk: file_size() > synced_bytes -> read_range(offset=synced_bytes)
  Script->>Script: update LogIndex with evt-2, evt-3
  Script->>Lock: unlock()
```

**Failure and recovery behavior:** If lock acquisition exceeds `LockTimeout`, the operation aborts and raises `EventStoreError::StorageError` without writing bytes. On `close()`, `@async.protect_from_cancel` waits for the in-process gate, marks `closed = true`, and rejects later operations with `EventStoreError::StorageError`.

**Alternatives considered:** Uniform `"wx"` lockfiles across `native`, `wasm`, and `js`. Rejected because it gives up kernel-automatic crash release and concurrent `Shared` readers on the primary `native`+`wasm` Mission Control targets.

### RECV-1. Batch atomicity and zero-C-FFI streaming torn-tail recovery (`Owner`)

**Constraint:** A crash mid-append can leave either a truncated trailing line or only the first *k* lines of an *N*-event batch on disk. `wasm` has no `ftruncate` host import, and mid-file corruption must never be silently discarded (see [specs/jsonl-format-and-config/spec.md](specs/jsonl-format-and-config/spec.md) and [specs/jsonl-runtime-and-recovery/spec.md](specs/jsonl-runtime-and-recovery/spec.md)).

**Decision:**

1. **Single-buffer batch write:** Serialize all events in a batch (`line1\n...lineN\n`) into one contiguous `Bytes` buffer, write it in one append call, and flush per `SyncPolicy` (`Data` = `fdatasync`, `Full` = `fsync`, `NoSync` = none).
2. **Pure byte-level log scanner (`scan_log_bytes`):** Tracks `last_committed_offset : Int64` and in-progress batch state `(expected_size, next_index, batch_start_offset)`.
   - Every valid single-event line (`batch == None`) advances `last_committed_offset` immediately.
   - A multi-event batch only advances `last_committed_offset` once `index == size - 1` completes cleanly with consecutive `index` `0..size-1`.
   - Any truncated UTF-8/JSON line without trailing `\n`, malformed final line at EOF, or open incomplete batch at EOF classifies as `ScanOutcome::TornTail(valid_prefix_bytes=last_committed_offset, ...)`.
   - Any malformed line followed by further lines (or malformed `batch` progression mid-file) classifies as `ScanOutcome::MidFileCorruption(line_number~, reason~)`.
3. **Recovery execution:**
   - `MidFileCorruption` **always** raises `EventStoreError::StorageError` without modifying disk.
   - `TornTail` under `RecoveryPolicy::Strict` raises `EventStoreError::StorageError` without modifying disk.
   - `TornTail` under `RecoveryPolicy::RepairTornTail` upgrades to an `Exclusive` lock (if currently holding `Shared`), re-verifies the file, and calls `JsonlFileSystem::repair_prefix(path, valid_length, sync)`: streams `0..<valid_length` in 64 KiB chunks to `<path>.recover.tmp`, syncs according to `SyncPolicy`, and atomically swaps via `rename(tmp, path, replace=true)`.

**Alternatives considered:** Adding a C `ftruncate`/`SetEndOfFile` native-stub on `native` and `handle.truncate` on `js` with atomic rewrite fallback on `wasm`. Rejected to keep zero C stubs across OS targets, preserve one identical crash-recovery code path across all targets, and remain power-loss safe if a second crash occurs during recovery itself.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Simultaneous writers mixing a `native`/`wasm` process (`flock`) and a `js` Node.js process (`"wx"` lockfile) on the exact same root directory do not share one lock protocol. | Document this target boundary clearly in specs, `README.mbt.md`, and error diagnostics; Mission Control's `native` + `wasm` processes share OS `flock`/`LockFileEx`, and multiple Node.js `js` workers share `"wx"` lockfiles. |
| Cold-start `open()` on a `PerStream` store with thousands of stream files must list and scan all `streams/*.jsonl` files to rebuild `LogIndex` and global `EventId` uniqueness. | Steady-state operations use O(1) `file_size` checks and incremental tailing; `LogIndex` keeps payloads lazy on disk. A disposable rebuildable sidecar cache can be added in a later change without changing canonical files. |
| On `js`, an abrupt `SIGKILL` leaves a `"wx"` lockfile on disk until reclaimed. | Write `{pid, acquired_at_ms}` in the lockfile; subsequent `js` callers check PID liveness (`process.kill(pid, 0)`) for immediate dead-PID reclaim on the same host, with `StaleLockTtl` as a cross-host fallback. |
| Bundling the Node.js `node:fs/promises` adapter into `pkgs/eventing-jsonl` must stay self-contained without breaking `moon check --target all`. | Follow `moon-lander-logging-hosting-async`: keep `files_js.mbt` target-gated to `["js"]`, keep all JS interop returning data-only replies so no JS exception leaks uncaught into MoonBit, and test the `js` target directly in `mise run test`. |
| Windows `rename(replace=true)` fails if another handle in the same process still holds the target file open. | Never hold long-lived open file handles to event, checkpoint, or snapshot files across operations; open, read/write/sync, and `defer file.close()` strictly within each locked operation, keeping only `store.lock` separate from data files. |
