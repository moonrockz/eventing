# Strict mode (default)

`Strict` mode is always active unless the user explicitly selects `Focused` or `Rapid Prototyping`.
Every pull request, merge, and ticked OpenSpec task requires passing `Strict` mode.

All rules in `.agents/skills/test-director/references/non-negotiables.md` apply.

## Required test layers

For every non-trivial behavior change, verify all applicable layers:

1. **Smart constructor & unit tests:** Beside the package in `pkgs/<module>/`. Cover every rule
   and boundary value on both sides of the limit.
2. **Property-based laws:** Under `tests/<area>-laws/` with explicit seeds, case counts, and size
   limits across all four targets (`wasm`, `wasm-gc`, `js`, `native`).
3. **Acceptance tests:** Gherkin scenarios under `tests/<area>-acceptance/` using
   `moonrockz/moonspec` and `moonrockz/expect`.
4. **EventStore conformance suite:** Under `tests/<area>-conformance/` executed against every
   applicable `EventStore` implementation.
5. **Task script tests:** Under `scripts/` whenever any `.mbtx` script or mise task changes.

## Full pre-push gate

Run these commands from the repository root:

```shell
mise run format
mise run check
mise run test:scripts
```

What `mise run check` covers:

1. `mise run lint` — `yamllint --strict`, `moon fmt --check` (workspace + `scripts/*.mbtx`),
   `moon check --deny-warn --target all`, and `moon info` (`pkg.generated.mbti` freshness).
2. `mise run validate` — `validate:packages`, `validate:versions`, and `validate:openspec`
   (`openspec schema validate moonrockz-design` + `openspec validate --all --strict`).
3. `mise run test` — runs all non-Docker workspace test packages on `wasm`, `wasm-gc`, `js`, and
   `native`. Verify nonzero test counts on every target leg.
4. `mise run build` — builds all workspace members on `wasm`, `wasm-gc`, `js`, and `native`
   (`--release`).

## Additional checks when applicable

- When `openspec/` changes: run `mise run openspec:validate` (included in `validate`).
- When storage adapters with Docker/testcontainers tests exist and are touched (Phase 3+): run the
  Docker test task on `native` with a running Docker Engine, or explicitly report why Docker was
  unavailable locally while verifying CI runs it with `EVENTING_REQUIRE_DOCKER=true`.
- Confirm `pkgs/eventing/moon.mod` retains zero external dependencies.

## Report format

In `Strict` mode, report:

1. **Mode:** `Strict`
2. **Commands run:** exact commands, targets, pass/fail status, and test counts observed
3. **Environment gaps (if any):** any check not executable locally (for example Windows native or
   Docker when unavailable)
