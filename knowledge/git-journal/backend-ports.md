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
   published `Oid`. Implementations include `CliGitBackend` (clone-local Git
   commit under `LocalRef`), `MemoryQueueStore` (four-target in-memory CAS), and
   `FileQueueStore` (`+native+wasm+js` atomic JSON records under a `QueueDir`
   with zero `git` binary).
2. **`GitRemoteStore`** (`fetch_remote_tip`, `read_commit`, `read_blob`,
   `is_ancestor`, `create_commit`, `cas_push`):
   Reads size-checked single-parent commits and flat `100644` blobs, verifies
   linear ancestry, builds flat commits, and performs atomic CAS pushes.
3. **`HttpTransport`** (`send`):
   Four-target open async HTTP port isolating `GitHubRemoteStore` protocol logic
   from `AsyncHttpTransport` (native TLS sockets on `native`/`wasm`, Web `fetch`
   on `js`) and deterministic test servers.
4. **`SplitGitBackend`**:
   Combines any `LocalQueueStore` with any `GitRemoteStore` into one
   `GitBackend`.

## Runtime implementations

- **`InMemoryGitBackend`** and **`MemoryQueueStore`** (`pkgs/eventing-git/core`,
  all four targets): Deterministic conformance, stateless edge queues, and fault
  injection.
- **`GitHubRemoteStore`** (`pkgs/eventing-git/github`, all four targets):
  Pure GitHub Git Data REST API (`2022-11-28`) implementation over any
  `HttpTransport` (flat `POST /git/trees`, base64 blobs, `/compare` ancestry,
  atomic `POST /git/refs` and `PATCH /git/refs/heads/{branch}` with
  `force: false`).
- **`AsyncHttpTransport`** (`pkgs/eventing-git/github_http`, `+native+wasm+js`,
  zero `node:*` imports): Connects `GitHubRemoteStore` to `moonbitlang/async/http`.
- **`CliGitBackend`** and **`FileQueueStore`** (`pkgs/eventing-git`,
  `+native+wasm+js`): Server adapters supporting either local Git plumbing or
  zero-CLI durable file queues with `Journal::github`.
- **`@moonrockz/eventing-git`** and **`@moonrockz/eventing-git/github`**:
  Pure ESM TypeScript SDK where `./github` contains zero `node:*` imports (Edge,
  Cloudflare Workers, Deno, Bun, browser, and Node.js safe) and `.` adds Node.js
  `GitJournal.open` and `GitJournal.github` with optional `queueDir`.

See [Git Journal Domain Vocabulary](/git-journal/domain-vocabulary.md),
[Sync, Reconciliation, and Failure Semantics](/git-journal/sync-and-reconciliation.md),
and [Eventing Knowledge Bundle](/index.md).
