# shared-contracts Specification

## Purpose

Defines the versioned, self-contained cross-runtime contract suite under `contracts/` (`VERSION`, `README.md`, `MANIFEST.sha256`, and versioned capability directories) that keeps the MoonBit runtime (`moonrockz/eventing`), its TypeScript/npm SDK, and the sibling Scala runtime (`moonrockz/eventing-scala`) aligned on shared primitive, wire, and storage contracts with offline checksum verification.

## Requirements

### Requirement: Versioned contracts directory with deterministic SHA-256 manifest
The repository SHALL maintain a self-contained `contracts/` directory containing a semantic version file (`contracts/VERSION`), a contract guide (`contracts/README.md`), and a sorted SHA-256 manifest (`contracts/MANIFEST.sha256`) covering every file under `contracts/` except `MANIFEST.sha256` itself. Each line in `contracts/MANIFEST.sha256` SHALL use standard `<64-hex-sha256>  <relative-path>` format compatible with `sha256sum -c`.

#### Scenario: Contract validation succeeds when every contract file matches MANIFEST.sha256
- **WHEN** `mise run validate:contracts` (and `mise run validate`) runs against the committed `contracts/` tree
- **THEN** `contracts/VERSION` parses as valid semver, every `.json` file under `contracts/` parses as valid JSON, and `contracts/MANIFEST.sha256` lists the exact sorted set of contract files with matching SHA-256 digests

#### Scenario: Contract validation fails on drifted, missing, or unlisted contract files
- **WHEN** a file under `contracts/` is modified without updating `contracts/MANIFEST.sha256`, a new contract file is added without a manifest entry, or `contracts/VERSION` is not valid semver
- **THEN** `mise run validate:contracts` exits non-zero with a diagnostic naming the offending file

### Requirement: Canonical externally tagged wire vectors synced with the JS bridge
`contracts/wire/v1/vectors.json` SHALL hold the canonical externally tagged camelCase wire vectors (`wireVersion: 1`, `{"variant": {}}` for unit variants, `{"ok": null}` for unit success, decimal strings for `Int64`) for core, IndexedDB, JSONL, and SQLite bridges, and SHALL remain byte-for-byte identical to `bindings/js/wire/vectors.json`.

#### Scenario: Wire contract parity check catches drift between contracts and bindings/js
- **WHEN** `mise run validate:contracts` runs
- **THEN** it verifies `contracts/wire/v1/vectors.json` is byte-for-byte identical to `bindings/js/wire/vectors.json` and fails non-zero if they diverge

### Requirement: Canonical core primitive boundary vectors verified against pkgs/eventing
`contracts/core/v1/primitives.json` SHALL capture canonical valid and invalid boundary test cases for all 15 core primitives, including Unicode `White_Space`, control characters, length limits, and 64-bit/32-bit numeric extremes. MoonBit tests SHALL verify every vector against `pkgs/eventing/` across all four targets.

#### Scenario: Core primitive contract vectors match pkgs/eventing smart constructors across all targets
- **WHEN** the core contract vector test runs on `wasm`, `wasm-gc`, `js`, and `native` covering `StreamId`, `StreamType`, `EventId`, `EventType`, `ContentType`, `CorrelationId`, `CausationId`, `ProjectionName`, `StreamVersion`, `GlobalPosition`, `SnapshotVersion`, `SchemaVersion`, `BatchSize`, `RetryPolicy`, and `Timestamp`
- **THEN** every vector in `contracts/core/v1/primitives.json` produces the exact expected valid or invalid outcome from `pkgs/eventing/` smart constructors

### Requirement: Preserved PostgreSQL wire vectors for cross-runtime Wave D alignment
`contracts/postgres/v1/wire-vectors.json` SHALL preserve the externally tagged camelCase PostgreSQL wire vectors (`wireVersion: 1`) in valid JSON verified by `contracts/MANIFEST.sha256`.

#### Scenario: PostgreSQL wire vectors are self-contained and checksum-verified
- **WHEN** `mise run validate:contracts` checks `contracts/postgres/v1/wire-vectors.json`
- **THEN** the file parses as valid JSON, contains `"wireVersion": 1` and the canonical `"postgres"` vector sections (configuration, queries, parameters, rows, snapshots, notifications, gap tracking, leases, and errors), and matches its SHA-256 entry in `contracts/MANIFEST.sha256`
