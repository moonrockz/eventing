# Tasks

## 1. Four-target `MemoryQueueStore`, `HttpTransport` port, `GitHubRemoteStore`, and conformance

Bead: eventing-mh7.1

- [x] 1.1 Add four-target `MemoryQueueStore` (implementing `LocalQueueStore` with monotonic `QueueToken` CAS and `share()`) in `pkgs/eventing-git/core` with unit tests on `wasm`, `wasm-gc`, `js`, and `native`. Verify `moon check pkgs/eventing-git/core --deny-warn --target all` and update `pkgs/eventing-git/core/pkg.generated.mbti`.
- [x] 1.2 Add four-target `pkgs/eventing-git/github` (`moonrockz/eventing-git/github`, zero `moonbitlang/async` dependency) defining `GitHubOwner`, `GitHubRepo`, `GitHubToken` (with redacted `Debug`), `GitHubApiBase`, `GitHubConfig`, `GitHubError`, `HttpMethod`, `HttpRequest`, `HttpResponse`, open async `HttpTransport`, and `GitHubRemoteStore` implementing `@core.GitRemoteStore` (base64 blob decoding, binary tree sizing, merge/symlink/subtree/size guards, `/compare` ancestry, flat `POST /git/trees` + `POST /git/commits`, atomic `POST /git/refs` & `PATCH /git/refs/heads/{branch}` with `force: false`). Verify boundary tests and `pkg.generated.mbti` across all four targets.
- [x] 1.3 Add a deterministic four-target `FakeGitHubServer` (implementing `HttpTransport`) in `tests/git-journal-conformance/` and run `run_all_conformance_checks` plus GitHub-specific fault/security tests (empty repo `409`, `401`/`403`/`500` transport errors without leaking tokens, `422` concurrent root/ref races, truncated trees, symlinks/subtrees, merge commits, oversized blobs) on `wasm`, `wasm-gc`, `js`, and `native`.

## 2. Server/Edge `AsyncHttpTransport` and zero-CLI `FileQueueStore` (`+native+wasm+js`)

Bead: eventing-mh7.2

- [x] 2.1 Add `pkgs/eventing-git/github_http` (`supported_targets = "+native+wasm+js"`, importing `moonbitlang/async/http` with zero `node:*` imports) implementing `AsyncHttpTransport` and `github_journal(branch~, config~, queue?)`, verifying clean compilation on `native`, `wasm`, and `js` and updating `pkg.generated.mbti`.
- [x] 2.2 Add `QueueDir` and `FileQueueStore` (`pkgs/eventing-git`, `supported_targets = "+native+wasm+js"`, `moonbitlang/async/fs` on `native`/`wasm` and `node:fs/promises` on `js`) with atomic temp-file + rename persistence, lockfile-guarded CAS, and reopen durability, plus `Journal::github(branch~, config~, queue_dir?)`.
- [x] 2.3 Add live local HTTP server acceptance & conformance tests (`tests/git-journal-acceptance` or `tests/git-journal-github-acceptance`, `supported_targets = "+native+wasm+js"`) running `GitHubRemoteStore` + `AsyncHttpTransport` + `FileQueueStore` against a real local HTTP server (`@http.Server` on `native`/`wasm`, `node:http` on `js`) with zero `git` CLI invocations.

## 3. Edge-safe `bindings/js/git_github`, `@moonrockz/eventing-git/github`, and `GitJournal.github`

Bead: eventing-mh7.3

- [x] 3.1 Add GitHub config/error wire codecs to `bindings/js/git_wire/` (with golden tests in `tests/ts-bridge-laws/` on all four targets) and add `js`-only ESM `bindings/js/git_github/` (`format: "esm"`, zero `node:*` imports) plus `git_journal_github` in `bindings/js/git/`.
- [x] 3.2 Add `@moonrockz/eventing-git/github` and `./github/bridge` exports (zero `node:*` imports, verified by `scripts/ts.mbtx` forbidden-Node-imports check) and `GitJournal.github({ branch, github, queueDir? })` to `sdks/ts/packages/eventing-git/`, plus `sdks/ts/tests/git.test.ts` acceptance tests against a real local Node `http.createServer` GitHub Git Data API mock (covering both in-memory Edge subpath and durable `FileQueueStore` reopen).
- [x] 3.3 Update `scripts/ts.mbtx` (staging `git_github` bundle + forbidden-Node-imports check for `packages/eventing-git/dist/github/**`), verify `mise run build:ts && mise run lint:ts && mise run test:ts && mise run pack:ts` and `mise run test:scripts`.

## 4. SKOS data dictionary, OKF knowledge bundle, and docs

Bead: eventing-mh7.4

- [x] 4.1 Add Journey 2 SKOS concepts (`MemoryQueueStore`, `FileQueueStore`, `QueueDir`, `HttpTransport`, `AsyncHttpTransport`, `GitHubRemoteStore`, `GitHubConfig`, `GitHubOwner`, `GitHubRepo`, `GitHubToken`, `GitHubApiBase`, `GitHubError`) to `.mission-control/dictionary/git-journal.ttl` under `https://moonrockz.github.io/eventing/dict/git-journal/` and format canonically.
- [x] 4.2 Update `knowledge/git-journal/{domain-vocabulary,backend-ports,roadmap-journeys}.md`, `pkgs/eventing-git/README.mbt.md`, `tests/README.md`, and `.agents/skills/test-director/references/test-catalog-and-commands.md`. Verify `mission-control kb validate knowledge --strict`, `mission-control dictionary audit knowledge`, and `mise run check` pass with zero findings.

## Workflow follow-up

- Run `mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, `mise run pack:ts`, `mission-control kb validate knowledge --strict`, and `mission-control dictionary audit knowledge` in `Strict` mode before opening the PR.
- Complete read-only code review (`.agents/skills/code-review/SKILL.md`), archive this change on the PR landing the last task group, close Beads (`eventing-mh7` and `eventing-mh7.1`–`eventing-mh7.4`) with the PR number and merge SHA, and sync with `bd dolt push`.
