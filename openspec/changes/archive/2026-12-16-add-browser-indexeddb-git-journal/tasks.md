# Tasks

## 1. Four-target browser queue core, object cache, and wasm-gc callback host adapters

Bead: eventing-nx6.1 (epic: eventing-nx6)

- [x] 1.1 Create `pkgs/eventing-git/browser_core/` (`wasm`, `wasm-gc`, `js`, `native`, zero `moonbitlang/async`) with validated domain types (`BrowserDbName`, `BrowserChannelName`, `BrowserStoreError`, `BrowserJournalConfig`, `QueueNotification`) and verify `moon check --deny-warn --target all` and unit boundary/redaction tests pass.
- [x] 1.2 Implement `BrowserQueueDb`, `InMemoryBrowserQueueDb`, `BrowserQueueStore` (CAS token + post-commit notification hook), and `BrowserCachedRemoteStore` (verified commit/blob cache with limit re-checks) and verify `tests/git-journal-conformance` passes all shared `GitJournalHarness` checks plus offline-after-sync tests across `wasm`, `wasm-gc`, `js`, and `native`.
- [x] 1.3 Implement `%async.suspend`-based `CallbackBrowserQueueDb` and `CallbackHttpTransport` host adapters in `pkgs/eventing-git/browser_core/` and verify four-target callback-driven `Journal` append/sync/error tests pass on `wasm`, `wasm-gc`, `js`, and `native`.
- [x] 1.4 Commit `pkgs/eventing-git/browser_core/pkg.generated.mbti` and verify `mise run lint` passes with zero drift.

## 2. Web Platform IndexedDB queue store, BroadcastChannel notifier, and BrowserGitJournal

Bead: eventing-nx6.2 (epic: eventing-nx6)

- [x] 2.1 Create `pkgs/eventing-git/browser/` (`supported_targets = "js"`, zero `node:*` imports) implementing `BrowserIdbEnv`, `IndexedDbQueueDb` (4-store schema `meta`/`queues`/`commits`/`blobs`, format `1` check, single-transaction `readwrite` CAS, `onversionchange`/`onclose` lifecycle handling), and `BrowserBroadcastNotifier`.
- [x] 2.2 Implement `BrowserGitJournal` composing `IndexedDbQueueDb`, `BrowserQueueStore`, `BrowserCachedRemoteStore`, `GitHubRemoteStore`, and `AsyncHttpTransport` with `open`, `published`, `pending`, `preview`, `append`, `prepare`, `sync`, `subscribe`, `close`, and `is_closed`.
- [x] 2.3 Add `js` tests in `tests/git-journal-acceptance/browser_idb_js_test.mbt` (using `fake-indexeddb` via `EVENTING_FAKE_IDB` and a local HTTP GitHub server, keeping `pkgs/eventing-git/browser/` free of Node.js test imports) verifying full `GitJournalHarness` conformance, reopen persistence, offline `published()`/`pending()`/`preview()`/`append()` after first sync, `Unavailable` env, newer schema rejection, and `BroadcastChannel` notifications; verify `mise run test -- js` and `mise run lint` pass (`pkgs/eventing-git/browser/` is `js`-only inside a `native`-preferred module so `moon info` omits a `.mbti` file for it).

## 3. Browser JS bridge, `@moonrockz/eventing-git/browser` subpath, and real Chromium Playwright E2E

Bead: eventing-nx6.3 (epic: eventing-nx6)

- [x] 3.1 Extend `bindings/js/git_wire/` with browser config, notification, and `BrowserStoreError` wire codecs + golden vectors (and `tests/ts-bridge-laws` round-trip tests) and create `bindings/js/git_browser/` (`js` ESM `foreign_library`, zero `node:*` imports, guarded `replay` and `subscribe` trampolines); verify `moon check --deny-warn --target all` and `mise run lint:ts` pass.
- [x] 3.2 Add `@moonrockz/eventing-git/browser` and `@moonrockz/eventing-git/browser/bridge` exports in `sdks/ts/packages/eventing-git/` (`package.json`, `src/browser/bridge/`, `src/browser/index.ts`), update `scripts/ts.mbtx` (`build`, `lint` forbidden-Node-token check on `dist/browser/**`, `test`, `pack` consumer smoke), and verify `mise run build:ts && mise run lint:ts && mise run pack:ts` pass.
- [x] 3.3 Add `sdks/ts/tests/git-browser.test.ts` testing `fake-indexeddb` error/lifecycle boundaries AND real two-tab Chromium Playwright persistence across reload, `BroadcastChannel` cross-tab sync, CORS-enabled local GitHub REST publication over browser `fetch`, and offline reload reads/appends after stopping the server; verify `mise run test:ts` passes.

## 4. SKOS data dictionary, OKF knowledge bundle, documentation, and Strict gate

Bead: eventing-nx6.4 (epic: eventing-nx6)

- [x] 4.1 Extend `.mission-control/dictionary/git-journal.ttl` (under `https://moonrockz.github.io/eventing/dict/git-journal/`) with all Journey 3 public types and ports, update `knowledge/git-journal/*.md`, `pkgs/eventing-git/README.mbt.md`, and `sdks/ts/packages/eventing-git/README.md`, and verify `mission-control kb validate knowledge --strict` exits 0 with zero findings.
- [x] 4.2 Run the full `Strict` verification suite (`mise run format`, `mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, `mise run pack:ts`) and code review checklist before opening the PR.

## Workflow follow-up

- Create Beads epic and child story beads before starting Task Group 1 and record their IDs in `tasks.md`.
- Run read-only `code-review` check against `AGENTS.md`, `CODING_STANDARDS.md`, and this OpenSpec change before pushing.
- Archive the OpenSpec change (`openspec-archive-change`) in the PR landing the final task group, merge after `ci-ok` and Codex review pass, then close Beads with PR number and merge SHA and run `bd dolt pull && bd dolt push`.
