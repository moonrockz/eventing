# Design: Retire Scala SDK and Seed Shared Cross-Runtime Contracts

## Context

See [proposal.md](proposal.md) for why `moonrockz/eventing` is retiring its in-repo Scala 3 SDK (`sdks/scala/`) and native C-ABI bridge (`bindings/native/`) while introducing a versioned `contracts/` directory shared with the sibling pure-Scala repository `moonrockz/eventing-scala`.

Before this change, PR #32 added `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, Scala `mise` tasks, `java`/`sbt` toolchain pins, Scala CI/release workflows, and a `"postgres"` section inside `bindings/js/wire/vectors.json` (`bindings/js/wire/vectors_data.mbt`). Because `moonrockz/eventing-scala` now owns all Scala artifacts under Maven group `io.github.moonrockz.eventing` (Scala 3.9 + Kyo across JVM, Scala.js, and Scala Native), retaining Scala code inside `moonrockz/eventing` creates coordinate and ownership conflicts. At the same time, both runtimes must read and write compatible wire encodings, primitives, and storage artifacts.

The two repositories interact as shown in [Cross-runtime contract flow](#cross-runtime-contract-flow):

#### Cross-runtime contract flow

```mermaid
flowchart LR
  M["moonrockz/eventing\n(MoonBit core + adapters + TS SDK)"] --> C["contracts/\nVERSION + MANIFEST.sha256\ncore/v1, wire/v1, postgres/v1"]
  C --> V["mise run validate:contracts\n(SHA-256, JSON, wire parity)"]
  C --> T["tests/core-laws + bindings/js\n(4-target MoonBit + TS checks)"]
  C --> S["moonrockz/eventing-scala\n(pins commit/tag in PORTING.md,\nverifies offline against MANIFEST.sha256)"]
```

## Goals / Non-Goals

**Goals:**
- Establish a self-contained, checksum-verified `contracts/` tree (`VERSION`, `README.md`, `MANIFEST.sha256`, `core/v1/`, `wire/v1/`, `postgres/v1/`) ready for offline consumption by `moonrockz/eventing-scala` and future expansion (`jsonl/v1/`, `sqlite/v1/`).
- Preserve every unique test vector from `sdks/scala/` and `bindings/native/` before removal: primitive validation parity vectors (`contracts/core/v1/primitives.json`) and externally tagged PostgreSQL wire vectors (`contracts/postgres/v1/wire-vectors.json`).
- Enforce contract integrity and wire parity in `mise run validate` via a tested MoonBit script (`scripts/validate-contracts.mbtx`).
- Remove all Scala-specific source, bridge, build, lint, test, pack, version, CI, and release machinery from `moonrockz/eventing` while keeping `pkgs/*`, `bindings/js/`, `sdks/ts/`, and `apps/site/` intact and green.

**Non-Goals:**
- Fixing upstream Wave B/C MoonBit core or JSONL bugs or publishing `contracts/jsonl/v1/` golden fixtures (tracked as follow-up Change 2).
- Publishing SQLite DDL/seeded database fixtures or PostgreSQL DDL/FNV-1a/LISTEN-NOTIFY/gap-tracker vectors (tracked as follow-up Change 3).
- Modifying `pkgs/eventing/` or any other `pkgs/*` public API.

## Decisions

### CTR-1. Self-contained versioned `contracts/` layout with `MANIFEST.sha256` (`Owner`)

**Choice:** Create a top-level `contracts/` directory containing `VERSION` (starting at `0.1.0`), `README.md`, `MANIFEST.sha256` (sorted `<64-hex-sha256>  <relative-path>` lines compatible with `sha256sum -c`), and capability-versioned subdirectories (`core/v1/`, `wire/v1/`, `postgres/v1/`, reserving `jsonl/v1/` and `sqlite/v1/` for Changes 2 and 3).

**Rationale:** `moonrockz/eventing-scala` runs hermetic, offline CI and pins a specific `moonrockz/eventing` commit or tag in `PORTING.md`. A self-contained directory with an independent semver `VERSION` and standard `MANIFEST.sha256` lets any consumer copy and verify fixtures deterministically without git submodules or network fetches during tests.

**Alternatives considered:**
- *Git submodule or separate `eventing-contracts` repo:* Adds multi-repo lockstep overhead before the contract surface stabilizes.
- *Putting fixtures under `tests/`:* Mixes MoonBit-private test suites with cross-repo public contract artifacts.

### CTR-2. Single-source wire parity and separated PostgreSQL wire vectors (`Call`)

**Choice:** Store the core/IndexedDB/JSONL/SQLite externally tagged camelCase wire vectors (`wireVersion: 1`) at `contracts/wire/v1/vectors.json`, keep `bindings/js/wire/vectors.json` byte-for-byte identical (checked by `scripts/validate-contracts.mbtx`), and move the `"postgres"` section added in PR #32 out of `bindings/js/wire/vectors.json` into `contracts/postgres/v1/wire-vectors.json` (wrapped with `"wireVersion": 1` and `"postgres": { ... }`).

**Rationale:** `bindings/js/` and `sdks/ts/` do not ship a PostgreSQL adapter, so removing `"postgres"` from `bindings/js/wire/vectors.json` keeps the JS bridge lean while preserving every PostgreSQL wire vector for `moonrockz/eventing-scala`'s Wave D. Enforcing byte-exact parity between `contracts/wire/v1/vectors.json` and `bindings/js/wire/vectors.json` guarantees TypeScript, MoonBit, and Scala test identical wire payloads without breaking `openspec/specs/ts-js-bridge/spec.md` paths.

**Alternatives considered:**
- *Deleting `bindings/js/wire/vectors.json` and pointing `sdks/ts/` directly at `contracts/`:* Would require changing `ts-js-bridge` spec paths and `sdks/ts` relative imports unnecessarily.

### CTR-3. Pure MoonBit SHA-256 contract validator in `scripts/validate-contracts.mbtx` (`Call`)

**Choice:** Implement `scripts/validate-contracts.mbtx` (exposed via `.config/mise/tasks/validate/contracts` and added to `.config/mise/tasks/validate/_default`) using MoonBit core/async APIs plus a self-contained pure SHA-256 helper (no shelling out to `sha256sum`/`shasum`, keeping Windows/Linux/macOS identical). It validates `contracts/VERSION` semver, recursive file discovery vs `contracts/MANIFEST.sha256`, JSON parsing of every `*.json` file under `contracts/`, `wire/v1/vectors.json == bindings/js/wire/vectors.json`, and supports `--update-manifest` to regenerate `contracts/MANIFEST.sha256`.

**Rationale:** Matches `AGENTS.md` (all automation in `.mbtx` scripts tested by `mise run test:scripts`) and avoids platform differences between GNU `sha256sum`, macOS `shasum`, and Windows PowerShell.

**Alternatives considered:**
- *Shell script calling `sha256sum -c`:* Breaks repository rule requiring `.mbtx` scripts and fails on macOS/Windows without GNU coreutils.

### CTR-4. Four-target MoonBit verification of `contracts/core/v1/primitives.json` (`Call`)

**Choice:** Export the primitive boundary test cases from `sdks/scala/modules/conformance/.../PrimitiveParityVectors.scala` into `contracts/core/v1/primitives.json` (recording exact `name`, `input`, and externally tagged `{"ok": ...}` / `{"err": ...}` outcomes across all 15 primitives), generate/embed a synced MoonBit test vector file verified in `tests/core-laws/` across all four targets (`wasm`, `wasm-gc`, `js`, `native`), and verify in `scripts/validate-contracts.mbtx` that the embedded MoonBit test data stays byte-for-byte synced with `contracts/core/v1/primitives.json`.

**Rationale:** `tests/core-laws/` runs on all four targets including `wasm` and `wasm-gc` where filesystem reads are unavailable. Embedding the JSON string (using the exact same sync pattern as `bindings/js/wire/vectors_data.mbt`) guarantees `contracts/core/v1/primitives.json` is continuously proven against `pkgs/eventing/` on all four targets with zero drift.

**Alternatives considered:**
- *Testing `primitives.json` only on `native` via `@fs.read_file`:* Would skip `wasm`, `wasm-gc`, and `js` targets (where UTF-16 / Unicode whitespace behavior matters most).

### RET-1. Full removal of Scala SDK, native bridge, and `java`/`sbt` pins while retaining `bindings/*` guardrails (`Owner`)

**Choice:** Remove `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, Scala `mise` tasks, `java`/`sbt` pins from `.config/mise/config.toml`, Scala CI/release workflow jobs, and `sdks/scala/version.sbt` / `--include-maven` release hooks. Keep `zig` in `.config/mise/config.toml` (predated PR #32 for native C compilation) and keep dynamic `bindings/*/moon.mod` privacy/import-direction checking in `scripts/validate-packages.mbtx`.

**Rationale:** Removes all Maven coordinate overlap, cuts CI/release time and toolchain weight (`java`/`sbt` are no longer needed in this repo), while preserving the general workspace hygiene improvement added to `scripts/validate-packages.mbtx`.

**Alternatives considered:**
- *Keeping `bindings/native/` in place as an unused bridge:* Leaves ~6,000 lines of dead C/MoonBit FFI code and slows native builds with zero consumers.

## Risks / Trade-offs

- **Risk: `contracts/wire/v1/vectors.json` or `contracts/core/v1/primitives.json` drifts from MoonBit tests** → Mitigation: `scripts/validate-contracts.mbtx` enforces byte-exact sync between `contracts/wire/v1/vectors.json` and `bindings/js/wire/vectors.json`, and between `contracts/core/v1/primitives.json` and `tests/core-laws/primitives_contract_data_test.mbt`, failing `mise run validate` on any drift.
- **Risk: Stale references to deleted Scala files or `bindings/native` break CI or docs** → Mitigation: Audit every file touched in commit `0b75b4c`, run full `Strict` verification (`mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, `mise run build:site`, `mise run check:site`), and verify `git grep` for stale `sdks/scala` or `bindings/native` paths.
- **Risk: Archiving OpenSpec specs with all requirements removed aborts without explicit retirement** → Mitigation: Set `retire_capabilities: true` in `.openspec.yaml` so `openspec archive` deletes the three retired `openspec/specs/scala-*` specs cleanly, then verify with `mise run openspec:validate`.

## Migration Plan

1. Extract `contracts/core/v1/primitives.json`, `contracts/wire/v1/vectors.json`, and `contracts/postgres/v1/wire-vectors.json`, write `contracts/VERSION`, `contracts/README.md`, and `contracts/MANIFEST.sha256`, add `tests/core-laws/` verification and `scripts/validate-contracts.mbtx`.
2. Remove `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, Scala `mise` tasks, `java`/`sbt` pins, Scala CI/release jobs, and Scala version/release hooks; sync `bindings/js/wire/vectors.json` and `bindings/js/wire/vectors_data.mbt`; update docs and skills.
3. Run full `Strict` verification and read-only code review, then archive the OpenSpec change in the landing PR. Rollback, if ever needed, is a single revert of the squash-merged PR commit.
