# Eventing for MoonBit

Pure functional Event Sourcing, Decider, View, Reactor, and EventStore primitives for
[MoonBit](https://docs.moonbitlang.com), designed for strict domain modeling, deterministic testing,
and multi-target portability.

> **Status:** `0.0.0` unpublished workspace scaffold. Implementation is tracked through OpenSpec
> (`openspec/`) and Beads (`bd`).

## Vision

Eventing separates pure domain logic from storage and infrastructure:

- **Zero-dependency functional core (`moonrockz/eventing`):** Deciders, Views, Reactors, typed
  stream and version primitives, optimistic concurrency, event envelopes, codecs, upcasters,
  projections, checkpoints, snapshots, an in-memory event store, and a Given-When-Then BDD
  specification kit. Built with MoonBit core only, compiling and testing on `wasm`, `wasm-gc`, `js`,
  and `native`.
- **Shared EventStore conformance:** Every storage backend passes the same contract suite so domain
  code behaves identically across in-memory tests and durable databases.
- **Opt-in, target-gated storage adapters:** Database modules live in separate packages with
  explicit target boundaries so pure libraries never pull in native or database dependencies.

## Roadmap

| Phase | Scope | Target modules |
| --- | --- | --- |
| **Phase 1** | Pure core (`Decider`, `View`, `Reactor`, stream and version domain types, optimistic concurrency, `EventEnvelope`, `EventCodec`, `Upcaster`, `Projection`, `Checkpoint`, `Snapshot`), in-memory `EventStore`, Given-When-Then BDD kit, and the shared `EventStore` conformance suite | `moonrockz/eventing` (all four targets, zero external dependencies) |
| **Phase 2** | Durable embedded SQLite event store and projection checkpoint storage passing the shared `EventStore` conformance suite | `moonrockz/eventing-sqlite` (opt-in, target-gated) |
| **Phase 3** | Marten-inspired PostgreSQL event store, document/projection storage, and async daemon primitives verified against real PostgreSQL with `moonrockz/testcontainers-postgres` | `moonrockz/eventing-postgres` (opt-in, target-gated) |
| **Phase 4** | Optional hosting, actor, mediator, and configuration bridge module developed in `moonrockz/moon-lander` | `moonrockz/moon-lander-eventing` (in `moon-lander`) |

## Workspace layout

| Path | Module | Purpose |
| --- | --- | --- |
| `.` | `moonrockz/eventing-workspace` | Private workspace root (`moon.work`) |
| `pkgs/eventing` | `moonrockz/eventing` | Pure four-target core library (zero external dependencies) |
| `tests` | `moonrockz/eventing-tests` | Private acceptance, property-law, and conformance suites |
| `openspec/` | — | Committed specifications (`openspec/specs/`), change proposals (`openspec/changes/`), and the `moonrockz-design` schema |
| `scripts/` | — | Cross-platform MoonBit `.mbtx` task scripts |

## Development setup

This repository pins all tools in `.config/mise/config.toml` via [mise](https://mise.jdx.dev/).

```shell
mise trust
mise install
mise run hooks:install
```

If you install the pinned MoonBit toolchain manually outside `mise install`, complete the core
library and `moonx` with the official installer:

```shell
curl -fsSL https://cli.moonbitlang.com/install/unix.sh | MOON_HOME="$(mise where http:moonbit)" bash -s -- "$(mise current http:moonbit)"
```

On Windows, run `tools/bootstrap-moonbit-windows.ps1` with `MISE_TOOL_INSTALL_PATH` set to the
pinned toolchain directory.

## Common commands

```shell
mise run format              # Format MoonBit packages and task scripts
mise run lint                # Lint YAML, formatting, moon check --deny-warn --target all, and pkg.generated.mbti
mise run validate            # Validate packages, shared versions, and OpenSpec
mise run test                # Run tests across wasm, wasm-gc, js, and native
mise run test:scripts        # Run task script unit and feature tests
mise run build               # Build all workspace members across all four targets
mise run check               # Run the full local gate: lint, validate, test, build
mise run openspec:setup      # Validate the moonrockz-design schema and regenerate OpenSpec skills
mise run openspec:validate   # Validate the schema and all OpenSpec specs and changes in strict mode
mise run list-tasks          # List all mise tasks
```

## Contributing and conventions

- [AGENTS.md](AGENTS.md) — Agent entry point, closed-loop workflow, and multi-agent skill map
- [CODING_STANDARDS.md](CODING_STANDARDS.md) — Domain modeling, purity, MoonBit, and testing standards
- [CONTRIBUTING.md](CONTRIBUTING.md) — OpenSpec, Beads, pull request landing, and release workflow
- [CONTEXT.md](CONTEXT.md) — Event Sourcing and Decider domain glossary
