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
   commit under `LocalRef`), `MemoryQueueStore` (four-target in-memory CAS),
   `FileQueueStore` (`+native+wasm+js` atomic JSON records under a `QueueDir`
   with zero `git` binary), and `BrowserQueueStore` (four-target CAS over
   `BrowserQueueDb`, backed by single-transaction IndexedDB `readwrite` CAS in
   browsers).
2. **`GitRemoteStore`** (`fetch_remote_tip`, `read_commit`, `read_blob`,
   `is_ancestor`, `create_commit`, `cas_push`):
   Reads size-checked single-parent commits and flat `100644` blobs, verifies
   linear ancestry, builds flat commits, and performs atomic CAS pushes.
   `BrowserCachedRemoteStore` wraps any `GitRemoteStore` over `BrowserQueueDb`
   so offline browser reloads serve verified published objects with zero HTTP
   requests.
3. **`HttpTransport`** (`send`) and **`BrowserQueueDb`**:
   Four-target open async ports isolating `GitHubRemoteStore` and
   `BrowserQueueStore` logic from runtime I/O (`AsyncHttpTransport`,
   `IndexedDbQueueDb`, and `%async.suspend` `CallbackHttpTransport` /
   `CallbackBrowserQueueDb` adapters for `wasm-gc` browser hosts).
4. **`SplitGitBackend`**:
   Combines any `LocalQueueStore` with any `GitRemoteStore` into one
   `GitBackend`.

## Runtime implementations

- **`InMemoryGitBackend`**, **`MemoryQueueStore`**, and
  **`InMemoryBrowserQueueDb`** (`pkgs/eventing-git/core` and
  `pkgs/eventing-git/browser_core`, all four targets): Deterministic conformance,
  stateless edge queues, offline reload simulation, and fault injection.
- **`CallbackHttpTransport`** and **`CallbackBrowserQueueDb`**
  (`pkgs/eventing-git/browser_core`, all four targets): `%async.suspend`
  callback-continuation adapters enabling `wasm-gc` browser hosts to wire Web
  `fetch` and IndexedDB callbacks without `moonbitlang/async`.
- **`GitHubRemoteStore`** (`pkgs/eventing-git/github`, all four targets):
  Pure GitHub Git Data REST API (`2022-11-28`) implementation over any
  `HttpTransport` (flat `POST /git/trees`, base64 blobs, `/compare` ancestry,
  atomic `POST /git/refs` and `PATCH /git/refs/heads/{branch}` with
  `force: false`, plus in-memory verified-object caching).
- **`AsyncHttpTransport`** (`pkgs/eventing-git/github_http`, `+native+wasm+js`,
  zero `node:*` imports): Connects `GitHubRemoteStore` to `moonbitlang/async/http`.
- **`IndexedDbQueueDb`** and **`BrowserGitJournal`**
  (`pkgs/eventing-git/browser`, `js` only, zero `node:*` imports): Web Platform
  IndexedDB persistence (`meta`, `queues`, `commits`, `blobs`, format `1`) with
  atomic single-transaction CAS, `BroadcastChannel` tab sync, and Web `fetch`.
- **`CliGitBackend`** and **`FileQueueStore`** (`pkgs/eventing-git`,
  `+native+wasm+js`): Server adapters supporting either local Git plumbing or
  zero-CLI durable file queues + disk object caching with `Journal::github`.
- **`@moonrockz/eventing-git`**, **`@moonrockz/eventing-git/github`**, and
  **`@moonrockz/eventing-git/browser`**: Pure ESM TypeScript SDK where
  `./github` (Edge stateless) and `./browser` (Browser IndexedDB +
  `BroadcastChannel`) contain zero `node:*` imports and `.` adds Node.js
  `GitJournal.open` and `GitJournal.github` with optional `queueDir`.

See [Git Journal Domain Vocabulary](/git-journal/domain-vocabulary.md),
[Sync, Reconciliation, and Failure Semantics](/git-journal/sync-and-reconciliation.md),
and [Eventing Knowledge Bundle](/index.md).
