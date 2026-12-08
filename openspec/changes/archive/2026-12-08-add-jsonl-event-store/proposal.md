# Proposal

## Why

`moonrockz/eventing` currently ships an in-memory event store and two relational database adapters: `moonrockz/eventing-sqlite` (`+native+js`) and `moonrockz/eventing-postgres` (`+native+wasm`, requiring a PostgreSQL server). Two active workloads need a durable, human-readable, append-only local event store with no database server and no native C/SQLite dependency:

1. **AI Agent Sessions:** Services and CLIs compiling on `native` and `wasm` (as well as Node.js tooling on `js`) need durable, append-only session logs (transcripts, tool calls, usage, proposals, resume state) stored under a configurable directory with `EventStore`, `CheckpointStore`, and `SnapshotStore` support for `DeciderRunner` and `CatchUpRunner` / projection actors.
2. **Human- and Git-Readable Verification Ledgers:** Standalone `.mbtx` automation scripts running via `moonx` on `wasm` and native CLI tools need an append-only, inspectable JSONL event store that works across Linux, macOS, and Windows without C/FFI stubs or external database servers.

Introducing an opt-in `moonrockz/eventing-jsonl` adapter (`pkgs/eventing-jsonl/`) fills this gap while keeping the four-target core library (`moonrockz/eventing`) pure and zero-dependency.

## What Changes

Introduce a new opt-in workspace module `moonrockz/eventing-jsonl` (`pkgs/eventing-jsonl/`) across three cohesive capabilities:

- **Four-target JSONL format, configuration, and filesystem port (`pkgs/eventing-jsonl/core`):**
  - Add validated configuration domain types with smart constructors and typed `suberror` failures (`JsonlRootDir`, `JsonlLayout`, `SyncPolicy`, `RecoveryPolicy`, `LockTimeout`, `StaleLockTtl`, `JsonlConfig`), requiring an explicit `JsonlLayout` (`SingleLog` or `PerStream`) and explicit `Clock`.
  - Add a pure four-target JSONL line codec (zero dependency on `moonbitlang/jsonl`, which is native-only) using **externally tagged JSON unions** for `Payload` (`{"json": ...}` and `{"binary": {"content_type": "...", "data_base64": "..."}}`), grouped `"batch": {"index": i, "size": n}` framing for multi-event batches, lossless 64-bit integer JSON round-tripping via `preserve_number_repr`, and `moonbitlang/core/encoding/base64`.
  - Add deterministic cross-platform safe filename encoding (`SafeFileStem` in `<slug>--<16-hex-hash>` form), torn-tail vs. mid-file corruption classification, `manifest.json` format/layout metadata, and an open four-target `JsonlFileSystem` port plus an `InMemoryFileSystem` so the full engine builds and passes conformance on all four targets (`wasm`, `wasm-gc`, `js`, `native`).
- **Append-only JSONL EventStore, CheckpointStore, and SnapshotStore (`SingleLog` and `PerStream`):**
  - Implement `EventStore`, `CheckpointStore`, and `SnapshotStore` supporting both `JsonlLayout::SingleLog` (`events.jsonl`) and `JsonlLayout::PerStream` (canonical `streams/<stem>.jsonl` files with no redundant global index file on disk) over one shared incremental byte-offset `LogIndex` with lazy payload reads.
  - Enforce atomic multi-event batch appends, `ExpectedVersion` optimistic concurrency, global `EventId` uniqueness, idempotent retry detection, immutable `StreamType`, `manifest.json` layout/version guards on reopen, and per-key atomic `checkpoints/<stem>.json` and `snapshots/<stem>.json` persistence.
- **Cross-platform OS runtime, locking, crash recovery, and verification (`native` + `wasm` + `js`):**
  - Implement the OS filesystem runtime in `pkgs/eventing-jsonl/` (`supported_targets = "native+wasm+js"`) using `moonbitlang/async@0.22.11/fs` on `native` and `wasm`, and a bundled `node:fs/promises` adapter on `js` (mirroring the `moon-lander-logging-hosting-async` runtime pattern), with zero C stubs.
  - Implement two-tier serialization (`@async.Mutex` in-process plus cross-process locking: OS `File::lock` on persistent `store.lock` for `native`+`wasm`, and atomic `"wx"` lease lockfiles with PID liveness and `StaleLockTtl` recovery on `js`), cross-process incremental tail synchronization, and uniform 64 KiB streaming atomic torn-tail repair (`tmp + sync + rename`).
  - Wire four-target QuickCheck property laws (`tests/jsonl-laws/`), shared Phase 1 conformance suites (`tests/jsonl-conformance/` on all four targets via `InMemoryFileSystem` plus OS disk suites on `native`, `wasm`, and `js`), and Gherkin acceptance tests (`tests/jsonl-acceptance/`).

### Out of Scope

The following items are explicitly excluded from this change and deferred to future changes if needed:

- Transactional inline projections (file-based JSONL has no multi-table SQL transaction; callers use `CatchUpRunner` / projection actors with `CheckpointStore`).
- Log compaction, stream archiving, or retention/pruning policies.
- Live filesystem push watchers (`@fs.Watcher` / tail notifications).
- Built-in OS filesystem runtime on `wasm-gc` (no standard OS filesystem host ABI exists on `wasm-gc`; callers on `wasm-gc` use `pkgs/eventing-jsonl/core` with a custom `JsonlFileSystem` implementation).
- Simultaneous cross-runtime locking between a `native`/`wasm` process and a `js` (Node.js) process writing to the exact same directory at the same time (documented explicitly as a target capability boundary).
- Any breaking changes or new external dependencies on `moonrockz/eventing` (`pkgs/eventing/`).

## Capabilities

### New Capabilities

- `jsonl-format-and-config`: Pure four-target JSONL externally tagged wire codec, multi-event batch framing, torn-tail classification, cross-platform `SafeFileStem` filename encoding, `manifest.json` metadata, validated `JsonlConfig` smart constructors, and the open `JsonlFileSystem` port with `InMemoryFileSystem`.
- `jsonl-event-store`: Append-only JSONL implementations of `EventStore`, `CheckpointStore`, and `SnapshotStore` supporting `SingleLog` and canonical `PerStream` layouts over a shared incremental byte-offset `LogIndex` with lazy payload reads, optimistic concurrency, global `EventId` idempotency, and per-key atomic checkpoints and snapshots.
- `jsonl-runtime-and-recovery`: OS filesystem runtime for `native`, `wasm`, and `js` (Node.js) with zero C stubs, two-tier in-process and cross-process locking, cross-process tail synchronization, streaming atomic torn-tail recovery, and shared Phase 1 conformance, law, and acceptance test suites.

### Modified Capabilities

<!-- None. This change implements the existing EventStore, CheckpointStore, and SnapshotStore contracts without modifying existing specifications. -->

## Tracking

- **Owning Epic:** `eventing-dbe`
- **Stories:** `eventing-dbe.1` through `eventing-dbe.6` (linked per task group in [tasks.md](tasks.md))

## Impact

- **Affected modules:**
  - `moonrockz/eventing-jsonl` (`pkgs/eventing-jsonl/`, new workspace member in `moon.work`): Adds `pkgs/eventing-jsonl/core` (four-target, depending on `moonrockz/eventing` and MoonBit core only) and `pkgs/eventing-jsonl` root runtime (`supported_targets = "native+wasm+js"`, depending on `moonrockz/eventing` and `moonbitlang/async@0.22.11`, plus a bundled Node.js `node:fs/promises` adapter on `js`). Shares the workspace version enforced by `scripts/versions.mbtx`.
  - `moonrockz/eventing-tests` (`tests/`): Adds `tests/jsonl-laws/` (four-target QuickCheck laws), `tests/jsonl-conformance/` (four-target `InMemoryFileSystem` conformance plus `native+wasm+js` OS disk conformance for both `SingleLog` and `PerStream`), and `tests/jsonl-acceptance/` (Gherkin acceptance scenarios via `moonrockz/moonspec`).
  - Workspace configuration (`moon.work`, `README.md`): Registers `./pkgs/eventing-jsonl` in `moon.work` and documents the new adapter in `README.md`. Existing `mise run test`, `mise run lint`, `mise run validate`, and `mise run build` discover and verify the new packages automatically with zero Docker requirement.
- **Preserved zero-dependency core:**
  - `moonrockz/eventing` (`pkgs/eventing/`): **Unchanged. Zero external dependencies on `moonrockz/eventing` is preserved.** `pkgs/eventing/moon.mod` continues to depend on MoonBit core only and compiles and tests on `wasm`, `wasm-gc`, `js`, and `native`.
