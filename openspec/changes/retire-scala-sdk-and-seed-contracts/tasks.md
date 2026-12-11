# Tasks

## 1. Seed shared `contracts/` suite and contract validation

Bead: `eventing-4jm.1`

- [x] 1.1 Create `contracts/` (`VERSION` = `0.1.0`, `README.md`, `wire/v1/vectors.json` without `"postgres"`, `postgres/v1/wire-vectors.json` preserving the PR #32 `"postgres"` vectors, and `core/v1/primitives.json` preserving all primitive boundary cases from `PrimitiveParityVectors.scala`) and generate `contracts/MANIFEST.sha256`; verify all files parse as valid JSON and match `sha256sum -c contracts/MANIFEST.sha256`.
- [x] 1.2 Add four-target MoonBit contract verification in `tests/core-laws/` (`primitives_contract_data_test.mbt` + `primitives_contract_test.mbt`) checking every vector in `contracts/core/v1/primitives.json` against `pkgs/eventing/` smart constructors; verify `moon test --target all -p moonrockz/eventing-tests/core-laws` passes on `wasm`, `wasm-gc`, `js`, and `native`.
- [x] 1.3 Add `scripts/validate-contracts.mbtx` (with unit tests and `--update-manifest` mode) and `.config/mise/tasks/validate/contracts`, wire it into `.config/mise/tasks/validate/_default`, and verify `mise run validate:contracts` and `mise run test:scripts -- validate-contracts.mbtx` pass (catching drifted digests, missing/unlisted files, invalid semver, and wire/primitives sync drift).

## 2. Retire Scala SDK, native bridge, and Scala CI/release machinery

Bead: `eventing-4jm.2`

- [x] 2.1 Remove `sdks/scala/`, `bindings/native/`, `tests/scala-bridge-laws/`, `scripts/scala.mbtx`, and `.config/mise/tasks/{build,lint,pack,test}/scala` plus `.config/mise/tasks/release/publish-maven`; remove `bindings/native` from `moon.work`, `moonrockz/eventing-native-bridge` from `tests/moon.mod`, and `java`/`sbt` from `.config/mise/config.toml` and Scala entries from `.gitignore`; remove `"postgres"` from `bindings/js/wire/vectors.json` and re-sync `bindings/js/wire/vectors_data.mbt`; verify `mise run validate:contracts` and `mise run lint` pass.
- [x] 2.2 Remove Scala jobs and Maven publishing from `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `scripts/versions.mbtx`, `scripts/features/versions.feature`, and `scripts/release.mbtx`; update `scripts/validate-packages.mbtx` tests to keep dynamic `bindings/*` validation using generic fixtures; update `AGENTS.md`, `CONTRIBUTING.md`, `README.md`, `openspec/specs/ts-js-bridge/spec.md` (Purpose), and `.agents/skills/{release-manager,test-director}/` to reflect `contracts/` and `moonrockz/eventing-scala`; verify `mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, and `mise run build:site && mise run check:site` all pass.

## Workflow follow-up

- Run read-only code review (Claude Opus 5.5 high effort) against `AGENTS.md`, `CODING_STANDARDS.md`, and this OpenSpec change, and fix all confirmed findings.
- Archive `retire-scala-sdk-and-seed-contracts` (`openspec archive`) in the landing PR, remove any empty retired `openspec/specs/scala-*` directories, and re-run `mise run openspec:validate`.
- Push branch, open PR, wait for `ci-ok`, merge, and close Beads (`eventing-4jm.1`, `eventing-4jm.2`, `eventing-4jm`) with `bd dolt pull && bd dolt push`.
