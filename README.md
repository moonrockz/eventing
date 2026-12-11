# Eventing for MoonBit

Pure functional Event Sourcing, Decider, View, Reactor, and EventStore primitives for
[MoonBit](https://docs.moonbitlang.com), designed for strict domain modeling, deterministic testing,
and multi-target portability.

> **Status:** `v0.5.0` — Phases 1, 2, and 3, the append-only JSONL and browser IndexedDB
> adapters, the TypeScript/npm SDK (`@moonrockz/eventing*`), and the cross-compiled Scala 3 SDK
> (`io.github.moonrockz.eventing`) are implemented and verified across the workspace
> (`moonrockz/eventing`, `moonrockz/eventing-sqlite`, `moonrockz/eventing-postgres`,
> `moonrockz/eventing-jsonl`, and `moonrockz/eventing-indexeddb`). Read the documentation at
> [moonrockz.github.io/eventing](https://moonrockz.github.io/eventing/). Work is tracked through
> OpenSpec (`openspec/`) and Beads (`bd`).

## Installation

```shell
moon add moonrockz/eventing@0.5.0            # Zero-dependency 4-target functional core
moon add moonrockz/eventing-sqlite@0.5.0     # Optional embedded SQLite adapter (+native+js)
moon add moonrockz/eventing-postgres@0.5.0   # Optional PostgreSQL adapter (+native+wasm; pure 4-target sql/)
moon add moonrockz/eventing-jsonl@0.5.0      # Optional append-only JSONL adapter (+native+wasm+js; pure 4-target core/)
moon add moonrockz/eventing-indexeddb@0.5.0  # Optional browser IndexedDB adapter (js; pure 4-target core/)
```

### TypeScript / npm SDK

Built from `sdks/ts/` and published in lockstep with the MoonBit workspace modules:

```shell
npm install @moonrockz/eventing@0.5.0            # Strict ESM core, memory store, testing kit, and ./bridge
npm install @moonrockz/eventing-indexeddb@0.5.0  # Browser / Web Platform IndexedDB adapter + tab sync
npm install @moonrockz/eventing-jsonl@0.5.0      # Node.js filesystem JSONL adapter (SingleLog / PerStream)
npm install @moonrockz/eventing-sqlite@0.5.0     # Node.js SQLite (sqlite-wasm) adapter + inline projections
```

### Scala 3 SDK (JVM, Scala.js, Scala Native 0.5)

Built from `sdks/scala/` under Maven group `io.github.moonrockz.eventing` in lockstep with the
MoonBit workspace (see [sdks/scala/README.md](sdks/scala/README.md) for JVM `--enable-native-access`,
Scala.js ESM, and Scala Native static linking instructions):

```scala
libraryDependencies ++= Seq(
  "io.github.moonrockz.eventing" %%% "eventing-core"      % "0.5.0", // JVM (JDK 17+), JS, Native 0.5 (zero runtime deps)
  "io.github.moonrockz.eventing" %%% "eventing-testing"   % "0.5.0", // BDD kit, FakeClock, SequentialIdGenerator
  "io.github.moonrockz.eventing" %%% "eventing-indexeddb" % "0.5.0", // Scala.js browser IndexedDB adapter
  "io.github.moonrockz.eventing" %%% "eventing-jsonl"     % "0.5.0", // JVM (JDK 22+), JS (Node), Native 0.5
  "io.github.moonrockz.eventing" %%% "eventing-sqlite"    % "0.5.0", // JVM (JDK 22+), JS (Node), Native 0.5
  "io.github.moonrockz.eventing" %%% "eventing-postgres"  % "0.5.0"  // JVM (JDK 22+), Native 0.5
)
```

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

| Phase | Scope | Target modules | Status |
| --- | --- | --- | --- |
| **Phase 1** | Pure core (`Decider`, `View`, `Reactor`, stream and version domain types, optimistic concurrency, `EventEnvelope`, `EventCodec`, `Upcaster`, `Projection`, `Checkpoint`, `Snapshot`), in-memory `EventStore`, Given-When-Then BDD kit, and the shared `EventStore` conformance suite | `moonrockz/eventing` (all four targets, zero external dependencies) | Shipped (`v0.1.0`) |
| **Phase 2** | Durable embedded SQLite event store, checkpoint/snapshot storage, and inline transactional projections passing the shared `EventStore` conformance suite | `moonrockz/eventing-sqlite` (opt-in, `+native+js`) | Shipped (`v0.1.0`) |
| **Phase 3** | Marten-inspired PostgreSQL event store, checkpoint/snapshot storage, inline projections, `LISTEN`/`NOTIFY` gap-aware catch-up, and advisory-lock leader coordination verified against real PostgreSQL with `moonrockz/testcontainers-postgres` | `moonrockz/eventing-postgres` (opt-in, `+native+wasm` driver + four-target `sql/`) | Shipped (`v0.1.0`) |
| **Phase 4** | Optional hosting, actor, mediator, and configuration bridge module developed in `moonrockz/moon-lander` | `moonrockz/moon-lander-eventing` (in `moon-lander`) | Planned |

## Workspace layout

| Path | Module | Purpose |
| --- | --- | --- |
| `.` | `moonrockz/eventing-workspace` | Private workspace root (`moon.work`) |
| `pkgs/eventing` | `moonrockz/eventing` | Pure four-target core library (zero external dependencies) |
| `pkgs/eventing-sqlite` | `moonrockz/eventing-sqlite` | Embedded SQLite `EventStore`, `CheckpointStore`, `SnapshotStore`, and inline projections (`+native+js`) |
| `pkgs/eventing-postgres` | `moonrockz/eventing-postgres` | Marten-inspired PostgreSQL `EventStore`, checkpoints, snapshots, inline projections, and async coordination (`+native+wasm`, plus pure four-target `sql/`) |
| `pkgs/eventing-jsonl` | `moonrockz/eventing-jsonl` | Append-only JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore` (`SingleLog` and `PerStream`) with zero C stubs (`+native+wasm+js`, plus pure four-target `core/`) |
| `pkgs/eventing-indexeddb` | `moonrockz/eventing-indexeddb` | Browser / Web Platform IndexedDB `EventStore`, `CheckpointStore`, `SnapshotStore`, sequential inline projections, and `BroadcastChannel` tab sync (`js`, plus pure four-target `core/`) |
| `bindings/js` | `moonrockz/eventing-js-bridge` | Private MoonBit JS `foreign_library` bridges and externally tagged camelCase wire codecs powering the TypeScript/npm and Scala.js SDKs |
| `bindings/native` | `moonrockz/eventing-native-bridge` | Private MoonBit native C-ABI bridge (`eventing_native_*`), C shim, and four-target PostgreSQL wire codecs powering the Scala JVM (Panama FFM) and Scala Native SDKs |
| `sdks/ts` | `@moonrockz/eventing*` | Strict-TypeScript ESM npm workspace (`@moonrockz/eventing`, `-indexeddb`, `-jsonl`, `-sqlite`) plus shared 4-store conformance and Chromium Playwright suites |
| `sdks/scala` | `io.github.moonrockz.eventing` | Cross-compiled Scala 3 SDK (`eventing-core`, `-testing`, `-native-runtime`, `-indexeddb`, `-jsonl`, `-sqlite`, `-postgres`) plus cross-platform conformance and parity suites |
| `tests` | `moonrockz/eventing-tests` | Private acceptance, property-law, and conformance suites |
| `apps/site` | `moonrockz/eventing-site` | Private native Telescope documentation site generator and version assembler |
| `site/`, `docs/` | — | Documentation site landing page, brand assets, guides, design docs, and release articles |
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
mise run test:docker         # Run real PostgreSQL integration and conformance tests via Docker
mise run test:indexeddb:browser  # Run real Chromium Playwright E2E tests for IndexedDB
mise run test:scripts        # Run task script unit and feature tests
mise run build               # Build all workspace members across all four targets
mise run check               # Run the full local gate: lint, validate, test, build
mise run build:ts            # Build MoonBit JS bridges and compile @moonrockz/* TypeScript packages
mise run lint:ts             # Check golden vectors sync, strict tsc --noEmit, and browser bundle hygiene
mise run test:ts             # Run TypeScript unit, parity, 4-store conformance, and Chromium Playwright tests
mise run pack:ts             # Pack @moonrockz/* npm tarballs and verify isolated local consumer install
mise run build:scala         # Build JS/native bridges and compile all Scala 3 SDK modules (JVM, JS, Native)
mise run lint:scala          # Check vectors sync, version lockstep, scalafmt, -Werror, zero-dep POM, and symbol hygiene
mise run test:scala          # Run C-host bridge tests and full Scala 3 test suite across JVM, JS, and Native
mise run pack:scala          # Stage Maven + npm artifacts and verify isolated consumer builds on JVM, JS, and Native
mise run build:site          # Build the documentation site into _site/
mise run check:site          # Check internal links and rendered HTML under _site/
mise run test:site           # Run site unit, highlight, and Playwright browser smoke tests
mise run dev:site            # Serve the documentation site locally with watch-rebuild
mise run openspec:setup      # Validate the moonrockz-design schema and regenerate OpenSpec skills
mise run openspec:validate   # Validate the schema and all OpenSpec specs and changes in strict mode
mise run list-tasks          # List all mise tasks
```

## Contributing and conventions

- [AGENTS.md](AGENTS.md) — Agent entry point, closed-loop workflow, and multi-agent skill map
- [CODING_STANDARDS.md](CODING_STANDARDS.md) — Domain modeling, purity, MoonBit, and testing standards
- [CONTRIBUTING.md](CONTRIBUTING.md) — OpenSpec, Beads, pull request landing, and release workflow
- [CONTEXT.md](CONTEXT.md) — Event Sourcing and Decider domain glossary
