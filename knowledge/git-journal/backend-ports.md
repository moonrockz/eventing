---
type: Architecture
title: GitBackend Ports and Runtime Adapters
description: How moonrockz/eventing-git separates portable journal orchestration from CLI, GitHub REST, and browser runtimes.
---

# GitBackend Ports and Runtime Adapters

`moonrockz/eventing-git/core` keeps the entire `Journal` state machine on all
four MoonBit targets (`wasm`, `wasm-gc`, `js`, and `native`) with zero
`moonbitlang/async` dependency by programming against two open async port traits
composed into `GitBackend`.

## Port separation

1. **`LocalQueueStore`** (`load_queue`, `cas_queue`):
   Stores and compare-and-swaps the clone-local pending queue and pinned
   published `Oid`. In `CliGitBackend`, this uses a single Git commit under
   `LocalRef`. In serverless or browser hosts (Journeys 2 and 3), this can be a
   file, SQLite row, memory cell, or IndexedDB record with no local `.git/`.
2. **`GitRemoteStore`** (`fetch_remote_tip`, `read_commit`, `read_blob`,
   `is_ancestor`, `create_commit`, `cas_push`):
   Reads size-checked single-parent commits and flat `100644` blobs, verifies
   linear ancestry, builds flat commits, and performs atomic CAS pushes.
3. **`SplitGitBackend`**:
   Combines any `LocalQueueStore` with any `GitRemoteStore` into one
   `GitBackend`.

## Runtime implementations

- **`InMemoryGitBackend`** (`pkgs/eventing-git/core`, all four targets):
  Connects isolated clone queues and linked worktrees to one shared
  `InMemoryGitRemote` for deterministic conformance and fault injection.
- **`CliGitBackend`** (`pkgs/eventing-git`, `+native+wasm+js`):
  Executes Git plumbing via `moonbitlang/async/process` on `native`/`wasm` and
  `node:child_process` on Node.js (`js`), scrubbing all `GIT_*` variables and
  disabling hooks and signing.
- **`@moonrockz/eventing-git`** (`bindings/js/git` + `sdks/ts/packages/eventing-git`):
  Pure ESM Node.js TypeScript wrapper exposing `GitJournal.open` and
  `GitJournal.inMemory` through versioned `BridgeReply` envelopes.

See [Git Journal Domain Vocabulary](/git-journal/domain-vocabulary.md),
[Sync, Reconciliation, and Failure Semantics](/git-journal/sync-and-reconciliation.md),
and [Eventing Knowledge Bundle](/index.md).
