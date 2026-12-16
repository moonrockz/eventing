# Spec Delta

## ADDED Requirements

### Requirement: Git journal TypeScript adapter package for Node.js
The `@moonrockz/eventing-git` package SHALL be a pure ESM Node.js package (`engines.node >= 22.12.0`, `"sideEffects": false`, `peerDependencies` pin on `@moonrockz/eventing`, exports `.`, `./bridge`) backed by `bindings/js/git/`, exposing typed smart constructors (`Branch`, `Attempts`, `BatchId`, `Batch`, `JournalEvent`, `Prefix`, `Cursor`), `GitJournal.open`, `GitJournal.inMemory`, `append`, `published`, `pending`, `preview`, `prepare`, `push`, `sync`, and copy-on-read binary `Result` values.

#### Scenario: TypeScript Git journal publishes and reconciles on an orphan branch across two clones
- **WHEN** a Node.js caller opens two `GitJournal` instances on separate clones of a bare temporary repository targeting `Branch("__mission-control__")`, appends binary batches, and reconciles concurrent writes with `sync`
- **THEN** both clones converge on the verified revision, `preview` and `scan` with encoded cursors match MoonBit acceptance behavior, and the product checkout `HEAD`, index, and working files stay unchanged

#### Scenario: Invalid branch names and replay callback failures return typed Result errors
- **WHEN** a caller constructs `Branch("__")` or `Branch("-flag")` or passes a throwing `replay` callback to `sync`
- **THEN** `Branch` returns `{ err: { invalidBranch: { value } } }` and `sync` resolves to a typed `{ err }` result while leaving pending proposals intact

## MODIFIED Requirements

### Requirement: Lockstep workspace versioning and npm task automation
`scripts/versions.mbtx` SHALL validate and update all five `sdks/ts/packages/*/package.json` `version` fields and adapter `peerDependencies["@moonrockz/eventing"]` pins in lockstep with `moon.mod`. Windows-safe executable `mise` file tasks (`build:ts`, `lint:ts`, `test:ts`, `pack:ts`, `release:publish-npm`) SHALL delegate to tested MoonBit `.mbtx` scripts under `scripts/`.

#### Scenario: Version check detects drift and versions set updates npm manifests in lockstep
- **WHEN** `versions.mbtx check` runs against a drifted `package.json` version or `peerDependencies` pin, or `versions.mbtx set X.Y.Z` runs
- **THEN** `check` exits non-zero naming the mismatched file, and `set` updates all five `package.json` versions and sibling `@moonrockz/eventing` peer pins to `X.Y.Z`

### Requirement: CI verification and dry-run-safe npm release workflow
`.github/workflows/ci.yml` SHALL require TypeScript build, lint, conformance, Chromium browser verification, and isolated local tarball installation inside `ci-ok`. `.github/workflows/release.yml` SHALL validate and upload exact `.tgz` tarballs on every dry-run and release, and SHALL publish those validated tarballs with `--access public` only when `dry_run` is false and `publish_npm` is true.

#### Scenario: Packed npm tarballs install locally outside the workspace and dry-run publishes nothing
- **WHEN** `mise run pack:ts` packs and installs all five `@moonrockz/*` tarballs into an isolated temp directory and verifies `file:` resolution via `npm ls`, or `release.yml` runs with `dry_run=true`
- **THEN** the clean consumer resolves all five `@moonrockz/*` packages from the local tarballs, passes `tsc --noEmit` and runtime smoke checks, and dry-run validates tarballs without publishing to npm
