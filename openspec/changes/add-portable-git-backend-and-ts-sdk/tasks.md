# Tasks

## 1. Portable `GitBackend` seam, `Journal` engine, and four-target conformance

Bead: eventing-kly.1

- [ ] 1.1 Promote `Oid`, `Branch`, `Attempts`, `LocalRef`, `TreeEntry`, `CommitInfo`, `QueueToken`, `GitError`, `Revision`, `Publication`, `Push`, `Outcome`, `Receipt`, and `SyncResult` into `pkgs/eventing-git/core` with boundary unit tests covering valid and invalid inputs on all four targets (`wasm`, `wasm-gc`, `js`, `native`). Verify with `mise exec -- moon check pkgs/eventing-git/core --deny-warn --target all` and four-target `moon test`.
- [ ] 1.2 Define the open async `LocalQueueStore`, `GitRemoteStore`, `GitBackend`, and `SplitGitBackend` traits plus the portable `Journal` state machine and `InMemoryGitBackend` in `pkgs/eventing-git/core` with zero `moonbitlang/async` dependency. Verify `pkgs/eventing-git/core/pkg.generated.mbti` updates cleanly and compiles on all four targets.
- [ ] 1.3 Add the shared four-target conformance suite in `tests/git-journal-conformance/` covering local queue CAS contention, linear parent ancestry, blob/tree byte caps, concurrent root creation, lease-protected push races, replay approval, archive verification, and `HistoryReplaced`, wired to `InMemoryGitBackend`, and update `tests/README.md` and `.agents/skills/test-director/references/test-catalog-and-commands.md`. Verify nonzero test counts on `wasm`, `wasm-gc`, `js`, and `native`.

## 2. Server `CliGitBackend` on `native`, `wasm`, and Node.js (`js`)

Bead: eventing-kly.2

- [ ] 2.1 Refactor `pkgs/eventing-git` to `supported_targets = "+native+wasm+js"`, re-exporting public `core` types, implementing `CliGitBackend` via `cli_native_wasm.mbt` (`moonbitlang/async/process`) and `cli_js.mbt` (`node:child_process` + `moonbitlang/async/js_async`), keeping `Journal(directory, branch)` backwards-compatible, and adding `Journal::with_backend(branch, backend)`. Verify with `moon check pkgs/eventing-git --deny-warn --target all` and `moon info`.
- [ ] 2.2 Wire `CliGitBackend` into `tests/git-journal-conformance` and expand `tests/git-journal-acceptance` to `supported_targets = "+native+wasm+js"` (including `node:fs`/`child_process` test harness support on `js` and `__mission-control__` orphan-branch publication). Verify full acceptance and conformance runs pass on `native`, `wasm`, and `js`.
- [ ] 2.3 Update `pkgs/eventing-git/README.mbt.md` with four-target `core` vs `+native+wasm+js` `CliGitBackend` usage and `Journal::with_backend` examples in `mbt check` fences. Verify `moon test pkgs/eventing-git` passes on `native`, `wasm`, and `js`.

## 3. JS bridge (`bindings/js/git`) and `@moonrockz/eventing-git` npm package

Bead: eventing-kly.3

- [ ] 3.1 Add four-target `bindings/js/git_wire/` codecs with golden wire vectors verified in `tests/ts-bridge-laws/`, and add `js`-only ESM `bindings/js/git/` `foreign_library` exports with kind-tagged handles, defensive byte copying, `BridgeReply` envelopes, and a guarded synchronous `replay` trampoline. Verify `moon check bindings/js --deny-warn --target all` and four-target `tests/ts-bridge-laws`.
- [ ] 3.2 Add `sdks/ts/packages/eventing-git/` (`@moonrockz/eventing-git`, pure ESM Node.js >= 22.12.0, exports `.` and `./bridge`, `peerDependencies` on `@moonrockz/eventing`) with opaque smart constructors, `GitJournal.open`, `GitJournal.inMemory`, and Node.js acceptance tests in `sdks/ts/tests/` against real temporary bare Git repositories (including `__mission-control__` and throwing/async replay callback guards). Verify `mise run build:ts && mise run lint:ts && mise run test:ts`.
- [ ] 3.3 Register `@moonrockz/eventing-git` in `scripts/versions.mbtx`, `scripts/ts.mbtx`, `scripts/release.mbtx`, and `sdks/ts/package.json` (plus updated script unit tests), and verify `mise run validate:versions`, `mise run test:scripts`, `mise run pack:ts` (all 5 `@moonrockz/*` tarballs in isolated install), and `mise run check`.

## 4. Mission Control data dictionary and linked OKF knowledge bundle

Bead: eventing-kly.4

- [ ] 4.1 Create `.mission-control/dictionary/git-journal.ttl` defining SKOS concepts (`skos:prefLabel`, `skos:definition`, `skos:scopeNote`, `skos:related`) for all public `eventing-git` domain types and ports, aligned with `CONTEXT.md`. Verify Turtle syntax and complete coverage of `pkgs/eventing-git/core/pkg.generated.mbti`.
- [ ] 4.2 Create the linked OKF v0.3 knowledge bundle under `knowledge/` (`knowledge/index.md` and `knowledge/git-journal/*.md`) documenting the `eventing-git` vocabulary, backend seam, and four-journey roadmap with root-relative links. Verify `mission-control kb validate knowledge --strict` passes with zero errors and zero warnings and `mise run check` remains green without disturbing Telescope `site/` builds.

## Workflow follow-up

- Run `mise run check`, `mise run test:scripts`, `mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, and `mise run pack:ts` in `Strict` mode before opening each PR.
- Complete read-only code review (`.agents/skills/code-review/SKILL.md`), archive this change on the PR landing the last task group, close Beads with PR numbers and merge SHAs, and sync with `bd dolt pull && bd dolt push`.
