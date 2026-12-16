# git-journal Specification

## Purpose

Exchange named streams of event batches through a dedicated Git branch. A writer can record work offline and learn which batches have reached the shared branch.

## Requirements

### Requirement: Local acceptance
WHEN a writer supplies a stream, its expected version and a nonempty batch with stable identities, the journal SHALL accept the complete batch once at the expected version or return a typed failure without a partial append.

#### Scenario: Two queued batches
- **WHEN** a writer appends two events at version 4 while offline
- **THEN** the local tail is 6, both events are pending publication and a different batch expecting 4 fails

#### Scenario: Interrupted write
- **WHEN** a writer stops before it commits the batch
- **THEN** a reader observes the previous complete prefix

### Requirement: Identity across retries
WHEN a batch identity repeats, the journal SHALL match its original stream, expected base, ordered event identities and content before returning the existing receipt.

#### Scenario: Lost response
- **WHEN** a client retries a published batch after losing its response
- **THEN** it observes the published receipt and no new events

#### Scenario: Changed content
- **WHEN** a retry changes one payload or a new batch reuses an event identity
- **THEN** the journal reports an identity conflict and preserves the original

### Requirement: Isolated synchronization
WHEN a caller requests synchronization, the adapter SHALL use only the configured journal branch for publication, validate the entire candidate tree and preserve the working branch, index and files.

#### Scenario: Fresh clone
- **WHEN** a clone with staged source changes adopts an existing journal
- **THEN** the staged files and source HEAD stay unchanged and the journal reads the remote streams

#### Scenario: Unsafe or unknown format
- **WHEN** a fetched tree contains a link, invalid stream path, unknown format or broken batch
- **THEN** synchronization fails before adoption and the last verified view stays readable

### Requirement: Concurrent publication
WHEN the remote tip changes during publication, the adapter SHALL preserve pending work, fetch the new tip and reconcile against its verified history before another bounded publication attempt.

#### Scenario: Independent writes
- **WHEN** two clones publish separate streams while another local append arrives
- **THEN** a subsequent sync includes each batch once and retains any unacknowledged local batch

#### Scenario: Storage limit
- **WHEN** a local batch would exceed a known journal size limit
- **THEN** the writer receives a size error and the queue stays unchanged

#### Scenario: Concurrent storage growth
- **WHEN** a remote append prevents an approved local replay from fitting its stream
- **THEN** the adapter retains that proposal as a capacity conflict and publishes other eligible streams that fit

#### Scenario: Divergent decisions
- **WHEN** two clones close the same open stream with incompatible outcomes
- **THEN** the published prefix stays intact, the pending close remains recoverable and the caller receives a conflict

#### Scenario: Compatible additions
- **WHEN** the caller explicitly permits a compatible pending batch after validating it against the new prefix
- **THEN** the new version follows the published tail and all previously published versions and event identities stay fixed

### Requirement: Read progress
WHEN a reader resumes a journal scan, the journal SHALL identify the verified revision and per-stream prefixes and require a rebuild or report divergence when a prefix is incompatible.

#### Scenario: Same length, different contents
- **WHEN** a reader presents a cursor for another prefix of the same length
- **THEN** the reader receives a divergence result and cannot silently skip the replacement events

#### Scenario: Separate clocks
- **WHEN** two streams each have version 1
- **THEN** both appear in enumeration without a shared global event position

### Requirement: Portable journal branch names
WHEN a caller constructs a `Branch` name for `moonrockz/eventing-git`, the constructor SHALL accept only names of 1 to 128 ASCII letters, digits, hyphens and underscores that start with an ASCII letter or underscore and include at least one ASCII letter or digit, and SHALL raise `GitError::InvalidBranch` for all other inputs.

#### Scenario: Leading-underscore orphan branch name
- **WHEN** a caller constructs `Branch("__mission-control__")`, `Branch("_meta")`, `Branch("__events__")`, or `Branch("_0")`
- **THEN** the constructor succeeds and the journal can publish and synchronize batches on that isolated orphan branch without modifying the product checkout

#### Scenario: Degenerate underscore-only or punctuation-only branch name
- **WHEN** a caller supplies `_`, `__`, `___`, `_-`, or `_--_` to `Branch`
- **THEN** the constructor rejects the name with `GitError::InvalidBranch`

#### Scenario: Unsafe, empty, or out-of-bounds branch name
- **WHEN** a caller supplies an empty string, a name starting with `-` or a digit, a name containing `/`, `.`, spaces, or non-ASCII characters, or a name longer than 128 characters
- **THEN** the constructor rejects the name with `GitError::InvalidBranch`


### Requirement: Portable four-target GitBackend seam and Journal engine
WHEN a caller imports `moonrockz/eventing-git/core` on `wasm`, `wasm-gc`, `js`, or `native`, the package SHALL provide the immutable `Oid`, `Branch`, `Attempts`, `LocalRef`, `TreeEntry`, `GitError`, `Revision`, `Publication`, `Push`, `Outcome`, `Receipt`, and `SyncResult` domain types, the open `LocalQueueStore`, `GitRemoteStore`, and `GitBackend` async port traits, the portable `Journal` engine, and `InMemoryGitBackend` with zero `moonbitlang/async` dependency.

#### Scenario: Portable Journal runs offline append, reconciliation, and archives on all four targets
- **WHEN** two portable `Journal` instances share an `InMemoryGitBackend` across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** both instances execute append, lost-acknowledgment recovery, concurrent conflict reconciliation, replay approval, capacity enforcement, lineage checks, and archive verification identically on all four targets

#### Scenario: Backend domain types reject invalid OIDs, local refs, and tree entries at construction
- **WHEN** a caller constructs `Oid` with non-hex or wrong-length text, or constructs `TreeEntry` with a non-`100644` mode, invalid path, or out-of-bounds byte size
- **THEN** the smart constructor rejects the invalid input with a typed `GitError` without reaching the `Journal` engine

### Requirement: Server Git CLI backend on native, wasm, and Node.js
WHEN a server caller constructs `Journal::Journal(directory, branch)` on `native`, `wasm`, or `js`, the adapter SHALL bind `CliGitBackend` using `moonbitlang/async/process` on `native` and `wasm` and `node:child_process` on `js`, preserving scrubbed `GIT_*` environment variables, disabled hooks and signing, and zero working-tree or index mutations.

#### Scenario: Two-clone acceptance suite passes identically on native, wasm, and js
- **WHEN** `tests/git-journal-acceptance` runs against temporary bare Git repositories on `native`, `wasm`, and `js`
- **THEN** publication, lost-acknowledgment recovery, leading-underscore orphan branches (`__mission-control__`), concurrent contention, invalid tree rejection, and archive verification pass on all three server targets

#### Scenario: Custom backend injection works without a Git binary on PATH
- **WHEN** a caller constructs `Journal::with_backend(branch, backend)` with an `InMemoryGitBackend` or custom `GitBackend`
- **THEN** `Journal` performs all local queue, verification, and sync operations through the injected backend without spawning `git`

### Requirement: Shared GitBackend conformance suite
WHEN a `GitBackend` implementation is added or modified, the implementation SHALL pass the shared `tests/git-journal-conformance` contract covering local queue CAS contention, linear parent ancestry, tree/blob byte limits, concurrent remote root creation, lease-protected push conflict, and history replacement detection.

#### Scenario: InMemoryGitBackend and CliGitBackend pass the shared conformance contract
- **WHEN** `mise run test` executes `tests/git-journal-conformance` on `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** `InMemoryGitBackend` passes every conformance case on all four targets and `CliGitBackend` passes the identical suite on `native`, `wasm`, and `js`

### Requirement: Mission Control data dictionary and linked knowledge bundle
The repository SHALL define the `eventing-git` domain vocabulary as SKOS concepts in `.mission-control/dictionary/git-journal.ttl` and publish a linked OKF v0.3 knowledge bundle under `knowledge/` (`knowledge/index.md` and `knowledge/git-journal/*.md`) that validates with zero findings under `mission-control kb validate --strict`.

#### Scenario: Knowledge bundle links and glossary terms validate cleanly
- **WHEN** `mission-control kb validate knowledge --strict` runs against the repository
- **THEN** every linked concept document resolves without broken links or warnings and every public `eventing-git` domain type has a matching SKOS concept in `.mission-control/dictionary/git-journal.ttl`


### Requirement: Four-target MemoryQueueStore and pure GitHub REST GitRemoteStore
WHEN a caller imports `moonrockz/eventing-git/core` and `moonrockz/eventing-git/github` on `wasm`, `wasm-gc`, `js`, or `native`, the packages SHALL provide `MemoryQueueStore`, validated GitHub configuration types (`GitHubOwner`, `GitHubRepo`, `GitHubToken`, `GitHubApiBase`, `GitHubConfig`, `GitHubError`), the open async `HttpTransport` trait, and `GitHubRemoteStore` with zero `moonbitlang/async` dependency.

#### Scenario: GitHubRemoteStore passes the shared conformance suite on all four targets
- **WHEN** `tests/git-journal-conformance` executes against `GitHubRemoteStore` paired with `MemoryQueueStore` and an in-memory `FakeGitHubServer` across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** offline queueing, concurrent root creation (`POST /git/refs` `422` retry), lease-protected fast-forward advance (`PATCH /git/refs/heads/{branch}` with `force: false`), lineage checks (`/compare/{older}...{newer}`), leading-underscore orphan branches (`__mission-control__`), merge-commit and symlink/subtree rejection, blob/tree byte caps, and archive verification pass identically on all four targets

#### Scenario: GitHub configuration smart constructors validate bounds and redact tokens
- **WHEN** a caller constructs `GitHubOwner`, `GitHubRepo`, `GitHubToken`, or `GitHubApiBase` with invalid characters, empty values, embedded URL credentials, or unencrypted non-localhost HTTP URLs, or inspects `Debug` output or HTTP error values
- **THEN** the smart constructors reject invalid inputs with typed `GitHubError` values and neither `Debug` formatting nor `GitError` values ever reveal the token text

### Requirement: Server and Edge AsyncHttpTransport and zero-CLI FileQueueStore
WHEN a server or edge caller on `native`, `wasm`, or `js` imports `moonrockz/eventing-git/github_http` or `moonrockz/eventing-git`, `AsyncHttpTransport` SHALL execute HTTPS/HTTP requests over `moonbitlang/async/http` with zero `node:*` imports on `js`, and `FileQueueStore` SHALL persist and compare-and-swap clone-local pending queues under a validated `QueueDir` without invoking `git` or requiring a `.git/` directory.

#### Scenario: Zero-CLI GitHub journal syncs over live HTTP on native, wasm, and js
- **WHEN** two `Journal` instances backed by `GitHubRemoteStore` + `AsyncHttpTransport` and `FileQueueStore` or `MemoryQueueStore` synchronize against a local HTTP GitHub Git Data API server on `native`, `wasm`, and `js`
- **THEN** both instances converge across concurrent appends, retries, conflicts, replay approval, and `FileQueueStore` reopen without spawning `git`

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
