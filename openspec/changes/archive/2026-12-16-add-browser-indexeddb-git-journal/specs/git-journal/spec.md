## ADDED Requirements

### Requirement: Four-target browser queue core, object cache, and wasm-gc callback host adapters
WHEN a caller imports `moonrockz/eventing-git/browser_core` on `wasm`, `wasm-gc`, `js`, or `native`, the package SHALL provide validated browser config and notification types, the open `BrowserQueueDb` trait, `InMemoryBrowserQueueDb`, `BrowserQueueStore`, `BrowserCachedRemoteStore`, and `%async.suspend` callback adapters (`CallbackBrowserQueueDb`, `CallbackHttpTransport`) with zero `moonbitlang/async` dependency.

#### Scenario: BrowserQueueStore and BrowserCachedRemoteStore pass shared conformance on all four targets
- **WHEN** `tests/git-journal-conformance` runs against `BrowserQueueStore` and `BrowserCachedRemoteStore` backed by `InMemoryBrowserQueueDb`, `GitHubRemoteStore`, and `FakeGitHubServer` across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** local CAS contention, concurrent root creation, lease-protected push retry, lineage checks, leading-underscore orphan branches (`__mission-control__`), archive verification, and offline `published()`, `pending()`, `preview()`, and `append()` after first sync pass identically on all four targets

#### Scenario: wasm-gc callback host adapters drive GitHubRemoteStore and BrowserQueueStore without moonbitlang/async
- **WHEN** a caller on `wasm`, `wasm-gc`, `js`, or `native` wires host callbacks into `CallbackBrowserQueueDb` and `CallbackHttpTransport` and runs `Journal` append and sync operations
- **THEN** the callback adapters resume suspended MoonBit `async` continuations cleanly, propagate typed `GitError` failures without throwing uncaught exceptions, and converge on the verified remote revision

#### Scenario: Browser database and channel smart constructors enforce bounds and redact tokens
- **WHEN** a caller constructs `BrowserDbName` or `BrowserChannelName` with empty, whitespace-only, control-character, or >128-character values, or formats `BrowserJournalConfig` with `Debug`
- **THEN** invalid names fail with typed `BrowserStoreError` values and `Debug` formatting never reveals the embedded `GitHubToken` text

### Requirement: Browser IndexedDB queue store, offline cache, and BroadcastChannel coordination
WHEN a browser caller imports `moonrockz/eventing-git/browser` on `js`, the package SHALL provide `BrowserIdbEnv`, `IndexedDbQueueDb`, and `BrowserGitJournal` with zero `node:*` imports. It SHALL persist queues and cached objects in IndexedDB format `1`, reject newer schema versions, perform atomic single-transaction queue CAS, and emit optional `BroadcastChannel` notifications on committed writes.

#### Scenario: BrowserGitJournal persists offline queues and verified objects across reopen without network access
- **WHEN** a `BrowserGitJournal` appends and syncs against a GitHub Git Data REST endpoint, closes, and reopens on the same IndexedDB database while the remote server is unreachable (`503` or offline)
- **THEN** `published()`, `pending()`, `preview()`, and `append()` all succeed offline from IndexedDB and converge when connectivity returns

#### Scenario: Unavailable IndexedDB environment or unsupported newer schema version fails cleanly
- **WHEN** `BrowserGitJournal::open` runs with `BrowserIdbEnv::unavailable()` or opens a database whose `meta` format version exceeds `1`
- **THEN** opening fails with a typed `BrowserStoreError::Unavailable` or `BrowserStoreError::UnsupportedSchemaVersion` without modifying the database

#### Scenario: Two open browser handles coordinate via IndexedDB CAS and BroadcastChannel
- **WHEN** two `BrowserGitJournal` instances open the same IndexedDB database and `BroadcastChannelName` and handle A appends or syncs a batch
- **THEN** handle A's single-transaction CAS succeeds cleanly, handle B receives a typed `QueueNotification` matching the database and branch, and malformed foreign `BroadcastChannel` payloads are silently ignored
