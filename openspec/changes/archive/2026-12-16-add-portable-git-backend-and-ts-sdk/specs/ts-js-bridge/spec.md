# Spec Delta

## MODIFIED Requirements

### Requirement: Separate wire and foreign-library packages isolate target and runtime dependencies
`bindings/js/` SHALL split pure wire codecs (`wire/`, `indexeddb_wire/`, `jsonl_wire/`, `git_wire/` on all four targets; `sqlite_wire/` on `+native+js`) from five `js`-only `foreign_library` packages (`core_bridge/`, `indexeddb/`, `jsonl/`, `sqlite/`, `git/`). `core_bridge/` SHALL use synchronous in-memory APIs with zero Node.js or browser globals, `indexeddb/`, `jsonl/`, and `git/` SHALL emit ESM, and `sqlite/` SHALL emit CJS.

#### Scenario: Core JS bridge bundle executes with zero Node.js or browser globals
- **WHEN** `bindings/js/core_bridge/` compiles with `moon build --target js --release` (`format: "esm"`)
- **THEN** the emitted bundle runs without `node:fs`, `indexedDB`, `BroadcastChannel`, `node:child_process`, or `@sqlite.org/sqlite-wasm` imports and exposes `@eventing.version()` without hardcoding

#### Scenario: Adapter bridges emit target-compatible module formats
- **WHEN** `bindings/js/indexeddb/`, `bindings/js/jsonl/`, `bindings/js/sqlite/`, and `bindings/js/git/` compile with `moon build --target js --release`
- **THEN** `indexeddb`, `jsonl`, and `git` emit ESM bundles and `sqlite` emits a CJS bundle compatible with `moonbitstack/moonsqlite` `require(...)` without patching `globalThis.require`

## ADDED Requirements

### Requirement: Git journal JS bridge envelopes and guarded replay callbacks
WHEN a JavaScript host invokes `bindings/js/git/` exports, the bridge SHALL exchange `Branch`, `Attempts`, `Batch`, `Prefix`, `Cursor`, `Revision`, `Publication`, `SyncResult`, and `GitError` through versioned `BridgeReply` envelopes (`wireVersion: 1`) with binary payload sidecars, SHALL validate handle kind tags and integer bounds inside MoonBit, and SHALL wrap synchronous `replay` callbacks in a try/catch trampoline that rejects throws and unexpected thenables as typed errors.

#### Scenario: Git journal wire codecs round-trip golden vectors on all four targets
- **WHEN** four-target MoonBit tests in `tests/ts-bridge-laws/` and TypeScript bridge tests validate the `git_wire` golden vectors
- **THEN** every Git journal request, receipt, conflict, cursor, and error value encodes and decodes identically with `wireVersion === 1`

#### Scenario: Throwing or async JS replay callback fails closed during sync
- **WHEN** a JS caller supplies a `replay` callback to `journal.sync` that throws an error or returns a `Promise`
- **THEN** the bridge catches the failure, preserves pending proposals in the local ref, and resolves to a structured `{"err": ...}` `BridgeReply` without hanging or corrupting journal state
