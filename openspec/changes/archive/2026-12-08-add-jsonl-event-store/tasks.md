# Tasks

## 1. Workspace module scaffolding, configuration smart constructors, and `SafeFileStem`

Bead: `eventing-dbe.1`

- [x] 1.1 Register `./pkgs/eventing-jsonl` in `moon.work` and create `pkgs/eventing-jsonl/moon.mod` (matching workspace version, depending on `moonrockz/eventing` and `moonbitlang/async@0.22.11`) plus four-target `pkgs/eventing-jsonl/core/moon.pkg` (depending only on `moonrockz/eventing` and MoonBit core); verify with `mise run validate:packages` and `mise run validate:versions`.
- [x] 1.2 Implement validated domain types and smart constructors in `pkgs/eventing-jsonl/core/` (`JsonlRootDir`, `JsonlLayout`, `SyncPolicy`, `RecoveryPolicy`, `LockTimeout`, `StaleLockTtl`, `JsonlConfig`, `JsonlConfigError`, `JsonlOpenError`) with explicit required `layout` and `clock`; verify every boundary rule with unit tests across all four targets (`moon test pkgs/eventing-jsonl/core --target <t>`).
- [x] 1.3 Implement deterministic cross-platform `SafeFileStem` (`<slug>--<16-hex-fnv1a64>`) in `pkgs/eventing-jsonl/core/` and create `tests/jsonl-laws/` with four-target QuickCheck property laws covering config bounds, illegal path characters, Windows reserved names, and case-insensitive uniqueness; verify with `moon test tests/jsonl-laws` across `wasm`, `wasm-gc`, `js`, and `native`.

## 2. Externally tagged JSONL wire codec, batch framing, and torn-tail scanner

Bead: `eventing-dbe.2`

- [x] 2.1 Implement the pure four-target JSONL encoder and decoder in `pkgs/eventing-jsonl/core/` for event lines (`v: 1`), `manifest.json`, checkpoints, and snapshots using externally tagged `payload` unions (`{"json": ...}` and `{"binary": {"content_type": ..., "data_base64": ...}}` via `moonbitlang/core/encoding/base64`), grouped `"batch": {"index": i, "size": n}` framing for multi-event batches, optional-field omission, and lossless `Int64` JSON numbers (`Json::number` with `repr` + `@json.parse(..., preserve_number_repr=true)`); verify with unit tests covering NUL-bearing JSON, binary bytes, empty/ambiguous union rejection, and `Int64::MAX_VALUE`.
- [x] 2.2 Implement the pure byte-level log scanner (`scan_log_bytes`) classifying logs into `Complete`, `TornTail(valid_prefix_bytes~)`, or `MidFileCorruption` for truncated lines, invalid UTF-8, incomplete trailing multi-event batches, and mid-file corrupt lines; verify with unit tests and four-target QuickCheck codec/scanner laws in `tests/jsonl-laws/`.

## 3. Four-target `JsonlFileSystem` port, `InMemoryFileSystem`, lazy `LogIndex`, and store engine

Bead: `eventing-dbe.3`

- [x] 3.1 Define the open `JsonlFileSystem` trait (`mkdir_all`, `file_size`, `read_range`, `append_bytes`, `repair_prefix`, `write_atomic`, `list_files`, `acquire_lock`) and deterministic `InMemoryFileSystem` (supporting fault injection for torn tails, incomplete batches, mid-file corruption, and multi-handle sharing) in `pkgs/eventing-jsonl/core/`; verify with unit tests on all four targets.
- [x] 3.2 Implement `manifest.json` bootstrap and `LayoutMismatch` / `UnsupportedFormatVersion` checks, the shared incremental byte-offset `LogIndex` with lazy range reads, and `JsonlStore[FS]` / `JsonlEventStore[FS]` / `JsonlCheckpointStore[FS]` / `JsonlSnapshotStore[FS]` supporting both `SingleLog` (`events.jsonl`) and canonical `PerStream` (`streams/<SafeFileStem>.jsonl`) layouts plus idempotent `close()` lifecycle; verify with unit tests covering both layouts, OCC, global `EventId` uniqueness, idempotent retries, `StreamType` immutability, and lazy reads.
- [x] 3.3 Add `pkgs/eventing-jsonl/core/README.mbt.md` (with runnable `mbt check` examples), commit `pkgs/eventing-jsonl/core/pkg.generated.mbti`, and add four-target `InMemoryFileSystem` conformance tests for both `SingleLog` and `PerStream` in `tests/jsonl-conformance/`; verify all seven Phase 1 conformance checks pass on `wasm`, `wasm-gc`, `js`, and `native`.

## 4. Native and Wasm OS filesystem runtime (`moonbitlang/async/fs`)

Bead: `eventing-dbe.4`

- [x] 4.1 Create `pkgs/eventing-jsonl/moon.pkg` (`supported_targets = "+native+wasm"`, widened to `"+native+wasm+js"` in Group 5, with rationale comment and zero `.c` stubs) and implement `OsFileSystem` for `["native", "wasm"]` over `moonbitlang/async@0.22.11/fs`, including two-tier `@async.Mutex` + persistent never-unlinked `<root>/store.lock` OS advisory locking (`Shared` / `Exclusive`) bounded by `LockTimeout` (`@async.with_timeout_opt`), `SyncPolicy` (`Data`, `Full`, `NoSync`), and atomic `tmp + sync + rename(replace=true)` writes; verify with unit tests on `native` and `wasm`.
- [x] 4.2 Implement 64 KiB chunked streaming atomic torn-tail repair (`repair_prefix` via `<path>.recover.tmp` + `sync` + `rename(replace=true)` under `Exclusive` lock), cross-process incremental tail synchronization, and root `JsonlStore::open(config)` + re-exports; verify with torn-tail, `Strict` policy, mid-file corruption, and two-handle sync tests on `native` and `wasm`.
- [x] 4.3 Add `pkgs/eventing-jsonl/README.mbt.md` (documenting usage and the `native`/`wasm` vs. `js` cross-runtime locking boundary), commit `pkgs/eventing-jsonl/pkg.generated.mbti`, and wire real-disk `SingleLog` and `PerStream` conformance suites in `tests/jsonl-disk-conformance/` for `native` and `wasm`; verify all seven conformance checks pass on both targets.

## 5. Node.js `js` OS filesystem runtime (`node:fs/promises`)

Bead: `eventing-dbe.5`

- [x] 5.1 Implement the self-contained Node.js `node:fs/promises` adapter and `files_js.mbt` target-gated to `["js"]` using `@js_async.Promise::wait` with data-only error replies, atomic `tmp + sync + rename`, 64 KiB streaming `repair_prefix`, and atomic `"wx"` lease lockfile (`{pid, acquired_at_ms}`) with jittered retry until `LockTimeout`, dead-PID (`ESRCH`) detection, and `StaleLockTtl` reclaim; verify with unit tests covering stale-lock reclaim and lock timeouts on `js`.
- [x] 5.2 Wire real-disk `SingleLog` and `PerStream` conformance tests for `js` in `tests/jsonl-disk-conformance/` and verify all seven Phase 1 conformance checks pass under Node.js (`moon test tests/jsonl-disk-conformance --target js`).

## 6. Acceptance suite, workspace documentation, and full Strict verification

Bead: `eventing-dbe.6`

- [x] 6.1 Create `tests/jsonl-acceptance/` (`supported_targets = "+native+wasm+js"`) with Gherkin `.feature` files and `moonrockz/moonspec` step definitions covering reopen durability for `SingleLog` and `PerStream`, `manifest.json` layout/version guards, `RepairTornTail` vs. `Strict` recovery, mid-file corruption rejection, multi-handle incremental tail sync, cross-platform `SafeFileStem` identifiers, and `LockTimeout` failures; verify on `native`, `wasm`, and `js`.
- [x] 6.2 Update root `README.md` and `tests/README.md` to document `moonrockz/eventing-jsonl` and the `jsonl-laws`, `jsonl-conformance`, and `jsonl-acceptance` suites, confirm `pkgs/eventing/moon.mod` remains zero-dependency, and run full Strict verification (`mise run check` across `wasm`, `wasm-gc`, `js`, `native` plus `mise run test:scripts`) with zero warnings and non-zero tests on every target leg.

## Workflow follow-up

- Create the owning Beads epic and story child beads matching task groups 1 through 6 before claiming work.
- Run the read-only `code-review` checklist before opening or merging pull requests, and wait for `ci-ok` to pass.
- Archive `add-jsonl-event-store` (`openspec-archive-change`) in the PR landing the final task group, close Beads issues with PR and merge SHA, and sync with `bd dolt pull && bd dolt push`.
