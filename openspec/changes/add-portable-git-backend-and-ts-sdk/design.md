# Design

## Context

`moonrockz/eventing-git` currently splits pure stream history, replay planning, and cursor logic (`pkgs/eventing-git/core/`, four targets) from `Journal` (`pkgs/eventing-git/`, `native` only). All Git orchestration (`state.mbt`, `sync.mbt`, `tree.mbt`, `capacity.mbt`) lives in the root package and calls `git` through `moonbitlang/async/process`. As a result, MoonBit `wasm` servers and TypeScript Node.js/Bun hosts cannot use `eventing-git`, and there is no backend boundary for future CLI-free GitHub REST or browser implementations.

In the workspace's pinned toolchain (`moonbitlang/async@0.22.11`), `moonbitlang/async/process` already supports both `native` and `wasm`, and `moonbitlang/async/js_async` already supports Node.js Promise interop on `js` (as proven in `pkgs/eventing-jsonl`). See [proposal.md](proposal.md).

## Goals / Non-Goals

**Goals:**
- Separate the `Journal` state machine from the `git` CLI behind an open four-target `GitBackend` contract (`LocalQueueStore` + `GitRemoteStore`) in `pkgs/eventing-git/core` with zero `moonbitlang/async` dependency.
- Ship `CliGitBackend` on `native`, `wasm`, and server `js` (Node.js / Bun) while keeping `Journal(directory, branch)` backwards-compatible.
- Ship `@moonrockz/eventing-git` (`bindings/js/git_wire/`, `bindings/js/git/`, `sdks/ts/packages/eventing-git/`) in lockstep with the existing `@moonrockz/*` npm workspace.
- Capture the `eventing-git` domain vocabulary in a Mission Control SKOS data dictionary and linked OKF v0.3 knowledge bundle.
- Align the backend ports with a four-journey roadmap optimized for GitHub as the first CLI-free remote.

**Non-Goals:**
- Implementing GitHub Git Data REST API transport (Journey 2), browser IndexedDB queue storage or `wasm-gc` browser adapters (Journey 3), or pure MoonBit `.git/` packfile ODB / Smart HTTP (Journey 4).
- Changing the format 1 manifest, blob size caps (8 MiB blob / 32 MiB tree / 1024 files), or `refs/eventing/journals/<sha256>` ref hashing.
- Modifying `pkgs/eventing/` or adding any dependency to the pure core module.

## User-journey roadmap

This change implements **Journey 1** and defines the stable ports that unlock Journeys 2 through 4 without rewriting `Journal` callers. See [Journey sequence](#journey-sequence).

| Journey | Target environments | Unlocked user experience | Backend composition |
| --- | --- | --- | --- |
| **1 (This change)** | `native`, `wasm`, Node/Bun `js`, `@moonrockz/eventing-git` | Run `eventing-git` on MoonBit (`native`/`wasm`) and TypeScript servers against local Git repos; test full `Journal` workflows on all 4 targets via `InMemoryGitBackend` | `CliGitBackend` (`native`/`wasm`/`js`) + `InMemoryGitBackend` (4 targets) |
| **2 (Next)** | `native`, `wasm`, `js` servers/containers/edge (no `git` binary, no clone) | Sync directly with GitHub (`__mission-control__`) using a GitHub token and a local queue file or memory store | `FileLocalQueueStore` + `GitHubRemoteStore` over `moonbitlang/async/http` |
| **3** | Browser `js` (PWA / web UI) and `wasm-gc` | Queue offline in browser IndexedDB and sync directly to GitHub via `fetch` or a thin auth proxy | `IndexedDbLocalQueueStore` + `GitHubRemoteStore` |
| **4** | Universal self-hosted Git / high-throughput local repos | CLI-free local `.git/` loose/packfile ODB and vendor-neutral Git Smart HTTP (`git-upload-pack` / `git-receive-pack`) | `FsOdbLocalStore` + `SmartHttpRemoteStore` |

#### Journey sequence

```mermaid
flowchart LR
  J1["Journey 1: GitBackend seam + native/wasm/js CLI + @moonrockz/eventing-git"]
  J2["Journey 2: Zero-CLI GitHub REST server & edge"]
  J3["Journey 3: Browser IndexedDB + wasm-gc + GitHub REST"]
  J4["Journey 4: Pure .git ODB + vendor-neutral Smart HTTP"]
  J1 --> J2 --> J3 --> J4
```

## Decisions

### PORT-1. Place `GitBackend` and portable `Journal` inside `pkgs/eventing-git/core` (Call)

Consider a Mission Control server running on MoonBit `wasm` or Node.js that queues two events on `Branch("__mission-control__")`, calls `sync()`, approves a replay callback on conflict, and verifies an archive record. All verification rules — manifest round-trip comparison, blob/tree byte caps, single-parent commit checks, archive ancestry checks, capacity reservations, and queue adoption — are target-independent.

Move `Oid`, `Branch`, `Attempts`, `LocalRef`, `TreeEntry`, `GitError`, `Revision`, `Publication`, `Push`, `Outcome`, `Receipt`, `SyncResult`, the open port traits, `Journal`, and `InMemoryGitBackend` into `pkgs/eventing-git/core`. Use MoonBit's native `async` syntax on trait methods so `pkgs/eventing-git/core` stays **four-target** and adds **zero `moonbitlang/async` dependency**, matching `pkgs/eventing-jsonl/core` and `pkgs/eventing-indexeddb/core`. Re-export the public types and constructors from `pkgs/eventing-git` so existing imports (`@git.Branch`, `@git.Journal`, `@git.GitError`, `@git.Receipt`, `@git.SyncResult`) stay source-compatible.

*Alternatives considered:*
- Creating a separate `pkgs/eventing-git/engine` subpackage: adds an extra package hop for callers without removing any dependency, because `pkgs/eventing-git/core` already imports every core dependency `Journal` needs (`moonrockz/eventing`, `archives`, `digest`, `json`, `utf8`, `base64`, `buffer`).
- Abstracting at a raw `GitCli` command runner (`run(args, stdin)`): leaks CLI flags and stdout parsing into every future non-CLI backend (GitHub REST, IndexedDB, Smart HTTP).

### PORT-2. Split backend responsibilities into `LocalQueueStore` and `GitRemoteStore` composed by `GitBackend` (Call)

In a local Git clone (`CliGitBackend`), the pending queue lives in a single Git commit under `refs/eventing/journals/<sha256>` whose parent pins the last published tip against `git gc`. In Journey 2 (GitHub REST serverless) and Journey 3 (browser IndexedDB), there is no local `.git/` directory: the local queue is an atomic CAS record `(queue_token, published_tip : Oid?, pending_json : String)` stored in a file, SQLite, memory, or IndexedDB, while published commits and blobs live on GitHub.

Model the backend seam with domain-typed values (no raw strings bypassing smart constructors) and two cohesive open traits composed into `GitBackend`:

- **Domain types:**
  - `Oid`: validated 40-char SHA-1 or 64-char SHA-256 lowercase hex object ID (`Oid::Oid(String) -> Oid raise GitError`).
  - `LocalRef`: derived from `Branch` (`refs/eventing/journals/<sha256>`), valid by construction.
  - `TreeEntry`: immutable struct with validated flat file path (`<= 80` chars, `[a-z0-9.-]`), `Oid`, and checked byte size (`<= max_blob`), guaranteeing symlinks and subtrees cannot cross the backend boundary.
  - `CommitInfo`: immutable struct with `oid : Oid`, single optional `parent : Oid?` (backends reject merge commits with `InvalidObject("merge commit")`), and `entries : ReadOnlyArray[TreeEntry]`.
  - `QueueToken`: opaque compare-and-swap concurrency token (`Oid` for Git-ref queues, version/etag for non-Git queues).
- **Port traits:**
  - `pub(open) trait LocalQueueStore`:
    - `async load_queue(Self, local_ref : LocalRef) -> (QueueToken?, Oid?, String)? raise GitError`
    - `async cas_queue(Self, local_ref : LocalRef, expected : QueueToken?, published : Oid?, pending_json : String) -> Bool raise GitError`
  - `pub(open) trait GitRemoteStore`:
    - `async fetch_remote_tip(Self, branch : Branch) -> Oid? raise GitError`
    - `async read_commit(Self, oid : Oid, max_commit_bytes : Int32, max_tree_bytes : Int32, max_files : Int32) -> CommitInfo raise GitError`
    - `async read_blob(Self, oid : Oid, max_bytes : Int32) -> String raise GitError`
    - `async is_ancestor(Self, older : Oid, newer : Oid) -> Bool raise GitError`
    - `async create_commit(Self, files : Map[String, String], parent : Oid?) -> Oid raise GitError`
    - `async cas_push(Self, branch : Branch, tip : Oid, expected : Oid?) -> Bool raise GitError`
  - `pub(open) trait GitBackend`: combines `LocalQueueStore` and `GitRemoteStore`, with a `SplitGitBackend` combinator so future journeys mix any queue store with any remote store.

See [Journal sync over GitBackend](#journal-sync-over-gitbackend) and [specs/git-journal/spec.md](specs/git-journal/spec.md).

#### Journal sync over GitBackend

```mermaid
sequenceDiagram
  participant App as Caller (native / wasm / TS)
  participant J as Portable Journal (core)
  participant Q as LocalQueueStore
  participant R as GitRemoteStore
  App->>J: sync(replay, attempts, archives)
  J->>Q: load_queue(local_ref)
  Q-->>J: (token, published_tip, pending_json)
  J->>R: fetch_remote_tip(branch)
  R-->>J: remote_tip?
  J->>R: read_commit + read_blob (verify limits & canonical tree)
  J->>R: is_ancestor(published_tip, remote_tip)
  J->>J: plan(pending, replay, reserve)
  J->>R: create_commit(files, remote_tip)
  J->>R: cas_push(branch, candidate_tip, remote_tip)
  J->>R: fetch_remote_tip + verify readback
  J->>Q: cas_queue(token, verified_tip, remaining_pending)
  J-->>App: SyncResult(revision, pending, outcome)
```

*Failure and recovery:* If `cas_push` returns `false` (race or lost reply), `Journal` re-fetches and verifies readback before retrying up to `Attempts`; if `cas_queue` returns `false` (concurrent local writer or linked worktree), `Journal` reloads and retries up to 8 times before raising `GitError::LocalContention`.

### CLI-1. Target-gate `CliGitBackend` to `+native+wasm+js` with zero C stubs (Call)

Mirror `pkgs/eventing-jsonl/moon.pkg`:
- Set `supported_targets = "+native+wasm+js"` in `pkgs/eventing-git/moon.pkg` with an explicit comment explaining that `wasm-gc` callers use `moonrockz/eventing-git/core` with a custom `GitBackend`.
- Split the process runner cleanly via `options(targets: ...)`:
  - `cli_native_wasm.mbt` (`["native", "wasm"]`): runs `git` via `moonbitlang/async/process` (`collect_output` + `write_to_process`) and `@env.get_env_vars`.
  - `cli_js.mbt` (`["js"]`): runs `git` via `node:child_process.spawn` bridged through `moonbitlang/async/js_async`, returning an opaque `#external` reply object (`code`, `stdout`, `spawnError`) so no raw JS exception escapes into MoonBit.
- Both implementations share the exact same scrubbed environment (`GIT_*` stripped, fixed author/committer, `GIT_TERMINAL_PROMPT=0`, `GIT_NO_REPLACE_OBJECTS=1`) and plumbing flags (`-c core.hooksPath=/dev/null -c commit.gpgSign=false`).
- Keep `Journal::Journal(directory : String, branch : Branch) -> Journal` constructing `CliGitBackend` on `+native+wasm+js` so existing callers need zero edits.

*Alternatives considered:*
- Requiring a separate `eventing-git-node` module: splits versioned docs and complicates the workspace compared to the `+native+wasm+js` pattern already established by `moonrockz/eventing-jsonl`.

### TS-1. Expose `@moonrockz/eventing-git` through `bindings/js/git_wire/` and `bindings/js/git/` (Call)

Follow the exact JS bridge architecture in [specs/ts-js-bridge/spec.md](specs/ts-js-bridge/spec.md) and [specs/ts-storage-adapters/spec.md](specs/ts-storage-adapters/spec.md):
- `bindings/js/git_wire/` (4 targets): externally tagged camelCase wire codecs for `Branch`, `Attempts`, `BatchId`, `Batch`, `JournalEvent`, `Prefix`, `Cursor`, `Entry`, `Revision`, `Publication`, `Push`, `Outcome`, `Conflict`, `Receipt`, `SyncResult`, and `GitError` / `JournalError`, with binary payload sidecar indices (`blobs: Array[Bytes]`) and committed golden vectors verified in `tests/ts-bridge-laws/`.
- `bindings/js/git/` (`js`-only ESM `foreign_library`): kind-tagged handles for `Journal` and `Publication` (plus `InMemoryGitBackend` handles for zero-CLI unit tests), native `Promise<BridgeReply>` async exports, defensive `Bytes` copies, `Int32`/`Int64` validation in MoonBit, and a guarded synchronous trampoline for the `replay(batch, observedEntries)` callback that catches throws and rejects thenables cleanly.
- `sdks/ts/packages/eventing-git/`: pure ESM Node.js package (`engines.node >= 22.12.0`, `"sideEffects": false`, `peerDependencies["@moonrockz/eventing"]` pinned in lockstep, exports `.` and `./bridge`). Exposes opaque smart constructors returning externally tagged `Result<T, E>` and `GitJournal.open({ directory, branch })` plus `GitJournal.inMemory({ branch })`.
- Update `scripts/versions.mbtx`, `scripts/ts.mbtx`, `scripts/release.mbtx`, and `sdks/ts/package.json` so all five `@moonrockz/*` packages build, lint, test, pack, and release in lockstep.

### KB-1. Author SKOS data dictionary and OKF v0.3 knowledge bundle validated by Mission Control (Call)

To keep the expanding `eventing-git` domain vocabulary unambiguous across MoonBit, TypeScript, OpenSpec, and Mission Control:
- Create `.mission-control/dictionary/git-journal.ttl` defining SKOS concepts (`skos:prefLabel`, `skos:definition`, `skos:scopeNote`, `skos:related`) for: `Journal`, `Branch`, `Oid`, `LocalRef`, `TreeEntry`, `GitBackend`, `LocalQueueStore`, `GitRemoteStore`, `Revision`, `Publication`, `SyncResult`, `Outcome`, `Receipt`, `Attempts`, `ReplayDecision`, `JournalCursor`, and `StreamArchive`. Include explicit `skos:scopeNote` distinctions where terms can be confused (for example, `Revision` vs `StreamVersion`, `Branch` vs `LocalRef`, `Receipt::Queued` vs `Receipt::Published`).
- Create a linked OKF v0.3 knowledge bundle under `knowledge/` (`knowledge/index.md` with `okf_version: "0.3"` and `knowledge/git-journal/*.md` concept notes linked with root-relative paths) outside `docs/` so Telescope site navigation (`site/site.json`) is unaffected.
- Verify the bundle with `mission-control kb validate knowledge --strict` (zero errors and zero warnings).

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Moving types from `pkgs/eventing-git` to `pkgs/eventing-git/core` could break existing `@git.*` callers | Re-export type aliases and constructors from `pkgs/eventing-git` and verify `pkg.generated.mbti` plus all existing `tests/git-journal-*` tests stay compatible. |
| `node:child_process` on `js` could differ from `moonbitlang/async/process` on Windows or large stdin/stdout blobs (up to 8 MiB) | Stream stdin via `child.stdin.end(Buffer.from(input, "utf8"))`, collect stdout buffers without `maxBuffer` truncation, map spawn errors to typed `GitError::CommandFailed`, and run the full `tests/git-journal-acceptance` suite on `js`, `wasm`, and `native`. |
| Synchronous JS `replay` callback inside `Journal::sync` could throw or return a `Promise` | Wrap callback invocation in the bridge's try/catch + thenable-rejection trampoline (same pattern as IndexedDB/SQLite inline projections) so pending proposals stay intact and `sync` resolves to a typed `{ err }`. |
| `mission-control` binary is not yet pinned in `.config/mise/config.toml` for CI | Keep `mission-control kb validate knowledge --strict` as a documented local/optional validation check in Journey 1, and avoid breaking CI when `mission-control` is absent. |

## Migration Plan

1. Move portable types, `GitBackend`, `InMemoryGitBackend`, and `Journal` into `pkgs/eventing-git/core` while preserving `pkgs/eventing-git` public exports.
2. Add `cli_native_wasm.mbt` and `cli_js.mbt`, widen `pkgs/eventing-git` and `tests/git-journal-acceptance` to `+native+wasm+js`, and add four-target `tests/git-journal-conformance`.
3. Add `bindings/js/git_wire/`, `bindings/js/git/`, and `sdks/ts/packages/eventing-git/`, wire into `scripts/{versions,ts,release}.mbtx`, and run `mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, and `mise run pack:ts`.
4. Add `.mission-control/dictionary/git-journal.ttl` and `knowledge/`, validate with `mission-control kb validate knowledge --strict`, and archive this change on the PR landing the final story.

See [tasks.md](tasks.md).
