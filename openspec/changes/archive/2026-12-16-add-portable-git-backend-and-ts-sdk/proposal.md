# Proposal

## Why

Today, `moonrockz/eventing-git` is locked to the `native` target because `Journal` calls `moonbitlang/async/process` directly to run the `git` CLI. Server applications running on MoonBit `wasm` or TypeScript (Node.js / Bun) cannot use `eventing-git`, and there is no backend seam to progressively replace the `git` CLI with a GitHub REST transport or browser storage. In addition, the `eventing-git` vocabulary (`Journal`, `Branch`, `Oid`, `LocalRef`, `TreeEntry`, `GitBackend`, `LocalQueueStore`, `GitRemoteStore`, `Revision`, `Publication`, `SyncResult`) is not yet captured in a Mission Control data dictionary and linked knowledge bundle.

This change delivers **Journey 1** of our four-journey Git-journal roadmap: separating `Journal` from the `git` CLI through a four-target `GitBackend` seam in `pkgs/eventing-git/core`, shipping `CliGitBackend` on `native`, `wasm`, and server `js`, publishing `@moonrockz/eventing-git` for Node.js/Bun, and adding a Mission Control SKOS data dictionary with linked OKF knowledge entries.

## What Changes

- Promote `Oid`, `Branch`, `Attempts`, `LocalRef`, `TreeEntry`, `GitError`, `Revision`, `Publication`, `Push`, `Outcome`, `Receipt`, `SyncResult`, the open `GitBackend` (`LocalQueueStore` + `GitRemoteStore`) port traits, the portable `Journal` state machine, and `InMemoryGitBackend` into `pkgs/eventing-git/core` across all four targets (`wasm`, `wasm-gc`, `js`, `native`) with zero `moonbitlang/async` dependency.
- Expand `pkgs/eventing-git` from `native`-only to `supported_targets = "+native+wasm+js"`, implementing `CliGitBackend` over `moonbitlang/async/process` (`native`, `wasm`) and `node:child_process` (`js`), while keeping `Journal(directory, branch)` backwards-compatible and adding `Journal::with_backend(branch, backend)`.
- Add a four-target `GitBackend` conformance suite (`tests/git-journal-conformance/`) and run `tests/git-journal-acceptance/` across `native`, `wasm`, and `js`.
- Add `bindings/js/git_wire/` (4-target wire codecs) and `bindings/js/git/` (ESM JS bridge), and add `sdks/ts/packages/eventing-git/` (`@moonrockz/eventing-git`) for Node.js/Bun with real Git repository tests, lockstep versioning, tarball verification, and CI/release wiring.
- Add a Mission Control SKOS data dictionary (`.mission-control/dictionary/git-journal.ttl`) and a linked OKF v0.3 knowledge bundle (`knowledge/index.md` and `knowledge/git-journal/*.md`) validated with `mission-control kb validate`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `git-journal`: Add the four-target `GitBackend` (`LocalQueueStore` + `GitRemoteStore`) contract, `InMemoryGitBackend` conformance coverage, `+native+wasm+js` `CliGitBackend` server support, and Mission Control data-dictionary and linked knowledge entries for `eventing-git` vocabulary.
- `ts-js-bridge`: Add `bindings/js/git_wire/` and the `bindings/js/git/` ESM foreign-library bridge exposing `moonrockz/eventing-git` through `BridgeReply` envelopes and guarded replay callbacks.
- `ts-storage-adapters`: Add the `@moonrockz/eventing-git` Node.js ESM package, update lockstep versioning (`scripts/versions.mbtx`), TypeScript build/test/pack tasks (`scripts/ts.mbtx`), and release publication lists (`scripts/release.mbtx`) for all five `@moonrockz/*` packages.

## Tracking

Epic `eventing-kly` tracks this change in stories `eventing-kly.1` through `eventing-kly.4`.

## Impact

- **Affected workspace modules and packages:**
  - `pkgs/eventing-git` (`moonrockz/eventing-git` and `moonrockz/eventing-git/core`)
  - `bindings/js` (`moonrockz/eventing-js-bridge`: new `git_wire/` and `git/` subpackages)
  - `sdks/ts/packages/eventing-git` (`@moonrockz/eventing-git`) and `sdks/ts/tests/`
  - `tests/` (`moonrockz/eventing-tests`: new `git-journal-conformance/`, expanded `git-journal-acceptance/` targets, `ts-bridge-laws/`)
  - `scripts/` (`versions.mbtx`, `ts.mbtx`, `release.mbtx`, `validate-packages.mbtx`)
  - `.mission-control/dictionary/git-journal.ttl` and `knowledge/` (Mission Control data dictionary and OKF v0.3 knowledge bundle)
- **Pure core guarantee:** `moonrockz/eventing` (`pkgs/eventing/`) is **not modified** and preserves **zero external dependencies** (MoonBit core only) across `wasm`, `wasm-gc`, `js`, and `native`.
- **Out of scope (planned for later journeys):**
  - Journey 2: CLI-free GitHub Git Data REST API remote transport and file-backed non-Git local queue stores.
  - Journey 3: Browser `@moonrockz/eventing-git/browser` entry, IndexedDB local queue store, and `wasm-gc` browser host adapters.
  - Journey 4: Pure MoonBit `.git/` loose/packfile ODB and vendor-neutral Git Smart HTTP (`git-upload-pack` / `git-receive-pack`).
  - Publishing a new release version (handled separately after merge and authorization).
