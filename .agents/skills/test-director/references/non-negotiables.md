# Non-negotiable rules (every mode)

These rules apply in `Strict`, `Focused`, and `Rapid Prototyping`. Never relax them for speed.

## 1. Real behavior and honest assertions

- Test observable behavior through public APIs and domain values.
- Never weaken, delete, skip, comment out, or fake an assertion to make a suite pass.
- Never claim work is done while any assertion fails or known behavior is broken.
- Inspect every snapshot diff before accepting it.

## 2. Clean compilation and canonical interfaces

- Every touched package compiles cleanly with warnings denied across all supported targets:
  ```shell
  mise exec -- moon check <path> --deny-warn --target all
  ```
- Do not add a `warnings` override in `moon.pkg` without a comment stating the reason and removal
  condition.
- Commit updated `pkg.generated.mbti` files. `mise run lint` runs `moon info` and fails when an
  interface file is untracked or changed and not staged.

## 3. Zero tests executed on a target leg is a failure

- `moon test` exits with `0` when a package has zero tests for a target, and workspace runs skip
  packages excluded by `supported_targets`. A leg with zero executed tests NEVER counts as a pass.
- Always verify the reported test count on every target (`wasm`, `wasm-gc`, `js`, `native`) is
  greater than zero for every package expected to run on that target.
- When adding a new package, suite, or storage adapter, verify it is discovered by `mise run test`
  (or its dedicated adapter/Docker task) and runs nonzero tests on every supported target.

## 4. EventStore Conformance Suite discipline

- Every `EventStore` implementation (Phase 1 in-memory store, Phase 2 SQLite store, Phase 3
  PostgreSQL store) MUST pass the identical shared `EventStore` conformance suite covering:
  - Stream append ordering and monotonic `StreamVersion` assignment
  - `ExpectedVersion` optimistic concurrency (`NoStream`, `Any`, `StreamExists`, `Exact`) and typed
    concurrency conflict errors
  - Forward and backward stream reads and pagination bounds
  - Global log (`GlobalPosition`) monotonic ordering and catch-up reads
  - Event envelope metadata preservation (event ID, type, schema version, timestamps, correlation,
    causation, custom metadata)
  - Projections/checkpoints and snapshot load/save semantics where supported by the contract
- Whenever a new store invariant or edge case is discovered, add it to the shared conformance suite
  so every backend verifies it—never only to one backend's private tests.

## 5. Docker and testcontainers skip rules

- Packages that start real containers (such as Phase 3 PostgreSQL tests using
  `moonrockz/testcontainers-postgres`) MUST:
  - Include the exact marker line `// Needs a Docker Engine` in `moon.pkg`
  - Restrict `supported_targets = "native"` with a comment explaining why
- `mise run test` skips packages with the Docker marker; dedicated Docker test tasks run them on
  `native`.
- When Docker is unavailable on a developer workstation, Docker tests MUST print an explicit skip
  notice (for example `skipped: Docker is not available`) and report the skip honestly in the test
  report—never silently claim Docker integration passed.
- When `EVENTING_REQUIRE_DOCKER=true` (as in CI Docker jobs), an unavailable Docker Engine MUST
  fail the test suite immediately.

## 6. Flaky tests are bugs

- A test that fails once and passes on retry is a bug in the code or test. Find the root cause.
- File a Beads issue (`bd`) before re-running. Never mask flakiness behind retries.
- Pass explicit `Clock` and `IdGenerator` values in pure tests; never rely on wall-clock sleeps for
  ordering.

## 7. Formatting, hooks, and isolation

- Run `mise run format` before committing MoonBit code.
- Never use `--no-verify`.
- Keep scenario state local to each test or moonspec `World`. Never leak state across tests or
  write credentials into fixtures or logs.
