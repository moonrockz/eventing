# Proposal: Retire Scala SDK and Seed Shared Cross-Runtime Contracts

## Why

Due to current MoonBit runtime limitations, `moonrockz` maintains both a MoonBit runtime (`moonrockz/eventing`, including its TypeScript/npm SDK) and a native Scala 3 + Kyo runtime (`moonrockz/eventing-scala`) that interoperate through shared contracts. Keeping `sdks/scala/` and `bindings/native/` inside `moonrockz/eventing` collides with `moonrockz/eventing-scala` on Maven group `io.github.moonrockz.eventing` and splits Scala ownership across two repositories.

## What Changes

- **Add a versioned `contracts/` directory** (`VERSION`, `README.md`, `MANIFEST.sha256`) so `moonrockz/eventing` and `moonrockz/eventing-scala` share verifiable, offline-consumable cross-runtime contracts:
  - `contracts/core/v1/primitives.json`: canonical primitive validation vectors (Unicode `White_Space`, control characters, length limits, `ContentType`, 64-bit `Int64` and 32-bit `Int32` boundaries) extracted from `sdks/scala/` before removal and verified by MoonBit tests.
  - `contracts/wire/v1/vectors.json`: canonical externally tagged camelCase wire vectors (`wireVersion: 1`) kept byte-for-byte in sync with `bindings/js/wire/vectors.json`.
  - `contracts/postgres/v1/wire-vectors.json`: externally tagged PostgreSQL wire vectors preserved from `bindings/js/wire/vectors.json` (`"postgres"` section) before removing `bindings/native/`.
- **Add contract integrity validation** (`scripts/validate-contracts.mbtx` and `.config/mise/tasks/validate/contracts`, wired into `mise run validate`) checking `contracts/VERSION`, `contracts/MANIFEST.sha256`, JSON syntax, and byte-exact parity between `contracts/wire/v1/vectors.json` and `bindings/js/wire/vectors.json`.
- **BREAKING: Remove all Scala-specific code and native C-ABI bridge from `moonrockz/eventing`:**
  - Delete `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, and `.config/mise/tasks/{build,lint,pack,test}/scala` plus `.config/mise/tasks/release/publish-maven`.
  - Remove `bindings/native` from `moon.work`, `moonrockz/eventing-native-bridge` from `tests/moon.mod`, `java`/`sbt` pins from `.config/mise/config.toml`, Scala CI/release jobs from `.github/workflows/{ci,release}.yml`, and `sdks/scala/version.sbt` / Maven hooks from `scripts/versions.mbtx` and `scripts/release.mbtx`.
  - Remove the `"postgres"` section from `bindings/js/wire/vectors.json` (now owned by `contracts/postgres/v1/wire-vectors.json`) and re-sync `bindings/js/wire/vectors_data.mbt`.
  - Retire `openspec/specs/scala-core-sdk`, `openspec/specs/scala-native-bridge`, and `openspec/specs/scala-storage-adapters` (all Scala capabilities now live in `moonrockz/eventing-scala`).
  - Update repository documentation (`AGENTS.md`, `CONTRIBUTING.md`, `README.md`, skills) to document `contracts/` and `moonrockz/eventing-scala`.

## Capabilities

### New Capabilities

- `shared-contracts`: Versioned, checksum-verified cross-runtime contract suite under `contracts/` (`VERSION`, `MANIFEST.sha256`, core primitive vectors, externally tagged wire vectors, and PostgreSQL wire vectors) with automated validation in `mise run validate`.

### Modified Capabilities

- `scala-core-sdk`: Retire all requirements; Scala core and testing artifacts are owned by `moonrockz/eventing-scala`.
- `scala-native-bridge`: Retire all requirements; `moonrockz/eventing-scala` is a pure Scala 3 + Kyo implementation and no longer consumes a MoonBit C-ABI bridge.
- `scala-storage-adapters`: Retire all requirements; Scala storage adapters and Maven Central publication are owned by `moonrockz/eventing-scala`.

## Impact

- **Removed directories/files:** `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, Scala `mise` tasks, and Scala CI/release jobs.
- **Preserved and untouched:** All five MoonBit packages under `pkgs/` (`pkgs/eventing/` remains zero-dependency and four-target), `bindings/js/`, `sdks/ts/`, `apps/site/`, and all existing MoonBit/TypeScript conformance and browser suites.
- **Follow-up changes (out of scope here):** Upstream Wave B/C core & JSONL bug fixes + `contracts/jsonl/v1/` golden fixtures (Change 2), and `contracts/sqlite/v1/` + `contracts/postgres/v1/` DDL/FNV-1a/notification/gap contracts (Change 3).
