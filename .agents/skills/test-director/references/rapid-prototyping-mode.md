# Rapid Prototyping mode (opt-in, fast inner loop)

`Rapid Prototyping` mode is a tight inner loop for exploring a design, spiking a tracer bullet, or
iterating on one package on one target.

All rules in `.agents/skills/test-director/references/non-negotiables.md` apply.

## Entry rule

Enter `Rapid Prototyping` ONLY on an explicit user signal (for example "rapid prototyping mode" or
"quick inner loop on native only while we explore"). Never infer it silently.

## Inner-loop commands

```shell
mise exec -- moon check <package> --deny-warn --target <target>
mise exec -- moon test <package> --target <target> -f "<filter>"
```

Verify the filtered run executes at least one test (`> 0`).

## What to report

In every `Rapid Prototyping` status report, state:

1. **Mode:** `Rapid Prototyping`
2. **Slice:** package, target, and filter under iteration
3. **Checks run:** exact command, result, and test count
4. **Checks deferred:** remaining targets, laws, acceptance, conformance, lint, validate, and builds

## Graduation checklist (`Rapid Prototyping` to `Strict`)

Complete before pushing to a PR, merging, or ticking tasks in `tasks.md`:

- [ ] Expand unit tests to cover all smart constructor boundaries and error cases
- [ ] Add or update property-based laws (`tests/<area>-laws/`), Gherkin acceptance tests
      (`tests/<area>-acceptance/`), and `EventStore` conformance tests (`tests/<area>-conformance/`)
- [ ] Run `mise run format`
- [ ] Pass `mise run check` across all four targets (`wasm`, `wasm-gc`, `js`, `native`)
- [ ] Pass `mise run test:scripts`
- [ ] Review the full diff against `.agents/skills/code-review/SKILL.md`
- [ ] Report graduation to `Strict`
