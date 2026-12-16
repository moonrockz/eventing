## MODIFIED Requirements

### Requirement: Git journal TypeScript adapter package for Node.js
`@moonrockz/eventing-git` SHALL be a pure ESM package (`"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`, `./github`, `./github/bridge`, `./browser`, `./browser/bridge`) exposing `GitJournal.open`, `GitJournal.github`, `GitJournal.inMemory`, typed smart constructors, and copy-on-read `Result` values. Its `./github` and `./browser` subpaths SHALL contain zero `node:*` imports and use Web `fetch`.

#### Scenario: TypeScript Git journal publishes and reconciles on an orphan branch across two clones
- **WHEN** a Node.js caller opens two `GitJournal` instances on separate clones of a bare temporary repository targeting `Branch("__mission-control__")`, appends binary batches, and reconciles concurrent writes with `sync`
- **THEN** both clones converge on the verified revision, `preview` and `scan` with encoded cursors match MoonBit acceptance behavior, and the product checkout `HEAD`, index, and working files stay unchanged

#### Scenario: Invalid branch names and replay callback failures return typed Result errors
- **WHEN** a caller constructs `Branch("__")` or `Branch("-flag")` or passes a throwing or rejecting async `replay` callback to `sync`
- **THEN** `Branch` returns `{ err: { invalidBranch: { value } } }` and `sync` resolves to a typed `{ err }` result without unhandled rejections while leaving pending proposals intact

#### Scenario: Zero-CLI TypeScript GitHub journal syncs over HTTP with in-memory and FileQueueStore queues
- **WHEN** a TypeScript caller imports `@moonrockz/eventing-git/github` (or `GitJournal.github` with `queueDir`) and synchronizes two journals against a local HTTP GitHub Git Data API server targeting `Branch("__mission-control__")`
- **THEN** both journals publish, reconcile concurrent writes, recover durable pending batches across `FileQueueStore` reopen, redact tokens in errors, and pass forbidden-Node-imports validation on the `./github` bundle without requiring a `git` binary

## ADDED Requirements

### Requirement: Browser IndexedDB Git journal TypeScript subpath
`@moonrockz/eventing-git/browser` SHALL be a pure ESM, zero-Node-import subpath exposing `BrowserDbName`, `BrowserChannelName`, `BrowserIdbEnv`, `QueueNotification`, `BrowserGitJournal`, `BrowserPublication`, and portable Git/GitHub smart constructors. `scripts/ts.mbtx` SHALL enforce zero forbidden Node.js tokens on `dist/browser/**`, verify clean tarball consumption, and run two-tab Chromium Playwright verification.

#### Scenario: Two Chromium tabs persist offline batches, sync over fetch, and survive offline reload
- **WHEN** two browser tabs in Chromium Playwright load `@moonrockz/eventing` and `@moonrockz/eventing-git/browser` against a local CORS-enabled GitHub Git Data API server and Tab A appends offline, reloads, syncs, and then reloads while the server is offline
- **THEN** Tab A's pending batch survives reload, Tab B receives `BroadcastChannel` notifications and observes the synced revision, and after the server stops a fresh tab serves `published()`, `pending()`, `preview()`, and `append()` offline from IndexedDB without errors
