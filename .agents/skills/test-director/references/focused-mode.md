# Focused mode (opt-in, one capability)

`Focused` mode sits between `Rapid Prototyping` and `Strict`. Use it to build or harden one
capability with full unit, boundary, property-law, acceptance, and conformance rigor on all targets
of that capability, while deferring full-workspace checks until graduation.

All rules in `.agents/skills/test-director/references/non-negotiables.md` apply.

## Entry rule

Enter `Focused` mode ONLY when the user explicitly requests it and names (or confirms) the
capability. Examples:

- "focused mode on the decider core"
- "test only eventing-sqlite for now"

Never infer `Focused` mode from task size or time pressure. Without an explicit user signal, stay
in `Strict`.

## Checks in Focused mode

For the named capability:

1. `mise exec -- moon check <pkg> --deny-warn --target all`
2. Run all unit tests, boundary tests, `tests/<area>-laws`, `tests/<area>-acceptance`, and
   `tests/<area>-conformance` suites across every target supported by that capability (`wasm`,
   `wasm-gc`, `js`, `native` for pure core; documented targets for adapters).
3. Verify nonzero test counts on every target leg.
4. Run scoped validators when touched: `mise run openspec:validate` for `openspec/`,
   `mise run test:scripts -- <name>.mbtx` for scripts.

## What to report

In every `Focused` status report, state:

1. **Mode:** `Focused`
2. **Capability:** packages and suites in scope
3. **Checks run:** exact commands, targets, results, and test counts
4. **Checks deferred:** workspace checks (`mise run check`, unrelated suites, Docker checks) deferred
   until graduation

## Graduation checklist (`Focused` to `Strict`)

Complete before pushing to a PR, merging, or ticking tasks in `tasks.md`:

- [ ] Run `mise run format`
- [ ] Pass `mise run lint` (including staged `pkg.generated.mbti` updates)
- [ ] Pass `mise run validate`
- [ ] Pass `mise run check` (with nonzero tests on every target)
- [ ] Pass `mise run test:scripts`
- [ ] Pass any applicable Docker/testcontainers integration checks (or explicitly note local gap)
- [ ] Review diff against `.agents/skills/code-review/SKILL.md`
- [ ] Report graduation to `Strict`
