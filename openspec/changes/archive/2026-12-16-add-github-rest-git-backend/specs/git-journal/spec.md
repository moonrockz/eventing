# Spec Delta

## ADDED Requirements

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
