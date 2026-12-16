## MODIFIED Requirements

### Requirement: Separate wire and foreign-library packages isolate target and runtime dependencies
`bindings/js/` SHALL split pure wire codecs (`wire/`, `indexeddb_wire/`, `jsonl_wire/`, `git_wire/` on all four targets; `sqlite_wire/` on `+native+js`) from seven `js`-only `foreign_library` packages (`core_bridge/`, `indexeddb/`, `jsonl/`, `sqlite/`, `git/`, `git_github/`, `git_browser/`). `core_bridge/`, `indexeddb/`, `git_github/`, and `git_browser/` SHALL emit ESM with zero `node:*` imports, `jsonl/` and `git/` SHALL emit ESM for Node.js, and `sqlite/` SHALL emit CJS.

#### Scenario: Core JS bridge bundle executes with zero Node.js or browser globals
- **WHEN** `bindings/js/core_bridge/` compiles with `moon build --target js --release` (`format: "esm"`)
- **THEN** the emitted bundle runs without `node:fs`, `indexedDB`, `BroadcastChannel`, `node:child_process`, or `@sqlite.org/sqlite-wasm` imports and exposes `@eventing.version()` without hardcoding

#### Scenario: Adapter bridges emit target-compatible module formats
- **WHEN** `bindings/js/indexeddb/`, `bindings/js/git_github/`, `bindings/js/git_browser/`, `bindings/js/jsonl/`, `bindings/js/git/`, and `bindings/js/sqlite/` compile with `moon build --target js --release`
- **THEN** `indexeddb`, `git_github`, and `git_browser` emit ESM bundles with zero `node:*` imports, `jsonl` and `git` emit ESM bundles for Node.js, and `sqlite` emits a CJS bundle compatible with `moonbitstack/moonsqlite` `require(...)` without patching `globalThis.require`

## ADDED Requirements

### Requirement: Browser IndexedDB Git journal JS bridge
WHEN a JavaScript host invokes `bindings/js/git_browser/` exports, the bridge SHALL validate browser and GitHub inputs inside MoonBit, accept an optional injected `BrowserIdbEnv`, exchange replies as versioned `BridgeReply` envelopes (`wireVersion: 1`), guard `replay` and `subscribe` callbacks with try/catch trampolines, and never leak token text.

#### Scenario: Browser Git journal bridge bundle contains zero Node.js imports and guards callbacks
- **WHEN** `bindings/js/git_browser/` compiles with `moon build --target js --release` and receives invalid browser config, an unavailable IndexedDB environment, or a throwing `subscribe` or `replay` callback
- **THEN** the emitted ESM bundle passes forbidden-Node-imports validation, unavailable or invalid open requests resolve to typed `{"err": ...}` replies with zero token leakage, and throwing callbacks never hang or corrupt journal state
