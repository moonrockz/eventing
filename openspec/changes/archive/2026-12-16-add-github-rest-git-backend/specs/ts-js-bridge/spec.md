# Spec Delta

## MODIFIED Requirements

### Requirement: Separate wire and foreign-library packages isolate target and runtime dependencies
`bindings/js/` SHALL split pure wire codecs (`wire/`, `indexeddb_wire/`, `jsonl_wire/`, `git_wire/` on all four targets; `sqlite_wire/` on `+native+js`) from six `js`-only `foreign_library` packages (`core_bridge/`, `indexeddb/`, `jsonl/`, `sqlite/`, `git/`, `git_github/`). `core_bridge/`, `indexeddb/`, and `git_github/` SHALL emit ESM with zero `node:*` imports, `jsonl/` and `git/` SHALL emit ESM for Node.js, and `sqlite/` SHALL emit CJS.

#### Scenario: Core JS bridge bundle executes with zero Node.js or browser globals
- **WHEN** `bindings/js/core_bridge/` compiles with `moon build --target js --release` (`format: "esm"`)
- **THEN** the emitted bundle runs without `node:fs`, `indexedDB`, `BroadcastChannel`, `node:child_process`, or `@sqlite.org/sqlite-wasm` imports and exposes `@eventing.version()` without hardcoding

#### Scenario: Adapter bridges emit target-compatible module formats
- **WHEN** `bindings/js/indexeddb/`, `bindings/js/git_github/`, `bindings/js/jsonl/`, `bindings/js/git/`, and `bindings/js/sqlite/` compile with `moon build --target js --release`
- **THEN** `indexeddb` and `git_github` emit ESM bundles with zero `node:*` imports, `jsonl` and `git` emit ESM bundles for Node.js, and `sqlite` emits a CJS bundle compatible with `moonbitstack/moonsqlite` `require(...)` without patching `globalThis.require`

## ADDED Requirements

### Requirement: Edge-safe GitHub journal JS bridge
WHEN a JavaScript host invokes `bindings/js/git_github/` exports or `git_journal_github` in `bindings/js/git/`, the bridge SHALL validate `GitHubOwner`, `GitHubRepo`, `GitHubToken`, `GitHubApiBase`, and optional `QueueDir` inside MoonBit, exchange all journal values through versioned `BridgeReply` envelopes (`wireVersion: 1`), and never leak token values in `BridgeReply` error payloads.

#### Scenario: Edge GitHub bridge bundle contains zero Node.js imports and redacts tokens
- **WHEN** `bindings/js/git_github/` builds with `moon build --target js --release` and receives an invalid GitHub config or a `401` response from an HTTP mock server
- **THEN** the emitted ESM bundle passes forbidden-Node-imports inspection and resolves to a typed `{"err": ...}` `BridgeReply` containing no token text
