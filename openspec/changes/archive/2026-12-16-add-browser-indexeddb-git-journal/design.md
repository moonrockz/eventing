# Design: Browser IndexedDB Git Journal, wasm-gc Host Adapters, and `@moonrockz/eventing-git/browser` (Journey 3)

## Context

See [proposal.md](proposal.md) for motivation and scope.

After Journeys 1 and 2, `moonrockz/eventing-git` has:
- `pkgs/eventing-git/core` (all 4 targets, zero `moonbitlang/async`): `Journal`, `LocalQueueStore`, `GitRemoteStore`, `SplitGitBackend`, `MemoryQueueStore`, `InMemoryGitBackend`.
- `pkgs/eventing-git/github` (all 4 targets, zero `moonbitlang/async`): `GitHubConfig`, `HttpTransport`, and `GitHubRemoteStore` (with in-memory verified-object caching).
- `pkgs/eventing-git/github_http` (`+native+wasm+js`): `AsyncHttpTransport` using `moonbitlang/async/http` (Web `fetch` on `js`, zero `node:*` imports).
- `pkgs/eventing-git/` (`+native+wasm+js`): `CliGitBackend`, `FileQueueStore`, `FileCachedRemoteStore`, `Journal::github`.
- `bindings/js/git_github` (`js` ESM) + `@moonrockz/eventing-git/github` (zero `node:*` imports, stateless `MemoryQueueStore`).

Two constraints shape Journey 3:
1. `moonbitlang/async` does not support `wasm-gc` yet, whereas MoonBit language-level `async fn` and `%async.suspend` work on all four targets (`wasm`, `wasm-gc`, `js`, `native`).
2. Browser applications require durable client-side pending queues, durable verified-object caches (so offline `published()`, `pending()`, `preview()`, and `append()` survive page reloads), and cross-tab coordination without Node.js globals.

## Goals / Non-Goals

**Goals:**
- Reuse `pkgs/eventing-git/core` and `pkgs/eventing-git/github` verbatim with zero reconciliation or protocol duplication.
- Isolate pure four-target browser queue/cache/callback-adapter logic (`pkgs/eventing-git/browser_core`) from `js`-only Web Platform IndexedDB/`BroadcastChannel` bindings (`pkgs/eventing-git/browser`).
- Provide atomic, lockfile-free cross-tab `cas_queue` using a single IndexedDB `readwrite` transaction on `queues`.
- Keep `@moonrockz/eventing-git/browser` and `bindings/js/git_browser` 100% free of `node:*` imports and verified in real two-tab Chromium Playwright tests.

**Non-Goals:**
- Depending on `moonrockz/eventing-indexeddb` from `moonrockz/eventing-git`.
- Pure `.git/` loose/packfile ODB or vendor-neutral Git Smart HTTP (Journey 4).
- Browser OAuth UI, Service Worker background sync, or credential storage.

## Architecture

### Layering and Target Boundaries

```mermaid
flowchart TD
  subgraph Pure4["All 4 Targets (wasm, wasm-gc, js, native) — Zero moonbitlang/async"]
    Core["pkgs/eventing-git/core (Journal, SplitGitBackend, LocalQueueStore, GitRemoteStore)"]
    GH["pkgs/eventing-git/github (GitHubConfig, HttpTransport, GitHubRemoteStore)"]
    BC["pkgs/eventing-git/browser_core (BrowserQueueDb, BrowserQueueStore, BrowserCachedRemoteStore, Callback* wasm-gc adapters)"]
    BC --> Core
    BC --> GH
    GH --> Core
  end

  subgraph JSBrowser["Target: js only — Zero node:* imports"]
    GHHTTP["pkgs/eventing-git/github_http (AsyncHttpTransport / Web fetch)"]
    BR["pkgs/eventing-git/browser (BrowserIdbEnv, IndexedDbQueueDb, BroadcastChannel, BrowserGitJournal)"]
    Bridge["bindings/js/git_browser (ESM foreign_library, BridgeReply v1)"]
    TS["@moonrockz/eventing-git/browser (TypeScript subpath)"]
    BR --> BC
    BR --> GH
    BR --> GHHTTP
    Bridge --> BR
    TS --> Bridge
  end
```

### Offline Append, Sync, and Reload Sequence

```mermaid
sequenceDiagram
  participant TabA as Tab A (BrowserGitJournal)
  participant IDB as IndexedDB (queues / commits / blobs)
  participant BC as BroadcastChannel
  participant TabB as Tab B (BrowserGitJournal)
  participant GH as GitHub REST API (fetch)

  TabA->>IDB: cas_queue (single readwrite tx on queues)
  IDB-->>TabA: committed (version=1)
  TabA->>BC: post QueueNotification
  BC-->>TabB: deliver QueueNotification (subscribe callback)
  TabA->>GH: fetch_remote_tip / create_commit / cas_push
  GH-->>TabA: new tip commit + tree + blobs
  TabA->>IDB: put verified commit + blobs (commits / blobs stores)
  TabA->>IDB: cas_queue adopt published tip (version=2)
  TabA->>BC: post QueueNotification (published=tip)
  Note over TabA,GH: Network goes offline; Tab A reloads
  TabA->>IDB: load_queue + read_commit + read_blob (0 HTTP calls)
  IDB-->>TabA: verified Revision + pending queue
```

## Decisions

| ID | Decision | Type | Summary |
| --- | --- | --- | --- |
| **SDK-1** | Expose browser journal as `@moonrockz/eventing-git/browser` subpath on `@moonrockz/eventing-git` | **Owner** | Avoids proliferating a 6th npm package while keeping `.` (Node.js), `./github` (Edge stateless), and `./browser` (Browser IndexedDB) cleanly tree-shakeable and lint-checked for zero `node:*` imports. |
| **IDB-1** | Dedicated 4-store IndexedDB schema (`meta`, `queues`, `commits`, `blobs`) inside `pkgs/eventing-git/browser` | **Owner** | Keeps `moonrockz/eventing-git/moon.mod` free of a dependency on `moonrockz/eventing-indexeddb` and models single-transaction queue CAS + content-addressed object caching directly without EventStore overhead. |
| **WASM-1** | Pure four-target `pkgs/eventing-git/browser_core` with `%async.suspend` callback adapters (`CallbackBrowserQueueDb`, `CallbackHttpTransport`) | **Call** | Enables full 4-target conformance testing (including `wasm-gc`) via `InMemoryBrowserQueueDb` AND gives `wasm-gc` browser hosts a concrete callback-continuation bridge for `indexedDB` and `fetch` without needing `moonbitlang/async`. |
| **IDB-2** | Single-transaction `readwrite` CAS on `queues` + schema format check (`meta.format === 1`) | **Call** | IndexedDB natively serializes `readwrite` transactions across tabs in the same origin, eliminating lockfiles and stale-lock races while failing closed on unsupported newer schema versions (`> 1`). |
| **BC-1** | Best-effort `BroadcastChannel` notifications scoped by `(database, branch)` with untrusted-input parsing | **Call** | Mirrors `pkgs/eventing-indexeddb/broadcast_js.mbt`: malformed or foreign-database messages are ignored, subscriber throws are isolated, `unref()` avoids hanging Node/fake-indexeddb exit, and `close()` disconnects listeners. |

### SDK-1. Subpath Export `@moonrockz/eventing-git/browser` (**Owner**)

Adding `"./browser"` and `"./browser/bridge"` to `sdks/ts/packages/eventing-git/package.json` parallels Journey 2's `"./github"` and `"./github/bridge"` exports and reuses `sdks/ts/packages/eventing-git/src/shared.ts` directly.
- **Alternative considered:** Creating a separate `@moonrockz/eventing-git-browser` npm package. Rejected because it duplicates shared Git/GitHub TypeScript value codecs, adds a 6th lockstep release tarball, and splits docs/discovery when package `exports` already isolate zero-Node-import entry points (enforced by `scripts/ts.mbtx lint`).

### IDB-1. Dedicated IndexedDB Schema in `pkgs/eventing-git/browser` (**Owner**)

`IndexedDbQueueDb` opens a dedicated IndexedDB database (version `1`) with four object stores:
- `meta`: key `"schema"` -> `{ format: 1 }`. On open, if `format > 1`, close and raise `BrowserStoreError::UnsupportedSchemaVersion`.
- `queues`: key `local_ref` (`String`) -> JSON string of `{ format: 1, version: Int64, published: String?, pending_json: String }`.
- `commits`: key `oid` (`String`) -> JSON string of `{ format: 1, oid, parent, entries }` (same verified wire format as `FileCachedRemoteStore`).
- `blobs`: key `oid` (`String`) -> verified UTF-8 blob string.
- **Alternative considered:** Depending on `moonrockz/eventing-indexeddb`. Rejected because `eventing-indexeddb` is an `EventStore` with global-position event tables, checkpoints, and snapshots; coupling `eventing-git` to it would pull unnecessary runtime weight and schema complexity into every Git journal consumer.

### WASM-1. Four-Target `browser_core` and `%async.suspend` Callback Adapters (**Call**)

`pkgs/eventing-git/browser_core` imports only `moonbitlang/core/*`, `moonrockz/eventing`, `moonrockz/eventing-git/core`, and `moonrockz/eventing-git/github` (zero `moonbitlang/async`).
- `BrowserQueueStore` implements `@journal.LocalQueueStore` over `&BrowserQueueDb`, computing `QueueToken("idb-\{version}-\{sha256}")`, delegating atomic CAS to `BrowserQueueDb::cas_queue_raw`, and invoking an optional `on_commit` hook only after CAS returns `true`.
- `BrowserCachedRemoteStore` wraps any `&@journal.GitRemoteStore` + `&BrowserQueueDb`, serving `read_commit` and `read_blob` from `commits`/`blobs` after re-checking `max_tree_bytes`, `max_files`, and `max_bytes` limits, and writing verified responses back on cache miss.
- `CallbackHttpTransport` and `CallbackBrowserQueueDb` use MoonBit's native `%async.suspend` primitive so a `wasm-gc` host (or any custom event loop) can hand an operation request to the host and resume the suspended coroutine via `(Result[...]) -> Unit` callbacks when `fetch` or `indexedDB` completes.

### IDB-2. Single-Transaction CAS and Lifecycle Safety (**Call**)

Inside `IndexedDbQueueDb::cas_queue_raw(local_ref, expected_raw, next_raw)`:
1. Reject immediately with `BrowserStoreError::Closed` (mapped to `GitError::CommandFailed("idb_closed", 1)` when invoked through `LocalQueueStore`) if `closed` is true.
2. Open one `readwrite` transaction on `["queues"]`.
3. Issue `store.get(local_ref)`; in `onsuccess`, verify `current === expected_raw` (treating `undefined` as `None`).
4. If unequal, do not mutate; wait for `tx.oncomplete` and resolve `false`.
5. If equal, issue `store.put(next_raw, local_ref)`; wait for `tx.oncomplete` and resolve `true`.
6. Map `QuotaExceededError` or aborted transactions to typed errors without swallowing failures.
7. Handle `db.onversionchange` and `db.onclose` by marking the handle closed so stale tabs fail cleanly instead of hanging.

### BC-1. Cross-Tab `BroadcastChannel` Notifications (**Call**)

`BrowserBroadcastNotifier` mirrors `pkgs/eventing-indexeddb/broadcast_js.mbt`:
- Optional `BrowserChannelName` on `BrowserJournalConfig`.
- Encodes `QueueNotification` as canonical JSON `{ format: 1, database, branch, local_ref, published, version }`.
- Incoming messages pass through `QueueNotification::parse_untrusted(raw)` and are filtered by `database` and `branch` before delivering to subscribers in snapshot order.
- Each subscriber callback is guarded against throws; `subscribe` returns an idempotent unsubscribe function; `close()` closes the `BroadcastChannel` and clears subscribers.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Browser CORS restrictions when calling `api.github.com` or custom GitHub Enterprise / proxy bases | GitHub's Git Data API supports browser CORS with bearer tokens and standard headers (`Accept`, `Authorization`, `X-GitHub-Api-Version`, `Content-Type`); `GitHubConfig::user_agent` is omitted or overridable where browsers forbid setting `User-Agent` header (`fetch` silently strips/forbids `User-Agent` in some browser engines—test in real Chromium!). |
| `fetch` in Chromium forbids or warns on custom `User-Agent` header or preflight CORS headers | Verify in real Chromium Playwright E2E test (`git-browser.test.ts`) against a CORS-enforcing local HTTP server (`Access-Control-Allow-Origin`, `Access-Control-Allow-Methods: GET, POST, PATCH, OPTIONS`, `Access-Control-Allow-Headers: Accept, Authorization, Content-Type, X-GitHub-Api-Version`). Ensure browser `AsyncHttpTransport` / `GitHubRemoteStore` behaves cleanly under real Chromium `fetch`. |
| IndexedDB `QuotaExceededError` while writing verified object cache (`commits`/`blobs`) | Treat object-cache writes as best-effort (never abort a verified `sync()` if optional cache storage hits quota), while treating `queues` CAS writes as strict errors so unacknowledged pending batches are never silently dropped. |
| IndexedDB `onversionchange` when another tab upgrades schema | Close the `IDBDatabase` handle in `onversionchange` and mark the journal closed so subsequent calls fail cleanly with `Closed` rather than blocking the upgrade indefinitely. |
| Token leakage in IndexedDB, `BroadcastChannel`, or `BridgeReply` errors | Never store `GitHubToken` in IndexedDB or `BroadcastChannel` payloads; keep `GitHubToken` strictly in memory and redacted in all `Debug` and error representations. |

## Migration Plan

Additive release; no breaking changes to existing `.`, `./github`, or MoonBit `pkgs/eventing-git` APIs.
