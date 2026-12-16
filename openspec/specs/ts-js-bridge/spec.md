# ts-js-bridge Specification

## Purpose

Defines the private MoonBit JavaScript foreign-library bridge module (`bindings/js/`, `moonrockz/eventing-js-bridge`) that exposes `moonrockz/eventing`, `moonrockz/eventing-git`, `moonrockz/eventing-indexeddb`, `moonrockz/eventing-jsonl`, and `moonrockz/eventing-sqlite` to JavaScript hosts (TypeScript npm packages) through versioned externally tagged camelCase JSON + binary sidecar `BridgeReply` envelopes, kind-tagged handles, guarded JS callback trampolines, and native JavaScript `Promise` boundaries, while keeping `pkgs/eventing/` zero-dependency and four-target.

## Requirements

### Requirement: Private workspace bridge module preserves pure core and import direction
The repository SHALL include a private MoonBit workspace module `bindings/js/` (`moonrockz/eventing-js-bridge`, `private = true`, `preferred_target = "js"`) registered in `moon.work` and validated by `scripts/validate-packages.mbtx`. No module under `pkgs/` SHALL import `moonrockz/eventing-js-bridge`, `bindings/js/` SHALL be excluded from mooncakes.io publication, and `pkgs/eventing/` SHALL keep zero external dependencies across all four targets.

#### Scenario: Workspace validation enforces bindings registration, privacy, and import direction
- **WHEN** `mise run lint`, `mise run validate`, `mise run test`, and `mise run build` execute with `bindings/js/` in `moon.work`
- **THEN** `pkgs/eventing/moon.mod` has zero external dependencies, `validate-packages.mbtx` requires `private = true` under `bindings/` and rejects any `pkgs/*` import of `moonrockz/eventing-js-bridge` or unregistered `bindings/*/moon.mod`, and all `pkg.generated.mbti` files are up to date

#### Scenario: Mooncakes release lists exclude private JS bridge
- **WHEN** `scripts/release.mbtx` and `scripts/publish.mbtx` enumerate public MoonBit modules
- **THEN** `moonrockz/eventing-js-bridge` is excluded from the mooncakes publication list

### Requirement: Separate wire and foreign-library packages isolate target and runtime dependencies
`bindings/js/` SHALL split pure wire codecs (`wire/`, `indexeddb_wire/`, `jsonl_wire/`, `git_wire/` on all four targets; `sqlite_wire/` on `+native+js`) from seven `js`-only `foreign_library` packages (`core_bridge/`, `indexeddb/`, `jsonl/`, `sqlite/`, `git/`, `git_github/`, `git_browser/`). `core_bridge/`, `indexeddb/`, `git_github/`, and `git_browser/` SHALL emit ESM with zero `node:*` imports, `jsonl/` and `git/` SHALL emit ESM for Node.js, and `sqlite/` SHALL emit CJS.

#### Scenario: Core JS bridge bundle executes with zero Node.js or browser globals
- **WHEN** `bindings/js/core_bridge/` compiles with `moon build --target js --release` (`format: "esm"`)
- **THEN** the emitted bundle runs without `node:fs`, `indexedDB`, `BroadcastChannel`, `node:child_process`, or `@sqlite.org/sqlite-wasm` imports and exposes `@eventing.version()` without hardcoding

#### Scenario: Adapter bridges emit target-compatible module formats
- **WHEN** `bindings/js/indexeddb/`, `bindings/js/git_github/`, `bindings/js/git_browser/`, `bindings/js/jsonl/`, `bindings/js/git/`, and `bindings/js/sqlite/` compile with `moon build --target js --release`
- **THEN** `indexeddb`, `git_github`, and `git_browser` emit ESM bundles with zero `node:*` imports, `jsonl` and `git` emit ESM bundles for Node.js, and `sqlite` emits a CJS bundle compatible with `moonbitstack/moonsqlite` `require(...)` without patching `globalThis.require`

### Requirement: Versioned BridgeReply envelopes and externally tagged camelCase wire DTOs
Every `#export_name` function in `bindings/js/` SHALL return a `BridgeReply` object (`{ wireVersion: 1, json, blobs, handle? }`) directly or inside a native `Promise`, where `json` encodes an externally tagged camelCase `{"ok": ...}` (`{"ok": null}` for unit) or `{"err": ...}` result and every unit enum variant encodes as `{"variant": {}}`. No uncaught MoonBit error SHALL cross the FFI boundary, and committed golden wire vectors SHALL verify both MoonBit and TypeScript codecs.

#### Scenario: Golden wire vectors round-trip identically in MoonBit and TypeScript
- **WHEN** four-target MoonBit property tests in `tests/ts-bridge-laws/` (reading embedded `vectors_data.mbt` kept in sync with `vectors.json`) and TypeScript bridge tests validate the golden wire vectors
- **THEN** every externally tagged domain value, payload, option, result, and error encodes and decodes identically with `wireVersion === 1`

#### Scenario: Domain or storage failure resolves to a structured error reply
- **WHEN** a JS host calls a bridged constructor or store operation with invalid input or a conflicting expected version
- **THEN** the bridge returns or resolves to a `BridgeReply` whose `json` is `{"err": <externally-tagged-camelCase-error>}` rather than throwing or rejecting

### Requirement: MoonBit-side defensive validation of integers, bytes, handles, and JS callbacks
The `bindings/js/` bridge SHALL defensively copy binary `Bytes` on ingress and egress inside MoonBit, SHALL parse `Int64` from decimal strings and validate exact `Int32` bounds inside MoonBit, SHALL validate handle kind tags before dereferencing handles, and SHALL wrap every JS callback invoked from MoonBit in a try/catch trampoline that rejects throws and unexpected thenables without leaking locks or transactions.

#### Scenario: Invalid JS numbers, mismatched handles, or mutated byte buffers are safely handled inside the bridge
- **WHEN** a direct `./bridge` caller passes `1.5`, `NaN`, `2 ** 31`, `"9223372036854775808"`, a handle from a different adapter, or mutates a `Uint8Array` slice after append
- **THEN** the bridge returns a typed error for invalid integers or mismatched handle kinds and preserves original bytes for binary payloads

#### Scenario: Throwing or async JS callback inside a transaction fails closed without hanging
- **WHEN** a JS callback passed to IndexedDB inline projection (`keysToRead` or `project`), SQLite inline projection, or `subscribe` throws an error or returns a thenable where synchronous return is required
- **THEN** the trampoline catches the failure, aborts or rolls back the transaction cleanly, releases any mutex or gate, and returns a typed `storageError` reply so subsequent store calls succeed

### Requirement: Git journal JS bridge envelopes and guarded replay callbacks
WHEN a JavaScript host invokes `bindings/js/git/` exports, the bridge SHALL exchange `Branch`, `Attempts`, `Batch`, `Prefix`, `Cursor`, `Revision`, `Publication`, `SyncResult`, and `GitError` through versioned `BridgeReply` envelopes (`wireVersion: 1`) with binary payload sidecars, SHALL validate handle kind tags and integer bounds inside MoonBit, and SHALL wrap synchronous `replay` callbacks in a try/catch trampoline that rejects throws and unexpected thenables as typed errors.

#### Scenario: Git journal wire codecs round-trip golden vectors on all four targets
- **WHEN** four-target MoonBit tests in `tests/ts-bridge-laws/` and TypeScript bridge tests validate the `git_wire` golden vectors
- **THEN** every Git journal request, receipt, conflict, cursor, and error value encodes and decodes identically with `wireVersion === 1`

#### Scenario: Throwing or async JS replay callback fails closed during sync
- **WHEN** a JS caller supplies a `replay` callback to `journal.sync` that throws an error or returns a `Promise`
- **THEN** the bridge catches the failure, preserves pending proposals in the local ref, and resolves to a structured `{"err": ...}` `BridgeReply` without hanging or corrupting journal state

### Requirement: Edge-safe GitHub journal JS bridge
WHEN a JavaScript host invokes `bindings/js/git_github/` exports or `git_journal_github` in `bindings/js/git/`, the bridge SHALL validate `GitHubOwner`, `GitHubRepo`, `GitHubToken`, `GitHubApiBase`, and optional `QueueDir` inside MoonBit, exchange all journal values through versioned `BridgeReply` envelopes (`wireVersion: 1`), and never leak token values in `BridgeReply` error payloads.

#### Scenario: Edge GitHub bridge bundle contains zero Node.js imports and redacts tokens
- **WHEN** `bindings/js/git_github/` builds with `moon build --target js --release` and receives an invalid GitHub config or a `401` response from an HTTP mock server
- **THEN** the emitted ESM bundle passes forbidden-Node-imports inspection and resolves to a typed `{"err": ...}` `BridgeReply` containing no token text

### Requirement: Browser IndexedDB Git journal JS bridge
WHEN a JavaScript host invokes `bindings/js/git_browser/` exports, the bridge SHALL validate browser and GitHub inputs inside MoonBit, accept an optional injected `BrowserIdbEnv`, exchange replies as versioned `BridgeReply` envelopes (`wireVersion: 1`), guard `replay` and `subscribe` callbacks with try/catch trampolines, and never leak token text.

#### Scenario: Browser Git journal bridge bundle contains zero Node.js imports and guards callbacks
- **WHEN** `bindings/js/git_browser/` compiles with `moon build --target js --release` and receives invalid browser config, an unavailable IndexedDB environment, or a throwing `subscribe` or `replay` callback
- **THEN** the emitted ESM bundle passes forbidden-Node-imports validation, unavailable or invalid open requests resolve to typed `{"err": ...}` replies with zero token leakage, and throwing callbacks never hang or corrupt journal state
