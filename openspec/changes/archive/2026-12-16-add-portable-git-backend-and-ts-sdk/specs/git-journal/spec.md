# Spec Delta

## ADDED Requirements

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
