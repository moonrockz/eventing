# Proposal

## Why

`moonrockz/eventing` currently exists as an unpublished `0.0.0` workspace scaffold with no Event Sourcing primitives, storage contracts, or conformance suite. MoonBit developers who build event-sourced systems need a pure, zero-dependency functional core that compiles across all four MoonBit targets (`wasm`, `wasm-gc`, `js`, and `native`), enforces strict domain invariants at construction time, and defines one shared storage contract that later durable adapters can pass without changing domain code.

For example, a bank account `Decider` can decide commands, fold events into state, and run Given-When-Then specifications with no database or async runtime, while a durable SQLite or PostgreSQL adapter added in a later phase implements the exact same `EventStore` contract and passes the exact same conformance suite.

## What Changes

Introduce Phase 1 of `moonrockz/eventing` across six cohesive capabilities:

- **Domain primitives and event envelopes:** Add immutable value types with private fields, smart constructors, and typed `suberror` failures (`StreamId`, `StreamType`, `StreamVersion`, `ExpectedVersion`, `GlobalPosition`, `EventId`, `EventType`, `SchemaVersion`, `Timestamp`, `CorrelationId`, `CausationId`, `ContentType`, `BatchSize`, `ProjectionName`, `SnapshotVersion`, `EventMetadata`, `Payload`, `ProposedEvent`, `StoredEvent`), plus explicit `Clock` and `IdGenerator` inputs.
- **Pure functional core:** Add value-first `Decider[C, S, E, R]` (with `Ok([])` as an accepted idempotent no-op and combinators `combine`, `map_command`, `map_event`, `map_rejection`, `fold`, and `decide_from`), `View[S, E]` (`initial`, `evolve`, `combine`, and `fold`), and `Reactor[E, C]` (`react`).
- **Codecs and upcasters:** Add bidirectional `EventCodec[E]` decoupled from MoonBit internal type names and a pure `Upcaster` pipeline transforming `(EventType, Payload)` pairs during reads.
- **Event store contract and runners:** Add async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits with zero external async runtime dependency, typed `EventStoreError` failures designed for cross-backend mapping, `DeciderRunner` with configurable optimistic-concurrency retry policy, and Live and Checkpointed catch-up projection runners.
- **In-memory store:** Add `InMemoryEventStore` (plus in-memory checkpoint and snapshot storage) exposing both direct synchronous methods for unit tests without an event loop and async trait implementations.
- **Testing kits and conformance suite:** Add a zero-dependency BDD Given-When-Then `Decider` specification kit usable with `moonrockz/expect`, and a shared backend-agnostic `EventStore` Conformance Suite under `tests/event-store-conformance/` executed against `InMemoryEventStore` in Phase 1 and reused by SQLite and PostgreSQL stores in Phases 2 and 3.

### Out of Scope

The following items are explicitly excluded from Phase 1 and deferred to later changes:

- `moonrockz/eventing-sqlite` (Phase 2, built over `moondb@0.3.3` and `moonsqlite@0.4.3`, target-gated to `+native+js`).
- `moonrockz/eventing-postgres` (Phase 3, Marten-inspired store built over `moondb@0.3.3` and `moonpostgres@0.7.3`, target-gated to `+native+wasm`, verified with `moonrockz/testcontainers-postgres@0.1.0`).
- Marten-style Document DB and LINQ query layer.
- `moonrockz/moon-lander-eventing` bridges for `mediator`, `actors`, and `hosting` (Phase 4, developed in `moonrockz/moon-lander`).

## Capabilities

### New Capabilities

- `event-primitives`: Immutable event-sourcing value types, smart constructors, typed parse errors, `ProposedEvent` and `StoredEvent` envelope typestate, and explicit `Clock` and `IdGenerator` inputs.
- `decider-view-reactor`: Pure functional `Decider`, `View`, and `Reactor` primitives with composition combinators, idempotent no-op handling, and deterministic folding.
- `event-codec-upcasting`: Bidirectional `EventCodec` serialization decoupled from internal compiler type names and pure ordered `Upcaster` schema evolution pipelines.
- `event-store-contract`: Async `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts, typed `EventStoreError` semantics, `DeciderRunner` command execution with optimistic-concurrency retry, and Live and Checkpointed catch-up projection runners.
- `in-memory-event-store`: Deterministic in-memory `EventStore`, `CheckpointStore`, and `SnapshotStore` supporting both direct synchronous calls and async contract methods.
- `testing-kits`: Pure BDD Given-When-Then `Decider` specification kit and shared backend-agnostic `EventStore` Conformance Suite.

### Modified Capabilities

<!-- None. This change introduces the initial specifications for moonrockz/eventing. -->

## Tracking

- **Owning Epic:** `eventing-igf`
- **Stories:** `eventing-igf.1` through `eventing-igf.7` (linked per task group in [tasks.md](tasks.md))

## Impact

- **Affected modules:**
  - `moonrockz/eventing` (`pkgs/eventing/`): Implements the pure four-target core library (`moonrockz/eventing`), in-memory store (`moonrockz/eventing/memory`), and BDD specification kit (`moonrockz/eventing/testing`). **Zero external dependencies on `moonrockz/eventing` is preserved** — `pkgs/eventing/moon.mod` imports MoonBit core only and compiles and tests on `wasm`, `wasm-gc`, `js`, and `native`.
  - `moonrockz/eventing-tests` (`tests/`): Adds property-based law suites (`tests/core-laws/`), Gherkin acceptance suites (`tests/core-acceptance/`), and the shared `EventStore` conformance suite (`tests/event-store-conformance/`). No new external dependencies are added beyond existing `moonrockz/moonspec` and `moonrockz/expect`.
- **Unchanged modules:** Workspace root (`moon.mod`), CI workflows, and task scripts require no architectural changes.
- **Forward compatibility:** Storage contracts remain agnostic of `moondb` so Phase 2 (`moonrockz/eventing-sqlite`) and Phase 3 (`moonrockz/eventing-postgres`) can implement them cleanly without coupling the core to database drivers.
