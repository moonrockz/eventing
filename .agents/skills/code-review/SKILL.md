---
name: code-review
description: Review a moonrockz/eventing diff, branch, or pull request against AGENTS.md and CODING_STANDARDS.md. Checks domain types (no primitive obsession; parse, do not validate; smart constructors), pure functional core and zero-dependency rules, target gates, EventStore conformance, OpenSpec agreement, warnings, and generated interfaces. Reports findings and does not edit files.
---

# Code review

Use this skill to review a change to `moonrockz/eventing`, a MoonBit Event Sourcing library
workspace. The review does not edit files. It reports concrete, actionable findings.

This file is the single checklist for every agent tool. The agent wrappers and per-tool skills
under `.claude/`, `.codex/`, `.cursor/`, `.github/`, `.gemini/`, `.grok/`, and `.opencode/` only
point here. Change review rules here, not in a wrapper.

## Start

1. Read `AGENTS.md`, `CODING_STANDARDS.md`, and `CONTRIBUTING.md`. When this file and one of them
   disagree, those documents win.
2. Identify the change. Use the target the caller gives, or review `git diff origin/main...HEAD`
   and any uncommitted changes.
3. When the change belongs to an OpenSpec change, read `proposal.md`, `design.md`, `tasks.md`, and
   the spec deltas under `openspec/changes/<name>/`.
4. Read full changed files, not only diff hunks, before reporting a finding.

Use the compiler for mechanical checks (`moon check --deny-warn --target all`, `moon test`,
`mise run openspec:validate`). Do not run commands that modify the repository, push, or alter
Beads state.

## Checklist

### Domain types (highest priority)

The core practice: no primitive obsession; parse, do not validate; make invalid states
unrepresentable.

- A public function, field, or constructor taking or holding a raw `String`, `Int`, `Int64`,
  `Array`, or `Map` for a value with rules. Watch for names like `stream_id`, `category`,
  `version`, `expected_version`, `position`, `event_id`, `event_type`, `schema_version`,
  `correlation_id`, `causation_id`, `projection`, `batch_size`, `limit`, `code`, or `path`.
- A `pub(all)` struct, public tuple struct, or public fields that let a caller bypass invariants.
- A missing smart constructor (`fn Foo::Foo(...) -> Foo raise FooError`) or private-field bypass.
- Boolean validation (`is_valid_*`, `validate_*`), repeated `is_empty()` / `trim()` checks deep in
  the core, or raw values carried past the parsing boundary.
- A string or integer code where an algebraic `enum` fits (for example `ExpectedVersion`,
  `ReadDirection`, `AppendResult`).
- A parse error that is not a typed `suberror` naming the input and violated rule.
- Missing boundary tests on both sides of each smart constructor rule.

### Purity, zero-dependency core, and target boundaries

- Any external dependency added to `pkgs/eventing/moon.mod`. `moonrockz/eventing` MUST keep zero
  external dependencies (MoonBit core only).
- Any I/O, hidden clock read, global mutable state, or implicit randomness inside `pkgs/eventing/`
  or inside Decider, View, Reactor, Upcaster, or Codec core logic. Clocks (`Clock`), ID generators
  (`IdGenerator`), and I/O must be explicit inputs.
- Core library code in `pkgs/eventing/` that does not build and test on all four targets (`wasm`,
  `wasm-gc`, `js`, `native`).
- Target-gated storage adapter code (`eventing-sqlite`, `eventing-postgres`) that mixes native
  driver I/O into four-target pure packages or omits a comment explaining `supported_targets` in
  `moon.pkg`.
- Mutable `Array` or `Map` aliases leaking across public APIs, or mutating builders instead of
  returning new immutable values.
- Serializable wire/storage DTOs conflated with core domain types, or persisted derived fields
  that can contradict the event log.
- Flat structs with nullable fields or boolean flag combinations where a discriminated union or
  typestate (such as `PendingEvent` vs `RecordedEvent`) prevents invalid states.

### Testability, conformance, and laws

- A weakened, deleted, skipped, or commented-out assertion, or an unexplained snapshot change.
- A spec scenario without a test, or a test poking internals instead of public APIs.
- A new `EventStore` implementation that does not pass the shared `EventStore` conformance suite,
  or a store behavior added to only one backend's tests instead of the shared conformance suite.
- A new codec, upcaster, parser, or Decider/View algebra without property-based laws under
  `tests/<area>-laws/` using explicit seeds, case counts, and size limits.
- A target leg that can pass with zero tests executed.
- A Docker/testcontainers test missing `// Needs a Docker Engine` or `supported_targets = "native"`,
  or silently passing when Docker is unavailable instead of reporting an explicit skip (or failing
  under `EVENTING_REQUIRE_DOCKER=true`).
- A pull request reporting `Focused` or `Rapid Prototyping` verification without graduating to
  `Strict` (`.agents/skills/test-director/SKILL.md`).

### Task scripts and mise tasks

- A `[tasks]` entry added to `.config/mise/config.toml` instead of a file task under
  `.config/mise/tasks/`.
- A file task calling `moonx` directly instead of `exec moonx scripts/toolchain.mbtx ...`.
- Shell or Python logic where a cross-platform MoonBit `.mbtx` script belongs.
- A `.mbtx` script with unpinned imports, a shebang line, raw error printing without nonzero exit,
  or missing tests under `mise run test:scripts`.

### Public API, interfaces, and warnings

- A changed public API without an updated `pkg.generated.mbti`.
- A public item missing a doc comment, or a doc comment that disagrees with behavior.
- A `warnings` override in `moon.pkg` without a comment stating the reason and removal condition.
- Error matching on message strings, or `abort`/`panic` reachable from caller or external input.

### Specs, docs, commits, and CI

- Behavior, public API, or requirement changes without an OpenSpec change using `moonrockz-design`
  (`design.md`, NOT `design.html`).
- A ticked item in `tasks.md` whose implementation or test is missing.
- Files under `.dev/` staged or committed.
- Non-ASD-STE100 documentation, or uncompiled code examples in package READMEs (examples belong in
  `mbt check` fences inside `README.mbt.md`).
- Non-Conventional Commit messages, AI attribution lines, or `--no-verify` usage.
- A new job in `.github/workflows/ci.yml` missing from `needs` of `ci-ok`.

## Report

List findings in order of severity. For each finding provide:

- `path:line`
- The violated rule from this checklist, `CODING_STANDARDS.md`, or `AGENTS.md`
- One-sentence description of the problem and a concrete failure or misuse case
- The recommended fix (for example, the domain type and smart constructor to introduce)

Mark each finding as **confirmed** (verified by reading code or running checks) or **question**
(needs author intent). Omit praise and style trivia checked by the formatter or linter. If no
issues are found, state so in one line.
