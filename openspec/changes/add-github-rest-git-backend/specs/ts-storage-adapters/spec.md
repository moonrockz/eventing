# Spec Delta

## MODIFIED Requirements

### Requirement: Git journal TypeScript adapter package for Node.js
The `@moonrockz/eventing-git` package SHALL be a pure ESM package (`engines.node >= 22.12.0`, `"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`, `./github`, `./github/bridge`) exposing typed smart constructors, `GitJournal.open`, `GitJournal.github`, `GitJournal.inMemory`, journal operations, and copy-on-read binary `Result` values. Its `./github` subpath export SHALL contain zero `node:*` imports and run over Web `fetch`.

#### Scenario: TypeScript Git journal publishes and reconciles on an orphan branch across two clones
- **WHEN** a Node.js caller opens two `GitJournal` instances on separate clones of a bare temporary repository targeting `Branch("__mission-control__")`, appends binary batches, and reconciles concurrent writes with `sync`
- **THEN** both clones converge on the verified revision, `preview` and `scan` with encoded cursors match MoonBit acceptance behavior, and the product checkout `HEAD`, index, and working files stay unchanged

#### Scenario: Invalid branch names and replay callback failures return typed Result errors
- **WHEN** a caller constructs `Branch("__")` or `Branch("-flag")` or passes a throwing or rejecting async `replay` callback to `sync`
- **THEN** `Branch` returns `{ err: { invalidBranch: { value } } }` and `sync` resolves to a typed `{ err }` result without unhandled rejections while leaving pending proposals intact

#### Scenario: Zero-CLI TypeScript GitHub journal syncs over HTTP with in-memory and FileQueueStore queues
- **WHEN** a TypeScript caller imports `@moonrockz/eventing-git/github` (or `GitJournal.github` with `queueDir`) and synchronizes two journals against a local HTTP GitHub Git Data API server targeting `Branch("__mission-control__")`
- **THEN** both journals publish, reconcile concurrent writes, recover durable pending batches across `FileQueueStore` reopen, redact tokens in errors, and pass forbidden-Node-imports validation on the `./github` bundle without requiring a `git` binary
