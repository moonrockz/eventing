# Agent Instructions

This is a [MoonBit](https://docs.moonbitlang.com) monorepo for `moonrockz/eventing`: pure functional
Event Sourcing, Decider, View, Reactor, and EventStore primitives. Read [README.md](README.md) for
the roadmap, workspace layout, and current implementation status. Do not claim that scaffold modules
implement their documented contracts.

## Read on demand (progressive disclosure)

Keep context focused by reading these references when your task enters their area:

| When your task involves | Read |
| --- | --- |
| Writing, designing, or refactoring MoonBit code, tests, or `.mbtx` scripts | [CODING_STANDARDS.md](CODING_STANDARDS.md) |
| MoonBit syntax, `moon` and `moon ide` tooling, `.mbt.md` and `.mbtx` conventions | [.agents/skills/moonbit-agent-guide/SKILL.md](.agents/skills/moonbit-agent-guide/SKILL.md) |
| Planning or running tests, choosing verification modes, or checking suite catalogs | [.agents/skills/test-director/SKILL.md](.agents/skills/test-director/SKILL.md) |
| Reviewing a diff, branch, or pull request | [.agents/skills/code-review/SKILL.md](.agents/skills/code-review/SKILL.md) |
| OpenSpec changes, Beads tracking, PR landing, or release workflow | [CONTRIBUTING.md](CONTRIBUTING.md) |
| Preparing, validating, publishing, or troubleshooting a release | [.agents/skills/release-manager/SKILL.md](.agents/skills/release-manager/SKILL.md) |
| Event Sourcing and Decider domain terminology | [CONTEXT.md](CONTEXT.md) |
| Repository roadmap, layout, and setup commands | [README.md](README.md) |
| Acceptance, property-law, and conformance test layout | [tests/README.md](tests/README.md) |

The MoonBit guide is upstream text. When it and this repository disagree, this file and
`CODING_STANDARDS.md` win.

## Software Factory closed-loop workflow

Every non-trivial feature or public API change moves through one closed loop:

1. **Spec (`openspec-propose`):** Write `proposal.md` and EARS requirements (`specs/<capability>/spec.md`, uppercase `SHALL`, ASD-STE100 Simplified Technical English) under `openspec/changes/<change>/` using the `moonrockz-design` schema.
2. **Design (`design.md`):** Document architecture, invariants, domain types, target boundaries, and labeled decisions (`Owner` vs `Call`) in `design.md` (Markdown, NOT `design.html`). Validate with `mise run openspec:validate`.
3. **Beads (`bd`):** Create an owning epic for the change and one child bead per story-sized task group in `tasks.md` (`Bead:` line). Claim one bead with `bd update <id> --claim` before coding.
4. **Implementation:** Implement the claimed task group following [CODING_STANDARDS.md](CODING_STANDARDS.md). Keep `pkgs/eventing/` pure, zero-dependency, and four-target (`wasm`, `wasm-gc`, `js`, `native`). Tick completed items in `tasks.md` only after verification.
5. **Test Director (`.agents/skills/test-director/`):** Verify in **`Strict`** mode by default (`mise run check` plus `mise run test:scripts` and any area-specific or conformance checks). `Focused` and `Rapid Prototyping` modes are opt-in on an explicit user signal and MUST graduate to `Strict` before pushing, merging, or ticking tasks.
6. **Code Reviewer (`.agents/skills/code-review/`):** Run a read-only review against `CODING_STANDARDS.md`, `AGENTS.md`, and the OpenSpec change before opening or merging a PR. Fix all confirmed findings.
7. **CI (`ci-ok`):** Push to a branch, open a PR, and wait for the aggregate `ci-ok` check to pass. The PR landing the last task group archives the OpenSpec change (`openspec-archive-change`). After merge, close the beads with the PR number and merge SHA and run `bd dolt pull && bd dolt push`.
8. **Release (`.agents/skills/release-manager/`):** Only when authorized by the owner, run `mise run release:prepare -- X.Y.Z`, fill in release highlights, merge the release PR, and run `.github/workflows/release.yml` (`dry_run=true` then `dry_run=false`). Never publish from a workstation and never publish `0.0.0`.

## Toolchain and tasks

- `mise` pins every tool in `.config/mise/config.toml` (MoonBit `1.0.0-rc1+3c0520448`, OpenSpec `2.2.0`, `lefthook`, `yamllint`, `git-cliff`, `node`, `bun`, `zig`, `java`, `sbt`). Run `mise trust` and `mise install` once.
- Keep the MoonBit version and platform URLs in `.config/mise/config.toml` in sync with `tools/moonbit-core-pin.json` and `hustcer/setup-moonbit` in `.github/workflows/*.yml`.
- Expose automation as executable file tasks under `.config/mise/tasks/` calling MoonBit `.mbtx` scripts under `scripts/` through `moonx scripts/toolchain.mbtx scripts/<name>.mbtx`. Do not add `[tasks]` entries to `.config/mise/config.toml`.
- `moon.work` lists every workspace member. Libraries go under `pkgs/`; private host bridges go under `bindings/`; acceptance, law, and conformance suites go under `tests/`. The TypeScript/npm SDK workspace lives under `sdks/ts/` (`mise run build:ts`, `mise run lint:ts`, `mise run test:ts`, `mise run pack:ts`), and the cross-compiled Scala 3 SDK workspace (`io.github.moonrockz.eventing`) lives under `sdks/scala/` (`mise run build:scala`, `mise run lint:scala`, `mise run test:scala`, `mise run pack:scala`).
- Install git hooks with `mise run hooks:install` (`lefthook.yml`). Pre-commit runs `mise run lint:moonbit -- --staged`; pre-push runs `lint`, `validate`, and `test`.

## Coding standards summary

All architecture, domain modeling, error handling, testing, and `.mbtx` rules live in
[CODING_STANDARDS.md](CODING_STANDARDS.md). Read it before designing or writing code.

- **Functional core, imperative shell:** Put Deciders, Views, Reactors, stream/version rules, codecs, upcasters, and projection logic in pure functions. Pass clocks (`Clock`), ID generators (`IdGenerator`), randomness, and I/O explicitly.
- **Domain Modeling Made Functional:** No primitive obsession. Parse, do not validate. Make invalid states unrepresentable with private fields, smart constructors (`fn Foo::Foo(...) -> Foo raise FooError`), typed `suberror` values, discriminated unions (`enum`), and typestate. Keep serializable wire/storage DTOs separate from domain types.
- **Immutability:** Public values are immutable through their entire value graph; never leak mutable `Array` or `Map` aliases.
- **Four-target pure core vs target-gated adapters:** `pkgs/eventing/` (`moonrockz/eventing`) has zero external dependencies (MoonBit core only) and must build and test on `wasm`, `wasm-gc`, `js`, and `native`. Database adapter modules (`moonrockz/eventing-sqlite`, `moonrockz/eventing-postgres`) live in separate opt-in modules with explicit target restrictions documented in `moon.pkg`.
- **Canonical interfaces:** Commit every package's `pkg.generated.mbti`. `mise run lint` runs `moon info` and fails when an interface file is untracked or stale.

## Verification modes

The full testing policy lives in [.agents/skills/test-director/SKILL.md](.agents/skills/test-director/SKILL.md).

- **`Strict` (default):** Always active unless the user explicitly opts out. Runs `mise run check` (`lint`, `validate`, `test` across `wasm`, `wasm-gc`, `js`, `native`, and `build`), `mise run test:scripts`, and any required conformance or Docker checks. Zero tests executed on a target leg is a failure.
- **`Focused` (opt-in):** Only on an explicit user signal naming a capability. Runs full unit, boundary, law, and acceptance rigor for that capability; defers full workspace checks until graduation to `Strict`.
- **`Rapid Prototyping` (opt-in):** Only on an explicit user signal. Runs a fast inner loop on one slice and target; MUST graduate to `Strict` before pushing, merging, or ticking tasks.

A flaky test is a bug. File a bead and fix the root cause instead of re-running.

## CI checks and commits

- `ci-ok` is the sole aggregate check required for merging into `main`. Add every new job in `.github/workflows/ci.yml` to `needs` of `ci-ok`.
- Run `mise run format` before committing MoonBit code.
- Use Conventional Commits in plain English, with no AI attribution and no `Co-Authored-By` lines.
- Never use `--no-verify`.
- Do not merge with failed or pending required checks.

## Working documents (`.dev/`)

`.dev/` is a gitignored scratch area for AI-assisted work: design notes, plans, scratch scripts, and
temporary outputs. Never stage or commit anything under `.dev/`, and never place working plans under
`docs/`.

- Scratch specs: `.dev/docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md`
- Scratch plans: `.dev/docs/superpowers/plans/YYYY-MM-DD-<topic>-plan.md`
- Scratch scripts and outputs: `.dev/scripts/`, `.dev/out/`

When working on an OpenSpec change, the change's `specs/`, `design.md`, and `tasks.md` win over any
scratch plan in `.dev/`.

## OpenSpec (`moonrockz-design`) and Beads (`bd`)

- `openspec/` holds committed specifications (`openspec/specs/`), change proposals (`openspec/changes/`), and the `moonrockz-design` schema (`openspec/schemas/moonrockz-design/`, which uses `design.md`, NOT `design.html`).
- Run `mise run openspec:setup` to verify the schema and regenerate OpenSpec skills; never hand-edit generated `openspec-*` skill files.
- Run `mise run openspec:validate` (or `mise run validate:openspec`) after editing anything under `openspec/`.
- Beads tracks all implementation work (`bd init -p eventing`). Sync with `git+https://github.com/moonrockz/eventing.git` (`refs/dolt/data`) using `bd dolt pull` and `bd dolt push`.
- Fresh clone: `bd bootstrap`. Common commands: `bd ready`, `bd show <id>`, `bd update <id> --claim`, `bd close <id>`.

## Multi-agent skills and wrappers

Canonical skills live under `.agents/skills/` as the single source of truth. Every per-tool agent
definition and skill file below is a thin pointer to `.agents/skills/` with no duplicated rules.
Change rules only in `CODING_STANDARDS.md`, `AGENTS.md`, or `.agents/skills/`.

| Agent | Code reviewer | Test director | OpenSpec / other skills |
| --- | --- | --- | --- |
| Antigravity | `.agents/skills/code-review/SKILL.md` | `.agents/skills/test-director/SKILL.md` | `.agents/skills/` |
| Claude Code | `.claude/agents/code-reviewer.md` | `.claude/agents/test-director.md` | `.claude/skills/` |
| Codex | `.codex/agents/code-reviewer.toml` | `.codex/agents/test-director.toml` | `.agents/skills/` |
| Cursor | `.cursor/agents/code-reviewer.md` | `.cursor/agents/test-director.md` | `.cursor/skills/` |
| GitHub Copilot | `.github/agents/code-reviewer.agent.md` | `.github/agents/test-director.agent.md` | `.github/agents/openspec.agent.md`, `.github/skills/` |
| Gemini CLI | `.gemini/skills/code-review/SKILL.md` | `.gemini/skills/test-director/SKILL.md` | `.gemini/skills/` |
| Grok Build | `.grok/skills/code-review/SKILL.md` | `.grok/skills/test-director/SKILL.md` | `.grok/skills/` |
| OpenCode | `.opencode/agents/code-reviewer.md` | `.opencode/agents/test-director.md` | `.opencode/skills/` |

The GitHub Copilot coding agent installs the pinned toolchain via
