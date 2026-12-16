# Proposal: Zero-CLI GitHub REST GitBackend, FileQueueStore, and Edge TS SDK (Journey 2)

## Why

Journey 1 (`add-portable-git-backend-and-ts-sdk`) separated the portable `Journal` engine behind `LocalQueueStore`, `GitRemoteStore`, and `GitBackend`, and shipped `CliGitBackend` across `native`, `wasm`, Node.js (`js`), and `@moonrockz/eventing-git`. However, every real remote publication still requires a local `git` binary and a local `.git/` repository checkout.

Containers, serverless functions, Cloudflare Workers, edge runtimes, and lightweight Node.js/WASM services often have a GitHub token and HTTPS network access without `git` on `PATH` or a local clone. Journey 2 unlocks zero-CLI GitHub journals on `native`, `wasm`, `js`, and Edge runtimes while keeping all GitHub REST protocol logic pure and four-target (`wasm`, `wasm-gc`, `js`, `native`) so Journey 3 (browser IndexedDB + `fetch`) reuses the exact same implementation without duplication.

## What Changes

1. **Four-target `MemoryQueueStore`, `HttpTransport`, and `GitHubRemoteStore`:**
   - Add `MemoryQueueStore` (with monotonic `QueueToken` CAS and `share()`) in `pkgs/eventing-git/core` across all four targets (`wasm`, `wasm-gc`, `js`, `native`) with zero `moonbitlang/async` dependency.
   - Add pure four-target package `pkgs/eventing-git/github` (`moonrockz/eventing-git/github`) with validated domain types (`GitHubOwner`, `GitHubRepo`, `GitHubToken` with redacted `Debug`, `GitHubApiBase`, `GitHubConfig`, `GitHubError`, `HttpMethod`, `HttpRequest`, `HttpResponse`), the open async `HttpTransport` port trait, and `GitHubRemoteStore` implementing `@core.GitRemoteStore` over GitHub's Git Data REST API (flat JSON trees, base64 blobs, single-parent commits, `/compare/{older}...{newer}` ancestry, atomic `POST /git/refs` root creation, and atomic `PATCH /git/refs/heads/{branch}` with `force: false`).
   - Add a deterministic four-target `FakeGitHubServer` in `tests/git-journal-conformance/` and run the full `GitBackend` conformance contract against `GitHubRemoteStore` across `wasm`, `wasm-gc`, `js`, and `native`.

2. **Server and Edge `AsyncHttpTransport` and zero-CLI `FileQueueStore` (`+native+wasm+js`):**
   - Add `pkgs/eventing-git/github_http` (`supported_targets = "+native+wasm+js"`, zero `node:*` imports) implementing `AsyncHttpTransport` over `moonbitlang/async/http` (native sockets/TLS on `native` and `wasm`, standard Web `fetch` on `js`), plus convenience `Journal` builders.
   - Add `QueueDir` and `FileQueueStore` (`supported_targets = "+native+wasm+js"`) storing clone-local pending queues as atomic temp-file + rename JSON records under a directory without invoking `git` or requiring `.git/`.
   - Add live local HTTP server acceptance and conformance tests on `native`, `wasm`, and `js`.

3. **Edge-safe JS bridge and `@moonrockz/eventing-git/github` TypeScript SDK:**
   - Add `bindings/js/git_github/` (`js`-only ESM `foreign_library`, zero `node:*` imports) exposing `GitHubRemoteStore` + `AsyncHttpTransport` (Web `fetch`) + `MemoryQueueStore` through versioned `BridgeReply` envelopes (`wireVersion: 1`) with redacted errors and guarded synchronous `replay` callbacks.
   - Export `@moonrockz/eventing-git/github` (zero `node:*` imports, Edge/browser/Worker/Node safe) from `sdks/ts/packages/eventing-git/` and add `GitJournal.github({ branch, github, queueDir? })` to `@moonrockz/eventing-git` for zero-CLI Node.js servers with optional durable `FileQueueStore` persistence.
   - Verify `@moonrockz/eventing-git/github` passes `lint:ts` forbidden-Node-imports checks and passes Node.js acceptance tests against a local HTTP GitHub Git Data API mock server.

4. **SKOS Data Dictionary and OKF Knowledge Bundle updates:**
   - Extend `.mission-control/dictionary/git-journal.ttl` (under `https://moonrockz.github.io/eventing/dict/git-journal/`) with all new Journey 2 types and ports.
   - Update `knowledge/git-journal/*.md` and `pkgs/eventing-git/README.mbt.md`, verified with `mission-control kb validate knowledge --strict` and `mission-control dictionary audit knowledge`.

## Capabilities

### Modified Capabilities
- `git-journal`: Add four-target `MemoryQueueStore`, `HttpTransport`, `GitHubRemoteStore`, `+native+wasm+js` `AsyncHttpTransport` and `FileQueueStore`, and live HTTP conformance verification.
- `ts-js-bridge`: Add edge-safe `bindings/js/git_github/` (`format: "esm"`, zero `node:*` imports) alongside existing `bindings/js/` foreign libraries, and extend `bindings/js/git/` with `git_journal_github`.
- `ts-storage-adapters`: Add `@moonrockz/eventing-git/github` browser/Edge-safe subpath export and `GitJournal.github` on `@moonrockz/eventing-git`.

## Impact

- `pkgs/eventing/` remains untouched with zero external dependencies across all four targets.
- Existing `CliGitBackend`, `Journal(directory, branch)`, `Journal::with_backend`, and `@moonrockz/eventing-git` CLI APIs remain 100% backwards-compatible.
- Enables zero-CLI GitHub-backed event journals on `native`, `wasm`, Node.js, Bun, Deno, and Cloudflare Workers, and leaves Journey 3 needing only `IndexedDbQueueStore` + browser glue over the same `GitHubRemoteStore`.
