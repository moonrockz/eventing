# Tasks

Owning Epic: `eventing-igf`

## 1. Tracer bullet: package layout, minimal primitives, Decider, and async EventStore smoke path

Bead: `eventing-igf.1`

- [x] 1.1 Create subpackage scaffolding for `pkgs/eventing/memory/` and `pkgs/eventing/testing/` with zero external dependencies in `pkgs/eventing/moon.mod`, and verify `mise run validate:packages` passes.
- [x] 1.2 Implement a minimal end-to-end slice (`StreamId`, `StreamVersion`, `ExpectedVersion`, `EventId`, `EventType`, `Timestamp`, `Payload`, `ProposedEvent`, `StoredEvent`, `Decider`, async `EventStore` trait, and `InMemoryEventStore` sync/async skeleton) and verify sync and async smoke tests execute and pass on `wasm`, `wasm-gc`, `js`, and `native` via `mise run check`.
- [x] 1.3 Generate and stage updated `pkg.generated.mbti` files for `pkgs/eventing/`, `pkgs/eventing/memory/`, and `pkgs/eventing/testing/`, and verify `mise run lint` passes with zero warnings.

## 2. Domain primitives, event envelopes, and explicit Clock and IdGenerator

Bead: `eventing-igf.2`

- [x] 2.1 Implement all validated identifier primitives (`StreamId`, `StreamType`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`, `ContentType`) with private fields, custom smart constructors, typed `suberror`s, and doc comments; verify boundary unit tests cover valid and invalid inputs on both sides of every rule.
- [x] 2.2 Implement monotonic positive numeric primitives (`StreamVersion`, `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, `BatchSize`), `Timestamp`, `ExpectedVersion`, `ReadDirection`, and `Payload` (`Json` and `Binary` with `ContentType`); verify boundary unit tests cover zero, negative, initial, stepped, and ordering cases.
- [x] 2.3 Implement immutable `EventMetadata`, `ProposedEvent` and `StoredEvent[E]` typestate envelopes, and explicit `Clock` and `IdGenerator` value wrappers; verify unit tests prove immutability against external map/array mutation and deterministic execution across all four targets.
- [x] 2.4 Create `tests/core-laws/` with property-based parser round-trip, monotonicity, and immutability laws using explicit seeds, case counts, and size limits, update `pkg.generated.mbti`, and verify `mise run check` passes on all four targets.

## 3. Pure Decider, View, Reactor, and composition combinators

Bead: `eventing-igf.3`

- [x] 3.1 Implement `Decider[C, S, E, R]` (`initial`, `decide`, `evolve`, `is_terminal`, `fold`, `fold_from`, `decide_from`), `Either[L, R]`, and combinators (`combine`, `map_command`, `map_event`, `map_rejection`) treating `Ok([])` as an accepted idempotent no-op; verify unit tests cover emits, no-ops, rejections, terminal checks, and combined state routing.
- [x] 3.2 Implement `View[S, E]` (`initial`, `evolve`, `fold`, `fold_from`, `map_event`, `combine`) and `Reactor[E, C]` (`react`, `combine`, `map_event`, `map_command`) with doc comments; verify unit tests cover empty histories, ordered folds, and combined projections and reactions.
- [x] 3.3 Add property-based algebraic laws for `Decider`, `View`, and `Reactor` (fold associativity, empty identity, functor identity/composition, combined product equivalence) in `tests/core-laws/`, and Gherkin acceptance scenarios in `tests/core-acceptance/` (`moonrockz/moonspec`); update `pkg.generated.mbti` and verify `mise run check` passes.

## 4. EventCodec and ordered Upcaster schema evolution pipeline

Bead: `eventing-igf.4`

- [x] 4.1 Implement `EncodedEvent`, `EventCodec[E]`, and typed `CodecError` decoupled from MoonBit internal type names; verify unit tests cover JSON and binary round-trips, unknown `EventType`, payload variant mismatch, and malformed payloads without panicking.
- [x] 4.2 Implement pure `Upcaster` (`identity`, `for_event_type`, `pipeline`, and `EventCodec::with_upcaster`) applying ordered `(EventType, Payload) -> (EventType, Payload)` upgrades strictly on read; verify unit tests cover unmatched pass-through, multi-step `v1 -> v2 -> v3` chains, and error propagation.
- [x] 4.3 Add codec round-trip and upcaster pipeline identity/composition property laws in `tests/core-laws/` and read-time schema evolution Gherkin scenarios in `tests/core-acceptance/`; update `pkg.generated.mbti` and verify `mise run check` passes.

## 5. EventStore, CheckpointStore, SnapshotStore contracts and InMemoryEventStore

Bead: `eventing-igf.5`

- [x] 5.1 Complete open async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits, `AppendResult`, `ReadStreamOptions`, `ReadAllOptions`, `Snapshot`, and `EventStoreError` (`ConcurrencyConflict`, `DuplicateEventId`, `CodecError`, `InvalidStream`, `StorageError`) in `pkgs/eventing/` with doc comments; verify `mise run lint` confirms zero external dependencies and clean interfaces.
- [x] 5.2 Complete `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore` in `pkgs/eventing/memory/` exposing both synchronous methods and async trait implementations with atomic optimistic concurrency, `EventId` idempotent retry and duplicate rejection, `Forward`/`Backward` stream reads, `read_all` global ordering and `StreamType` filtering, explicit `Clock` timestamping, and immutability isolation; verify sync and async unit tests pass on all four targets.
- [x] 5.3 Add runnable `mbt check` examples in `pkgs/eventing/memory/README.mbt.md`, update `pkg.generated.mbti` files, and verify `mise run check` passes.

## 6. DeciderRunner and Live and Checkpointed catch-up projection runners

Bead: `eventing-igf.6`

- [x] 6.1 Implement validated `RetryPolicy`, `SnapshotCodec[S]`, `SnapshotPolicy`, `CommandOutcome[S, E, R]`, and `DeciderRunner` (load + optional snapshot tail fold -> upcast/decode -> fold -> decide -> skip append on `Ok([])` and `Err(r)` -> optimistic append with bounded retry on `ConcurrencyConflict`); verify unit tests cover no-op skip, domain rejection skip, conflict retry success, retry exhaustion, and snapshot reload equivalence.
- [x] 6.2 Implement Live `project_stream` runner (folding `View` from `initial` or optional `Snapshot` carrying `(state, version)`, never using a position-only checkpoint) and Checkpointed `CatchUpRunner` driving durable `ProjectionHandler` instances (`catch_up_once`, `catch_up_all`, checkpoint saved only after handler batch success) with doc comments; verify unit tests cover Live folds from `initial` and `Snapshot`, durable handler catch-up resumption across restarts, category filtering, and failed-batch checkpoint preservation.
- [x] 6.3 Add Gherkin acceptance scenarios in `tests/core-acceptance/` covering end-to-end `DeciderRunner`, conflict retries, snapshots, and catch-up projections; update `pkg.generated.mbti` and verify `mise run check` passes.

## 7. Pure BDD specification kit and shared EventStore Conformance Suite

Bead: `eventing-igf.7`

- [x] 7.1 Implement `pkgs/eventing/testing/` (`given`, `when`, `then_events`, `then_no_events`, `then_rejected`, `BddAssertionError`, inspectable outcome accessors compatible with `moonrockz/expect`, `FakeClock`, and `SequentialIdGenerator`) with zero external dependencies; verify unit tests cover passing and failing specifications and `mbt check` examples in `pkgs/eventing/testing/README.mbt.md`.
- [x] 7.2 Implement the reusable backend-agnostic `EventStore` Conformance Suite in `tests/event-store-conformance/` covering optimistic concurrency, stream ordering and pagination, idempotent append retry and duplicate `EventId` rejection, `read_all` ordering and category filtering, read-time upcasting without mutating stored events, checkpoint persistence and catch-up resumption, and snapshot persistence and reload equivalence; verify `InMemoryEventStore` executes and passes every conformance test on `wasm`, `wasm-gc`, `js`, and `native`.
- [x] 7.3 Update `pkgs/eventing/README.mbt.md` with runnable `mbt check` examples across the Phase 1 API, refresh all `pkg.generated.mbti` files, and run full Strict verification (`mise run check` and `mise run test:scripts`) confirming non-zero tests on every target.

## Workflow follow-up

- Run read-only code review (`.agents/skills/code-review/SKILL.md`) before opening each implementation pull request.
- Archive `add-eventing-core` via `openspec-archive-change` in the pull request that lands Task Group 7.
- Close each child story bead with its merged PR number and merge SHA, close epic `eventing-igf` once all child stories are closed, and run `bd dolt pull && bd dolt push`.
