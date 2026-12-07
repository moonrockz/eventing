# Coding Standards

These standards apply to all MoonBit libraries, storage adapters, tests, and task scripts in
`moonrockz/eventing`. This file is the single reference for how code is modeled, written, tested,
and reviewed. [AGENTS.md](AGENTS.md) describes the workflow and points here.

The automated and human review checklist that enforces these rules lives in
[.agents/skills/code-review/SKILL.md](.agents/skills/code-review/SKILL.md). The testing workflow
lives in [.agents/skills/test-director/SKILL.md](.agents/skills/test-director/SKILL.md).

## 1. Functional Core, Imperative Shell

- Put domain rules, Deciders, Views, Reactors, stream and version algebra, event envelope
  invariants, codecs, upcasters, and projection fold logic in pure functions. Keep I/O, databases,
  file systems, network calls, clocks, ID generators, and orchestration in a thin imperative shell.
- Pass all dependencies and inputs explicitly, including `Clock`, `IdGenerator`, randomness, and
  environment configuration. Domain code must never read hidden global or process state.
- Return values, domain events, or command lists from the core for the shell to persist or execute.
- Keep I/O strictly inside boundary packages:
  - `scripts/` (`.mbtx` task scripts)
  - Separate opt-in storage adapter modules (Phase 2 `moonrockz/eventing-sqlite`, Phase 3
    `moonrockz/eventing-postgres`)
  - `tests/` (harness setup and Docker/testcontainers integration suites)
- Local mutation is allowed inside a function implementation for performance. Keep mutation
  encapsulated, prevent mutable aliases from escaping, and preserve the observable behavior and
  invariants of the functional API.

## 2. Domain Modeling Made Functional

Apply *Domain Modeling Made Functional* (DMMF). No primitive obsession. Parse, do not validate. Make
invalid states unrepresentable. These rules come before convenience, and the `code-reviewer` agents
check them first.

### Domain types and smart constructors

- When a value has rules, create a dedicated type for it. Do not pass a raw `String`, `Int`,
  `Int64`, `Array`, or `Map` for it. Examples in Eventing: `StreamId`, `StreamCategory`,
  `StreamVersion`, `GlobalPosition`, `EventId`, `EventType`, `SchemaVersion`, `CorrelationId`,
  `CausationId`, `ProjectionName`, `SnapshotVersion`, `BatchSize`, and `ExitCode`.
- Keep fields private and expose one smart constructor using MoonBit's custom constructor style,
  for example:
  ```moonbit
  pub fn StreamId::StreamId(text : String) -> StreamId raise StreamIdError
  ```
  Do not use a `pub(all)` struct or a public tuple struct for a value that has rules.
- Parse once at the boundary where raw input enters. After parsing, pass the domain type everywhere
  and do not repeat the same rule checks deeper in the core.
- Avoid `is_valid_*` or `validate_*` boolean helpers in place of parsing into a domain type.
- Report every parse failure with a typed `suberror` that names the input and the rule it broke.
- When a value is valid by construction, provide a non-failing constructor, such as a constant
  (`StreamVersion::first()`) or a total derivation from another valid domain type.
- Free text or opaque payloads that truly have no structural rules may stay `String` or `Bytes`.
  Document that choice in the doc comment when it is not obvious.

### Discriminated unions and typestate

- Represent domain alternatives with discriminated unions (`enum` with variant payloads) instead of
  flat structs with nullable fields or boolean flags. Examples: `ExpectedVersion` (`NoStream`,
  `Any`, `StreamExists`, `Exact(StreamVersion)`), `ReadDirection` (`Forward`, `Backward`),
  `AppendResult`, and `ProjectionStatus`. Handle alternatives with exhaustive pattern matching.
- Use an `enum` for a fixed closed set of cases rather than a string or integer code. Use validated
  open identifier types for open-ended axes.
- Use typestate when operations depend on lifecycle or ordering (for example, an unrecorded
  `PendingEvent` vs a persisted `RecordedEvent` carrying `StreamVersion` and `GlobalPosition`).
  Give each state a distinct type and expose only valid transitions so the compiler enforces
  operation order without runtime guards.

### Boundary DTOs vs. core business models

- Keep serializable wire DTOs and persistence row/record DTOs distinct from core domain types when
  their representations or invariants differ.
- Core domain types must not leak SQL schemas, wire encodings, or storage assumptions. Connect
  boundary DTOs and core types through explicit `EventCodec`, `Upcaster`, and `to_domain` /
  `from_domain` functions.
- Never persist redundant derived fields that can contradict the source of truth in the event log.

### Open-closed extensibility

- Model pluggable store backends, codecs, upcasters, projections, and checkpoint stores with open
  traits (`pub(open) trait`) or first-class functional values rather than closed `match` statements
  over hardcoded backend names.
- Provide small functional adapters where helpful for composition and deterministic testing.

### Immutability

- Protect immutability through the entire value graph. Do not expose mutable `Array`, `Map`, or
  other aliases that allow callers to invalidate a domain value after construction.
- Use `ReadOnlyArray`, immutable views, or defensive copies at API boundaries.
- Express state changes as explicit transitions that return new values and leave earlier values
  unchanged.

## 3. Target Boundaries and Module Purity

- **Four-target pure core (`pkgs/eventing/`):** `moonrockz/eventing` has **zero external
  dependencies** (MoonBit core only) and MUST build and test on all four targets: `wasm`,
  `wasm-gc`, `js`, and `native`. Never add third-party or native-only dependencies to
  `pkgs/eventing/moon.mod`.
- **Target-gated database adapter modules:** Storage adapters such as `moonrockz/eventing-sqlite`
  (Phase 2) and `moonrockz/eventing-postgres` (Phase 3) live in their own workspace modules under
  `pkgs/`. Keep their pure SQL/request/codec types on all four targets when practical, and isolate
  driver or native I/O packages behind explicit `supported_targets` with a comment in `moon.pkg`
  stating the reason.
- **Per-target code:** Use `options(targets: ...)` or `#cfg` attributes when per-target code is
  required.

## 4. MoonBit Language and Module Conventions

- **Constructors:** Use MoonBit's custom constructor functions for APIs we own
  (`fn Foo::Foo(...) -> Foo` or `fn Foo::Foo(...) -> Foo raise FooError`) instead of `::new`. Call
  them as `Foo(...)` or `Foo::Foo(...)` when qualification is needed. Use dependency APIs as
  provided.
- **Errors:** Use typed `suberror` values. Never match on error message text, and never call
  `abort` or `panic` for a fault that caller or external input can trigger.
- **Public APIs and docs:** Give every public item a doc comment that agrees with its behavior.
  Write documentation, comments, specs, and commit messages in ASD-STE100 Simplified Technical
  English. Put runnable package examples in `mbt check` fences inside `README.mbt.md`.
- **Canonical interfaces:** Commit the `pkg.generated.mbti` file of every package. `mise run lint`
  runs `moon info` and fails when an interface file is new or changed and not staged.
- **Warnings:** Do not add a `warnings` override in `moon.pkg` without a comment stating the reason
  and the condition to remove it. Keep overrides as narrow as possible.
- **Formatting and checks:** Run `mise run format` before committing MoonBit code. `mise run lint`
  (`moon fmt --check`, `moon check --deny-warn --target all`, `moon info`) and `mise run validate`
  must pass.

## 5. Task Scripts (`.mbtx`)

Write task and automation scripts in MoonBit as standalone `.mbtx` files under `scripts/`, not as
bash or PowerShell. One script works on every platform and uses the mise-pinned toolchain.

- Expose each task as an executable file task under `.config/mise/tasks/` invoking
  `exec moonx scripts/toolchain.mbtx scripts/<name>.mbtx "$@"`. Do not declare `[tasks]` in
  `.config/mise/config.toml`.
- Put the `import { ... }` block in frontmatter between two `----` lines at the start of the file,
  and place the doc comment after it (required to avoid compiler errors under `--deny-warn`).
- Do not put a shebang line in a `.mbtx` file.
- Pin the version of each import (for example, `"moonbitlang/async@0.22.11/process"`). Use
  `moonbitlang/async` for processes, files, and stdio; use `moonbitlang/core/env` for arguments,
  environment variables, and exit codes.
- `@env.args()[0]` is the script binary; task arguments start at index 1 (`mise run task -- arg`).
- Parse arguments into typed values, reject unknown arguments with a usage error, and exit with `1`
  for failure or `2` for usage error (never print an error and exit `0`).
- Add unit or Gherkin feature tests for every script and run `mise run test:scripts`.

## 6. Testing: Unit, Property Laws, Acceptance, and Conformance

- **Unit and smart-constructor tests:** Keep focused unit and regression tests beside each
  package. Test every rule of a smart constructor with boundary values on each side of the limit.
- **Assertions:** Use `moonrockz/expect` in `tests/`. Group related independent assertions with
  `expect_all` and `s.expect` so one failure does not hide others. Keep prerequisite checks outside
  the soft assertion group.
- **Property-based laws (`tests/<area>-laws/`):** Establish algebraic laws for Deciders, Views,
  Reactors, codecs, upcasters, and parsers using `moonrockz/expect`'s `for_all` and MoonBit
  QuickCheck. Generate valid domain inputs by construction, supply shrinkers that preserve validity,
  and set explicit seeds, case counts, and size limits so failures are reproducible across all four
  targets.
- **Acceptance tests (`tests/<area>-acceptance/`):** Write Gherkin acceptance tests with
  `moonrockz/moonspec`. Exercise public APIs, describe observable behavior, and keep scenario state
  local to each `World`.
- **EventStore Conformance Suite (`tests/<area>-conformance/`):** Define one shared contract suite
  covering append ordering, `ExpectedVersion` optimistic concurrency, stream reads, global log
  reads, subscriptions/checkpoints, snapshots, and error semantics. Every `EventStore`
  implementation (in-memory, SQLite, PostgreSQL) MUST pass the identical conformance suite.
- **Docker/testcontainers tests:** Packages that start real containers (such as PostgreSQL tests)
  must declare `// Needs a Docker Engine` and `supported_targets = "native"` in `moon.pkg`. When
  Docker is unavailable locally, print an explicit skip rather than passing silently; when
  `EVENTING_REQUIRE_DOCKER=true` (as in CI), fail instead.
- **Zero tests is a failure:** Never accept a target leg that ran zero tests as passing.

## 7. Standards Enforcement

Every change is reviewed against this document and [AGENTS.md](AGENTS.md) before opening or merging
a pull request using the single shared checklist in
[.agents/skills/code-review/SKILL.md](.agents/skills/code-review/SKILL.md).
