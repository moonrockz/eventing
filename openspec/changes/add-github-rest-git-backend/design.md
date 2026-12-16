# Design: Zero-CLI GitHub REST GitBackend, FileQueueStore, and Edge TS SDK (Journey 2)

## Architecture

Journey 2 keeps the pure four-target `Journal` engine (`pkgs/eventing-git/core`) untouched in its reconciliation semantics and adds two orthogonal runtime layers that plug directly into `LocalQueueStore` and `GitRemoteStore` via `SplitGitBackend`:

```
                 pkgs/eventing-git/core  (4 targets, zero async deps)
                 ├─ Journal, SplitGitBackend, LocalQueueStore, GitRemoteStore
                 ├─ InMemoryGitBackend / InMemoryGitRemote
                 └─ MemoryQueueStore (NEW, 4 targets)
                                   │
           ┌───────────────────────┴───────────────────────┐
           ▼                                               ▼
  pkgs/eventing-git/github                     pkgs/eventing-git (+native+wasm+js)
  (4 targets, zero async deps)                 ├─ CliGitBackend (existing)
  ├─ GitHubOwner, GitHubRepo, GitHubToken      └─ FileQueueStore / QueueDir (NEW)
  ├─ GitHubApiBase, GitHubConfig, GitHubError      (atomic temp+rename JSON, zero git CLI)
  ├─ HttpMethod, HttpRequest, HttpResponse
  ├─ pub(open) trait HttpTransport
  └─ GitHubRemoteStore (impl GitRemoteStore)
           │
           ▼
  pkgs/eventing-git/github_http  (+native+wasm+js, ZERO node:* imports)
  └─ AsyncHttpTransport (moonbitlang/async/http -> TLS sockets on native/wasm, Web fetch on js)
           │
           ├──► bindings/js/git_github  (js-only ESM, ZERO node:* imports)
           │      └─ @moonrockz/eventing-git/github  (Node / Bun / Deno / Workers / Browser)
           └──► bindings/js/git         (js-only ESM, Node.js)
                  └─ @moonrockz/eventing-git  (GitJournal.open + GitJournal.github with optional queueDir)
```

## GitHub Git Data REST API Protocol Mapping

Each `GitRemoteStore` method maps deterministically to GitHub's Git Data REST API (API version `2022-11-28`, `Accept: application/vnd.github+json`, `Authorization: Bearer <token>`):

| `GitRemoteStore` method | HTTP request(s) | Verification & Error Semantics |
| --- | --- | --- |
| `fetch_remote_tip(branch)` | `GET {base}/repos/{owner}/{repo}/git/ref/heads/{branch}` | `200` with `object.type == "commit"` -> `Some(Oid(sha))`; `404` -> `None`; `409` (empty repo) -> `GitError::CommandFailed("fetch_remote_tip", 409)` or `None` (see Decisions); other non-2xx -> `GitError::CommandFailed("fetch_remote_tip", code)`. |
| `read_commit(oid, max_commit_bytes, max_tree_bytes, max_files)` | `GET .../git/commits/{oid}`, then `GET .../git/trees/{tree_sha}` (non-recursive) | Reject commit body exceeding bounded JSON envelope (`LimitExceeded("commit")`); require `parents.length() <= 1` (else `InvalidObject("merge commit")`); reject `truncated == true` (`LimitExceeded("tree")`); reject `tree.length() > max_files` (`InvalidObject("tree entry")`); require every entry `mode == "100644"` and `type == "blob"` with valid `size`; enforce Git binary tree byte size `7 + utf8(path) + 1 + raw_oid_bytes <= max_tree_bytes` (`LimitExceeded("tree")`). |
| `read_blob(oid, max_bytes)` | `GET .../git/blobs/{oid}` | Enforce raw response bound before JSON parse; check `size >= 0 && size <= max_bytes` (`LimitExceeded("blob")`); require `encoding == "base64"`; strip ASCII `\r`/`\n`, base64-decode in pure MoonBit, verify decoded length `== size && <= max_bytes`, strict UTF-8 decode. |
| `is_ancestor(older, newer)` | Fast-path `older == newer -> true`; else `GET .../compare/{older}...{newer}` | `200` with `status == "ahead"` or `"identical"` -> `true`; `200` with `"behind"` or `"diverged"` -> `false`; `404` (no common ancestor / unreachable commit) -> `false`; `401`/`403`/`429`/`5xx` -> `GitError::CommandFailed("is_ancestor", code)` (never misclassified as `HistoryReplaced`). |
| `create_commit(files, parent)` | `POST .../git/trees` (flat tree, no `base_tree`, inline UTF-8 `content` per entry with `mode: "100644"`, `type: "blob"`), then `POST .../git/commits` (`message: "journal update"`, `tree`, `parents: []` or `[parent]`) | Sort paths deterministically; verify `201 Created` and parse returned `Oid`. Single `POST /git/trees` avoids N-blob secondary rate-limit storms. |
| `cas_push(branch, tip, expected)` | `expected == None`: `POST .../git/refs` (`ref: "refs/heads/<branch>"`, `sha: tip`). `expected == Some(_)`: `PATCH .../git/refs/heads/{branch}` (`sha: tip`, `force: false`). | `200`/`201` -> `true`; `422` (ref already exists or non-fast-forward conflict) or `409` -> `false` (triggers `Journal::sync` retry); all other non-2xx -> `GitError::CommandFailed("cas_push", code)`. |

### Why `PATCH /git/refs/heads/{branch}` with `force: false` is Atomic CAS

`Journal::prepare_snapshot` always constructs `tip` as a direct single-parent child of `expected`. When `expected` is `Some(parent_oid)`:
- If no other writer moved the branch, `parent_oid` is the immediate parent of `tip`, so `force: false` fast-forwards atomically to `tip`.
- If another writer advanced the branch to `other_tip != parent_oid`, `other_tip` is a sibling (not an ancestor of `tip`), so GitHub atomically rejects the `PATCH` with `422 Unprocessable Entity` (`cas_push` returns `false`, and `Journal::sync` re-fetches and reconciles).
- If another writer force-pushed a divergent history, that tip is not an ancestor of `tip`, so `force: false` rejects with `422` and `Journal::sync` detects `GitError::HistoryReplaced` on readback.
- When `expected` is `None`, `POST /git/refs` atomically creates the ref only if absent and returns `422` if a concurrent creator already created it.

## Domain Types & Invariants

All domain types use private fields and smart constructors (DMMF — parse, do not validate):

- `GitHubOwner(String) -> GitHubOwner raise GitHubError`: 1..=39 ASCII alphanumerics and `-`; cannot start/end with `-` or contain `--`.
- `GitHubRepo(String) -> GitHubRepo raise GitHubError`: 1..=100 ASCII alphanumerics, `.`, `-`, `_`; cannot be `.` or `..`.
- `GitHubToken(String) -> GitHubToken raise GitHubError`: non-empty, no ASCII control chars or whitespace; custom `Debug` always prints `GitHubToken(<redacted>)` and `as_authorization_header()` is only used at the HTTP header boundary.
- `GitHubApiBase(String) -> GitHubApiBase raise GitHubError`: `https://...` (or `http://127.0.0.1...` / `http://localhost...` for local testing), no trailing slash, no embedded userinfo (`@`), no query (`?`) or fragment (`#`). Default: `https://api.github.com`.
- `GitHubConfig`: immutable struct holding `owner`, `repo`, `token`, `api_base`, `user_agent` (default `"moonrockz-eventing-git"`).
- `QueueDir(String) -> QueueDir raise GitError`: non-empty path without NUL bytes for `FileQueueStore`.

### Security & Secret Redaction

- No `GitError`, `GitHubError`, `BridgeReply`, or `Debug` output may ever include `GitHubToken`, raw `Authorization` headers, or full authenticated URLs.
- HTTP failure messages carry only the operation name (e.g. `"fetch_remote_tip"`, `"cas_push"`) and numeric HTTP status code (or `-1` on transport error).
- `FileQueueStore` writes files with restrictive permissions where supported, uses atomic temp-file + rename in the same directory so a crash never leaves a half-written JSON queue, and enforces optimistic CAS via the observed `QueueToken` (monotonic version counter + SHA-256 content hash checked under an atomic lockfile / exclusive create).

## Decisions

| # | Decision | Type | Choice & Rationale |
| --- | --- | --- | --- |
| D1 | Pure 4-target `pkgs/eventing-git/github` split from `pkgs/eventing-git/github_http` | **Call** | Isolates `moonbitlang/async/http` (`+native+wasm+js`) from pure GitHub REST protocol logic (all 4 targets including `wasm-gc`), allowing 4-target conformance tests with `FakeGitHubServer` and zero duplication in Journey 3 (`wasm-gc` / browser). |
| D2 | Use `POST /git/trees` inline `content` without `base_tree` for commit creation | **Call** | All journal files (`manifest.json`, `s-*.json`, `a-*.json`) are canonical UTF-8 JSON. Inline `content` creates the entire flat root tree in 1 HTTP call instead of N sequential blob uploads, avoiding GitHub secondary rate limits while preserving canonical full-tree replacement. |
| D3 | Separate `bindings/js/git_github` (`@moonrockz/eventing-git/github`) with zero `node:*` imports | **Owner** | Keeps `@moonrockz/eventing-git/github` 100% browser-, Cloudflare Worker-, Deno-, Bun-, and Node-safe (verified by `lint:ts`), while root `@moonrockz/eventing-git` remains Node.js-targeted and exposes both CLI (`GitJournal.open`) and zero-CLI (`GitJournal.github` with optional `queueDir`). |
| D4 | Empty GitHub repository (`409 Conflict`) handling | **Call** | `fetch_remote_tip` treats `404` as `None` (branch absent) and surfaces `409` as `GitError::CommandFailed("fetch_remote_tip", 409)` because GitHub's Git Data API cannot create objects in a zero-commit repository without initializing it via the Contents API; keeping `409` explicit avoids silent failure on `create_commit`. |
| D5 | `FileQueueStore` CAS concurrency strategy | **Call** | Store one canonical JSON envelope `{ "version": N, "published": "...", "pending_json": "..." }` per `LocalRef` hash file (`<sha256>.json`), with a per-ref lockfile (`<sha256>.lock` via exclusive file creation + stale-lock recovery / short retry) guarding the read-check-temp-rename cycle so concurrent local processes on the same `QueueDir` achieve exact CAS parity with `CliGitBackend`. |
| D6 | Base64 decoding and byte-cap checks in `GitHubRemoteStore::read_blob` | **Call** | Enforce both JSON `size <= max_bytes` and raw response byte cap (`max_bytes * 4 / 3 + 65536`) before decoding, strip ASCII `\r`/`\n` inserted by GitHub's base64 serializer, decode with `moonbitlang/core/encoding/base64`, verify exact decoded byte length `== size`, and decode strict UTF-8. |
