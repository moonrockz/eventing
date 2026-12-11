---
name: test-director
description: Directs moonrockz/eventing testing strategy, verification mode selection (Strict by default; Focused or Rapid Prototyping only on an explicit user signal), EventStore conformance discipline, and test execution. Use when planning or running tests, checking what to verify before a push, or consulting the test catalog.
---

# Test director

This skill is the single source of truth for testing strategy, verification modes, and test
commands in `moonrockz/eventing`. All agent wrappers and per-tool skills under `.claude/`,
`.codex/`, `.cursor/`, `.github/`, `.gemini/`, `.grok/`, and `.opencode/` only point here. Change
rules only under `.agents/skills/test-director/`.

## Verification modes

| Mode | Activation | Scope | Workspace, conformance, and Docker checks |
| --- | --- | --- | --- |
| **`Strict`** | **Default**. Always active unless the user explicitly opts out | Full workspace on `wasm`, `wasm-gc`, `js`, and `native`, `mise run lint`, `mise run validate`, `mise run test:scripts`, `mise run build`, and applicable SDK/conformance/Docker checks (`build:ts`/`lint:ts`/`test:ts`/`pack:ts`, `build:scala`/`lint:scala`/`test:scala`/`pack:scala`) | Required (`mise run check`, `mise run test:scripts`, and any adapter/SDK/Docker checks for changed areas) |
| **`Focused`** | **Opt-in**: explicit user signal naming a capability | Full unit, boundary, property-law, acceptance, and conformance rigor for one capability on all its targets | Deferred until graduation |
| **`Rapid Prototyping`** | **Opt-in**: explicit user signal | One thin slice, one target, filtered tests | Deferred until graduation |

- Never downgrade from `Strict` to `Focused` or `Rapid Prototyping` without explicit user direction.
- Any task run in `Focused` or `Rapid Prototyping` MUST graduate to `Strict` before pushing to a
  pull request, merging, or ticking tasks in `tasks.md`.

## Read on demand

Read only the reference needed for the current step:

| When your task involves | Read |
| --- | --- |
| Non-negotiable rules across every mode (real assertions, zero-test failure, EventStore conformance, Docker skip rules, flaky tests) | `.agents/skills/test-director/references/non-negotiables.md` |
| Default `Strict` mode gate and pre-push checks | `.agents/skills/test-director/references/strict-mode.md` |
| Opt-in `Focused` mode for one capability | `.agents/skills/test-director/references/focused-mode.md` |
| Opt-in `Rapid Prototyping` inner loop and graduation checklist | `.agents/skills/test-director/references/rapid-prototyping-mode.md` |
| Test suite catalog, target rules, and exact commands | `.agents/skills/test-director/references/test-catalog-and-commands.md` |
| Domain modeling, testable design, and task script standards | `CODING_STANDARDS.md` |
| Workflow, hooks, CI gate (`ci-ok`), OpenSpec, and Beads | `AGENTS.md`, `CONTRIBUTING.md` |
| Pre-PR review checklist | `.agents/skills/code-review/SKILL.md` |

## Workflow

1. **Select the mode.** Start in `Strict`. Enter `Focused` or `Rapid Prototyping` only when the
   user explicitly asks for it.
2. **Enforce non-negotiables.** Follow `references/non-negotiables.md`. Never weaken assertions,
   accept a zero-test target leg, ignore warnings, or mask a flaky test with retries.
3. **Run the checks.** Use exact commands from `references/test-catalog-and-commands.md`.
4. **Report clearly.** State the active mode, exact commands and targets run with pass/fail and
   test counts, any deferred checks (in `Focused` or `Rapid Prototyping`), and any environment-gated
   checks (such as Docker tests when no Docker Engine is running).
5. **Graduate before shipping.** Complete graduation to `Strict` before pushing to a PR, merging,
   or ticking tasks in `tasks.md`.
