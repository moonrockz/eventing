# Proposal: Browser IndexedDB Git Journal, wasm-gc Host Adapters, and `@moonrockz/eventing-git/browser` (Journey 3)

## Why

Browser web applications and `wasm-gc` browser hosts need an offline-first Git journal that survives page reloads, coordinates across open browser tabs, and synchronizes to GitHub over standard Web `fetch` without requiring a Node.js runtime or a local `git` binary. Journey 2 delivered the four-target `GitHubRemoteStore`, `MemoryQueueStore`, and Edge `@moonrockz/eventing-git/github` subpath, but browser apps still lack durable client-side pending queue storage, offline verified-object caching in IndexedDB, cross-tab change notifications, and callback-driven `wasm-gc` host adapters.

## What Changes

1. **Four-target browser queue core and `wasm-gc` host adapters (`pkgs/eventing-git/browser_core`):**
   - Add immutable, smart-constructor domain types (`BrowserDbName`, `BrowserChannelName`, `BrowserStoreError`, `BrowserJournalConfig`, `QueueNotification`) with zero `moonbitlang/async` dependency across `wasm`, `wasm-gc`, `js`, and `native`.
   - Define the open async `BrowserQueueDb` port trait and ship `InMemoryBrowserQueueDb`, `BrowserQueueStore` (implementing `LocalQueueStore` with single-transaction CAS tokens and post-commit notification hooks), and `BrowserCachedRemoteStore` (wrapping any `GitRemoteStore` to persist verified immutable commits and blobs for offline reads and appends across reloads).
   - Provide four-target callback-driven `wasm-gc`-compatible host adapters (`CallbackHttpTransport`, `CallbackBrowserQueueDb`) over MoonBit's native `%async.suspend` primitive so `wasm-gc` browser hosts can drive `GitHubRemoteStore`, `BrowserQueueStore`, and `BrowserCachedRemoteStore` directly from JS host callbacks without `moonbitlang/async`.
2. **Web Platform IndexedDB and `BroadcastChannel` browser runtime (`pkgs/eventing-git/browser`, `js` only, zero `node:*` imports):**
   - Implement `BrowserIdbEnv` (`global()`, `unavailable()`, and custom `{ indexedDB, IDBKeyRange }` injection for `fake-indexeddb` testing without Node.js imports).
   - Implement `IndexedDbQueueDb` over Web Platform IndexedDB with a dedicated schema (`meta`, `queues`, `commits`, `blobs`, schema format version `1`), rejecting unsupported newer schema versions cleanly and executing atomic single-transaction compare-and-swap on `queues`.
   - Implement `BrowserBroadcastNotifier` over `BroadcastChannel` for cross-tab `QueueNotification` delivery and `BrowserGitJournal` composing `IndexedDbQueueDb`, `BrowserQueueStore`, `BrowserCachedRemoteStore`, `GitHubRemoteStore`, and `AsyncHttpTransport`.
3. **Browser JS bridge and `@moonrockz/eventing-git/browser` TypeScript subpath:**
   - Add `bindings/js/git_browser` (`js` ESM `foreign_library`, zero `node:*` imports) exposing `BrowserGitJournal`, `BrowserPublication`, `BrowserDbName`, `BrowserChannelName`, `BrowserIdbEnv`, `subscribe`, `close`, and `isClosed` over versioned `BridgeReply` envelopes (`wireVersion: 1`).
   - Add `@moonrockz/eventing-git/browser` and `@moonrockz/eventing-git/browser/bridge` subpath exports to `sdks/ts/packages/eventing-git`, verify zero forbidden Node.js tokens in `scripts/ts.mbtx lint`, and verify real two-tab Chromium Playwright E2E persistence, offline reload recovery, `BroadcastChannel` sync, and GitHub REST publication in `sdks/ts/tests/git-browser.test.ts`.
4. **Domain vocabulary, knowledge bundle, and documentation:**
   - Extend `.mission-control/dictionary/git-journal.ttl` (under `https://moonrockz.github.io/eventing/dict/git-journal/`), `knowledge/git-journal/*.md`, `pkgs/eventing-git/README.mbt.md`, and `sdks/ts/packages/eventing-git/README.md`, validated with `mission-control kb validate knowledge --strict`.

### Out of Scope

- Journey 4: Pure MoonBit `.git/` loose/packfile object database (ODB) and vendor-neutral Git Smart HTTP (`git-upload-pack` / `git-receive-pack`).
- Browser OAuth flows, GitHub App token exchange servers, or credential-vault UIs (callers supply validated `GitHubToken` values).
- Service Worker Background Sync registration or application-specific conflict-resolution UIs.
- Adding a dependency from `moonrockz/eventing-git` onto `moonrockz/eventing-indexeddb`.

## Capabilities

### New Capabilities

(None; this change extends existing `git-journal`, `ts-js-bridge`, and `ts-storage-adapters` capabilities.)

### Modified Capabilities

- `git-journal`: Add requirements for the four-target `browser_core` queue/cache/callback-adapter layer (`wasm-gc` host support) and the `js`-only Web Platform `IndexedDbQueueDb` + `BroadcastChannel` `BrowserGitJournal` runtime.
- `ts-js-bridge`: Add the seventh `js` `foreign_library` package (`bindings/js/git_browser/`) emitting browser-safe ESM with zero `node:*` imports and guarded subscription/replay callbacks.
- `ts-storage-adapters`: Extend `@moonrockz/eventing-git` with zero-Node-import `./browser` and `./browser/bridge` subpath exports and real two-tab Chromium Playwright verification.

## Tracking

- OpenSpec change: `openspec/changes/add-browser-indexeddb-git-journal/`
- Beads epic and child story issues will be created after proposal and design approval and recorded in `tasks.md`.

## Impact

- **Affected modules and workspaces:**
  - `pkgs/eventing-git` (`moonrockz/eventing-git`): adds `browser_core/` (4 targets, zero `moonbitlang/async`) and `browser/` (`js` only, zero `node:*`). Keeps `pkgs/eventing-git/moon.mod` dependencies unchanged (`moonrockz/eventing` + `moonbitlang/async` only).
  - `bindings/js` (`moonrockz/eventing-js-bridge`): adds `git_browser/` (`js` ESM `foreign_library`) and extends `git_wire/` with browser config and notification codecs.
  - `sdks/ts` (`@moonrockz/eventing-git`): adds `./browser` and `./browser/bridge` exports, `sdks/ts/tests/git-browser.test.ts` (real Chromium Playwright + `fake-indexeddb`), and updates `scripts/ts.mbtx` (`build`, `lint`, `test`, `pack`).
  - `tests` (`moonrockz/eventing-tests`): adds four-target conformance tests for `BrowserQueueStore` + `BrowserCachedRemoteStore` + `CallbackBrowserQueueDb` / `CallbackHttpTransport` in `tests/git-journal-conformance/` and wire laws in `tests/ts-bridge-laws/`.
  - `.mission-control/dictionary/git-journal.ttl` and `knowledge/git-journal/`: extended with Journey 3 SKOS concepts and concept notes.
- **Core purity preserved:** `pkgs/eventing/` (`moonrockz/eventing`) is untouched and preserves zero external dependencies across `wasm`, `wasm-gc`, `js`, and `native`.
