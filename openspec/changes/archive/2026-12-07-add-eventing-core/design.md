# Design

## Context

See [proposal.md](proposal.md) for motivation and Phase 1 scope. This workspace (`moonrockz/eventing`, currently scaffold `0.0.0`) enforces four-target compilation (`wasm`, `wasm-gc`, `js`, and `native`) with zero external dependencies on `pkgs/eventing/` (`moonrockz/eventing`), strict Domain Modeling Made Functional (no primitive obsession, smart constructors, typed `suberror`s, immutable public value graphs), and a single shared `EventStore` conformance contract across all storage backends.

### Forward-compatibility empirical spike findings

Before locking the Phase 1 storage traits, an empirical workspace spike verified multi-module compatibility for Phases 2 and 3:

- `moondb@0.3.3` root compiles on all four targets, while SQLite (`+native+js`, `moonsqlite@0.4.3`) and PostgreSQL (`+native+wasm`, `moonbitstack/moonpostgres@0.7.3`) isolate `wasm-gc` cleanly inside the same `moon.work` workspace.
- Live-Docker verification on macOS with published `moonrockz/testcontainers@0.1.0`, `moonrockz/testcontainers-postgres@0.1.0`, and `moonbitstack/moonpostgres@0.7.3` (using `moonbitlang/async@0.22.11` alongside `moonbitlang/core/async`) passed end-to-end against real PostgreSQL 18.7, validating `BIGSERIAL` global sequencing, `JSONB` event payloads, `SQLSTATE 23505` optimistic-concurrency conflicts, dedicated-connection `LISTEN`/`NOTIFY`, and Ryuk container teardown.
- Declaring `async fn` methods on traits in `moonrockz/eventing` uses built-in MoonBit language support and requires zero external async runtime dependencies.
- Keeping `EventStore`, `CheckpointStore`, and `SnapshotStore` completely agnostic of `moondb` preserves zero external dependencies on `moonrockz/eventing` while letting Phase 2 (`moonrockz/eventing-sqlite`) and Phase 3 (`moonrockz/eventing-postgres`) implement the exact same traits and map SQLite `code 2067` and PostgreSQL `SQLSTATE 23505` unique-constraint errors directly to `EventStoreError::ConcurrencyConflict` or `EventStoreError::DuplicateEventId`.

## Goals / Non-Goals

**Goals:**

- Define clean package boundaries inside `pkgs/eventing/` and `tests/` so pure domain code, in-memory storage, BDD testing, laws, acceptance tests, and shared conformance suites stay decoupled.
- Establish exact MoonBit type signatures, smart constructors, typestate boundaries, error variants, and runner loops so every implementation task group builds without API drift.
- Guarantee deterministic execution across all four targets by passing `Clock` and `IdGenerator` explicitly everywhere.

**Non-Goals:**

- Implementing any database schema, SQL query builder, or `moondb` adapter (deferred to Phases 2 and 3; see [proposal.md](proposal.md)).
- Shipping an async runtime or scheduler in `moonrockz/eventing` (callers and test suites use MoonBit core `async` or their chosen runtime).
- Providing actor, mediator, or host lifecycle wiring (deferred to Phase 4 in `moonrockz/moon-lander-eventing`).

## Decisions

We walk through a single worked example — a `BankAccount` stream (`"account-42"`, category `"account"`) handling `OpenAccount`, `Deposit`, `Withdraw`, and `CloseAccount`, emitting `AccountOpened`, `MoneyDeposited`, `MoneyWithdrawn`, and `AccountClosed`, updating a `BalanceView`, triggering a `LowBalanceReactor`, evolving `account.deposited.v1` to `account.deposited.v2` on read, and persisting through `DeciderRunner` and a Checkpointed catch-up projection.

### PKG-1. Subpackage boundaries inside `moonrockz/eventing` (`Call`)

**Constraint:** `pkgs/eventing/` (`moonrockz/eventing`) must have zero external dependencies, compile on all four targets, and keep production domain imports clean without forcing test helpers or in-memory store internals into domain packages. Meanwhile, `tests/` (`moonrockz/eventing-tests`) owns property laws, Gherkin acceptance suites, and the shared conformance suite (`moonrockz/expect`, `moonrockz/moonspec`).

**Decision:** Organize `pkgs/eventing/` into three zero-dependency packages and `tests/` into three test suite areas:

| Path | Package | Contents |
| --- | --- | --- |
| `pkgs/eventing/` | `moonrockz/eventing` | Domain primitives, `Clock`, `IdGenerator`, `EventMetadata`, `Payload`, `ProposedEvent`, `StoredEvent`, `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `EventStore`, `CheckpointStore`, `SnapshotStore`, `EventStoreError`, `DeciderRunner`, Live and Checkpointed projection runners |
| `pkgs/eventing/memory/` | `moonrockz/eventing/memory` | `InMemoryEventStore`, `InMemoryCheckpointStore`, `InMemorySnapshotStore` (sync methods + async trait impls) |
| `pkgs/eventing/testing/` | `moonrockz/eventing/testing` | Pure BDD Given-When-Then `Decider` specification kit, `FakeClock`, `SequentialIdGenerator` |
| `tests/core-laws/` | `moonrockz/eventing-tests/core-laws` | Property-based laws for primitives, `Decider`, `View`, `Reactor`, `EventCodec`, and `Upcaster` |
| `tests/core-acceptance/` | `moonrockz/eventing-tests/core-acceptance` | Gherkin acceptance tests (`moonrockz/moonspec`) across all Phase 1 capabilities |
| `tests/event-store-conformance/` | `moonrockz/eventing-tests/event-store-conformance` | Shared backend-agnostic `EventStore` conformance suite executed against `InMemoryEventStore` in Phase 1 and reused by SQLite and PostgreSQL in Phases 2–3 |

**Alternatives considered:** Putting `InMemoryEventStore` and the BDD kit into the root `moonrockz/eventing` package. Rejected because separating `memory` and `testing` mirrors how callers import future durable stores (`@sqlite`, `@postgres`) and keeps test doubles out of production imports while preserving a single zero-dependency module.

### DOM-1. Strict smart-constructor primitives and `ProposedEvent`/`StoredEvent` typestate (`Owner`)

**Constraint:** Every domain value with syntax or range rules must enforce invariants at construction time with private fields, custom constructors (`fn Foo::Foo(...) -> Foo raise FooError`), and typed `suberror`s (see [specs/event-primitives/spec.md](specs/event-primitives/spec.md)). Future out-of-module stores (`eventing-sqlite`, `eventing-postgres`) must be able to construct `StoredEvent[E]` without weakening invariants.

**Decision:** Define distinct immutable value types with private fields and typed `suberror` failures:

- **Validated identifiers:** `StreamId`, `StreamType`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`, `ContentType`. Each rejects empty strings, leading/trailing whitespace, ASCII control characters (`< 0x20` or `0x7F`), and strings exceeding a documented maximum length (256 UTF-16 code units; `ContentType` additionally requires a `type/subtype` structure with one `/` and non-empty tokens).
- **Positive monotonic integers:** `StreamVersion`, `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, `BatchSize` (all strictly `>= 1`, backed by `Int64` for versions/positions and `Int` for `SchemaVersion`/`BatchSize`). Provide total `::first()` constructors and `next() -> Self raise OverflowError` helpers.
- **Instant:** `Timestamp` (non-negative epoch milliseconds as `Int64`, with `Timestamp::zero()` and `add_millis`).
- **Algebraic unions:**
  - `pub enum ExpectedVersion { Any; NoStream; StreamExists; Exact(StreamVersion) }`
  - `pub enum ReadDirection { Forward; Backward }`
  - `pub enum Payload { Json(Json); Binary(Bytes, content_type~ : ContentType) }`
- **Immutable metadata:** `EventMetadata` holds `correlation_id : CorrelationId?`, `causation_id : CausationId?`, and an internal immutable representation of custom `String -> String` entries. Constructors and accessors copy on entry and exit so caller-owned `Map` values cannot mutate an existing `EventMetadata`.
- **Typestate envelopes:**
  - `ProposedEvent` holds `event_id : EventId`, `event_type : EventType`, `schema_version : SchemaVersion`, `payload : Payload`, and `metadata : EventMetadata`. It has no `StreamId`, `StreamVersion`, `GlobalPosition`, or `Timestamp`.
  - `StoredEvent[E]` holds `event_id : EventId`, `stream_id : StreamId`, `stream_type : StreamType?`, `stream_version : StreamVersion`, `global_position : GlobalPosition`, `event_type : EventType`, `schema_version : SchemaVersion`, `recorded_at : Timestamp`, `metadata : EventMetadata`, and `data : E`. Its public constructor requires already-validated domain types, allowing separate adapter modules (`eventing-sqlite`, `eventing-postgres`) to materialize `StoredEvent[Payload]` cleanly while keeping invalid states unrepresentable.
- **Explicit effect inputs:**
  - `pub struct Clock` wrapping `() -> Timestamp` (or `pub(open) trait Clock { now(Self) -> Timestamp }`, paired with a functional wrapper `Clock::from_fn`). Using a value-first `struct Clock { private now_fn : () -> Timestamp }` and `struct IdGenerator { private next_fn : () -> EventId }` makes dependency passing ergonomic and requires zero trait objects.

**Alternatives considered:** Using `Int` / `String` aliases or `pub(all)` structs with `validate_*` functions. Rejected because they violate Domain Modeling Made Functional and allow callers to bypass invariants.

### CORE-1. Value-first `Decider`, `View`, and `Reactor` with idempotent `Ok([])` no-op (`Owner`)

**Constraint:** Domain logic for `BankAccount` must be pure, composable, testable without mocks, and distinguish an accepted idempotent no-op from both a state-changing emit and a domain rejection (see [specs/decider-view-reactor/spec.md](specs/decider-view-reactor/spec.md)).

**Decision:** Represent `Decider`, `View`, and `Reactor` as immutable first-class struct values holding pure functions:

```moonbit
pub struct Decider[C, S, E, R] {
  initial : S
  decide : (C, S) -> Result[ReadOnlyArray[E], R]
  evolve : (S, E) -> S
  is_terminal : (S) -> Bool
}

pub struct View[S, E] {
  initial : S
  evolve : (S, E) -> S
}

pub struct Reactor[E, C] {
  react : (E) -> ReadOnlyArray[C]
}
```

- `Decider::fold(self, events : ReadOnlyArray[E]) -> S` and `Decider::fold_from(self, state : S, events : ReadOnlyArray[E]) -> S` fold left-to-right via `evolve`.
- `Decider::decide_from(self, events : ReadOnlyArray[E], command : C) -> Result[ReadOnlyArray[E], R]` computes `self.decide(command, self.fold(events))`.
- Returning `Ok([])` from `decide` (for example, issuing `CloseAccount` on an already-closed `BankAccount` when idempotent close is desired) represents an accepted idempotent no-op: `DeciderRunner` does not call `EventStore::append`.
- Combinators:
  - `Decider::map_command(self, f : (C2) -> C) -> Decider[C2, S, E, R]` (contravariant)
  - `Decider::map_event(self, to_outer : (E) -> E2, from_outer : (E2) -> E?) -> Decider[C, S, E2, R]` (prism-style partial projection so combined deciders ignore unrelated events)
  - `Decider::map_rejection(self, f : (R) -> R2) -> Decider[C, S, E, R2]` (covariant)
  - `Decider::combine(self, other : Decider[C2, S2, E2, R2]) -> Decider[Either[C, C2], (S, S2), Either[E, E2], Either[R, R2]]` (using a dedicated `pub enum Either[L, R] { Left(L); Right(R) }` type). `is_terminal` returns `self.is_terminal(s1) && other.is_terminal(s2)`.
  - `View::fold`, `View::fold_from`, `View::map_event` (filtering via `(E2) -> E?`), and `View::combine` producing `View[(S1, S2), E]`.
  - `Reactor::combine`, `Reactor::map_event`, and `Reactor::map_command`.

**Alternatives considered:** Modeling `Decider` only as a MoonBit trait. Rejected because value-first structs compose cleanly with `combine`, `map_command`, `map_event`, and `map_rejection` without boilerplate wrapper types.

### CODEC-1. Explicit `EventCodec` and ordered `Upcaster` pipeline decoupled from type names (`Owner`)

**Constraint:** Persisted events in `"account-42"` survive years of code refactoring. Wire event names must never depend on MoonBit package or type names, and reading historical `account.deposited.v1` events must upgrade them into `account.deposited.v2` without rewriting the immutable log (see [specs/event-codec-upcasting/spec.md](specs/event-codec-upcasting/spec.md)).

**Decision:** Model `EventCodec[E]` and `Upcaster` as pure value-first records with typed `CodecError`:

```moonbit
pub struct EncodedEvent {
  // private fields with smart constructor and accessors:
  // event_type : EventType
  // schema_version : SchemaVersion
  // payload : Payload
}

pub struct EventCodec[E] {
  encode : (E) -> EncodedEvent raise CodecError
  decode : (EventType, Payload) -> E raise CodecError
}

pub struct Upcaster {
  upcast : (EventType, Payload) -> (EventType, Payload) raise CodecError
}
```

- `Upcaster::identity()` returns `(event_type, payload)` unchanged.
- `Upcaster::pipeline(steps : ReadOnlyArray[Upcaster]) -> Upcaster` runs each step left-to-right, threading `(event_type, payload)` through every stage.
- Helper `Upcaster::for_event_type(target : EventType, transform : (Payload) -> (EventType, Payload) raise CodecError) -> Upcaster` passes non-matching `EventType`s through unchanged.
- `EventCodec::with_upcaster(self, upcaster : Upcaster) -> EventCodec[E]` applies `upcaster` before `decode` while leaving `encode` unchanged.

In the `BankAccount` journey, an old `account.deposited.v1` payload `{ "amount": 500 }` passes through `deposit_v1_to_v2` to produce `("account.deposited.v2", { "amount": 500, "currency": "USD" })`, which `account_codec.decode` parses into `MoneyDeposited(500, Currency::Usd)` while the stored event in `"account-42"` remains `account.deposited.v1`.

See [Event lifecycle from proposal to projection](#event-lifecycle-from-proposal-to-projection) for the end-to-end data flow.

#### Event lifecycle from proposal to projection

```mermaid
flowchart LR
  Cmd["Command"] --> Dec["Decider.decide"]
  Dec -->|"Ok(events)"| Enc["EventCodec.encode"]
  Enc --> Prop["ProposedEvent"]
  Prop -->|"EventStore.append"| Store["EventStore"]
  Store -->|"read_stream / read_all"| Raw["StoredEvent[Payload]"]
  Raw --> Up["Upcaster pipeline"]
  Up --> Decod["EventCodec.decode"]
  Decod --> Typed["StoredEvent[E]"]
  Typed --> Live["Live View.evolve (initial or Snapshot)"]
  Typed --> CatchUp["CatchUpRunner + Durable ProjectionHandler"]
  Typed --> React["Reactor.react"]
  CatchUp --> ReadModel["Durable Read-Model Store"]
  CatchUp --> Ckpt["CheckpointStore.save"]
```

**Alternatives considered:** Deriving event type names automatically from MoonBit type names or requiring in-place log migrations. Rejected because renaming a module or type would silently break historical reads, and rewriting immutable streams breaks auditability.

### STORE-1. Zero-dependency async `EventStore`, `CheckpointStore`, and `SnapshotStore` traits (`Owner`)

**Constraint:** Storage contracts must support asynchronous database I/O in Phases 2 and 3 (`moonsqlite`, `moonpostgres`), remain completely agnostic of `moondb`, and add zero dependencies to `pkgs/eventing/moon.mod` (see [specs/event-store-contract/spec.md](specs/event-store-contract/spec.md)).

**Decision:** Define three `pub(open)` traits using MoonBit's native `async fn` method signatures and typed `EventStoreError`:

```moonbit
pub struct AppendResult {
  // private fields with accessors:
  // stream_id : StreamId
  // next_expected_version : StreamVersion?
  // last_global_position : GlobalPosition?
  // recorded_events : ReadOnlyArray[StoredEvent[Payload]]
}

pub struct ReadStreamOptions {
  // private fields with defaults and immutable builders:
  // from_version : StreamVersion?
  // direction : ReadDirection (default Forward)
  // batch_size : BatchSize?
}

pub struct ReadAllOptions {
  // private fields with defaults and immutable builders:
  // after_position : GlobalPosition?
  // stream_type : StreamType?
  // batch_size : BatchSize?
}

pub(open) trait EventStore {
  async append(
    Self,
    stream_id : StreamId,
    expected_version : ExpectedVersion,
    events : ReadOnlyArray[ProposedEvent],
    stream_type~ : StreamType?,
  ) -> AppendResult raise EventStoreError

  async read_stream(
    Self,
    stream_id : StreamId,
    options~ : ReadStreamOptions,
  ) -> ReadOnlyArray[StoredEvent[Payload]] raise EventStoreError

  async read_all(
    Self,
    options~ : ReadAllOptions,
  ) -> ReadOnlyArray[StoredEvent[Payload]] raise EventStoreError

  async stream_version(
    Self,
    stream_id : StreamId,
  ) -> StreamVersion? raise EventStoreError
}

pub(open) trait CheckpointStore {
  async load(Self, projection : ProjectionName) -> GlobalPosition? raise EventStoreError
  async save(Self, projection : ProjectionName, position : GlobalPosition) -> Unit raise EventStoreError
}

pub struct Snapshot {
  // private fields with smart constructor and accessors:
  // stream_id : StreamId
  // stream_version : StreamVersion
  // schema_version : SchemaVersion
  // payload : Payload
  // recorded_at : Timestamp
}

pub(open) trait SnapshotStore {
  async load(Self, stream_id : StreamId) -> Snapshot? raise EventStoreError
  async save(Self, snapshot : Snapshot) -> Unit raise EventStoreError
}
```

**Alternatives considered:** Making `EventStore` synchronous only, or wrapping `moondb` connection traits directly in `moonrockz/eventing`. Synchronous-only traits would force blocking I/O or incompatible wrapper APIs in Phase 3 (`moonpostgres` is async); referencing `moondb` would break zero external dependencies.

### STORE-2. Typed `EventStoreError` mapping and idempotent append retry semantics (`Call`)

**Constraint:** Callers and `DeciderRunner` must handle optimistic concurrency conflicts, duplicate IDs, decode errors, and storage failures via exhaustive pattern matching without inspecting error message text. Backends in Phases 1, 2, and 3 must enforce identical idempotency and conflict semantics.

**Decision:** Define `EventStoreError` as a typed `suberror`:

```moonbit
pub suberror EventStoreError {
  ConcurrencyConflict(
    stream_id~ : StreamId,
    expected~ : ExpectedVersion,
    actual~ : StreamVersion?,
  )
  DuplicateEventId(stream_id~ : StreamId, event_id~ : EventId)
  CodecError(CodecError)
  InvalidStream(stream_id~ : StreamId, reason~ : String)
  StorageError(reason~ : String)
}
```

Cross-backend error mapping contract:

| Condition | In-Memory (Phase 1) | SQLite (Phase 2, `moonsqlite`) | PostgreSQL (Phase 3, `moonpostgres`) |
| --- | --- | --- | --- |
| `ExpectedVersion` mismatch with non-matching `EventId`s | `ConcurrencyConflict` | `SQLITE_CONSTRAINT_UNIQUE` (`code 2067`) on `(stream_id, stream_version)` -> `ConcurrencyConflict` | `SQLSTATE 23505` on `(stream_id, stream_version)` -> `ConcurrencyConflict` |
| Duplicate `EventId` within batch or conflicting reuse | `DuplicateEventId` | `code 2067` on `event_id` outside idempotent prefix -> `DuplicateEventId` | `SQLSTATE 23505` on `event_id` outside idempotent prefix -> `DuplicateEventId` |
| Retry of identical `EventId` sequence at pre-append `ExpectedVersion` | Returns original `AppendResult` (idempotent) | Detects matching committed `EventId` slice at expected start version -> returns original `AppendResult` | Detects matching committed `EventId` slice at expected start version -> returns original `AppendResult` |

**Failure and recovery behavior:**
- A single batch containing duplicate `EventId`s raises `DuplicateEventId` before mutating storage.
- If `append` receives `ExpectedVersion::NoStream` or `ExpectedVersion::Exact(v)` and the stream has already advanced, the store checks whether the committed slice starting at version `1` (for `NoStream`) or `v + 1` (for `Exact(v)`) has the exact same `EventId`s in order. If so, it returns the already-committed `AppendResult` without duplicating events; otherwise it raises `ConcurrencyConflict`.
- If `append` receives an empty `events` array (`[]`), it checks `ExpectedVersion` (raising `ConcurrencyConflict` on mismatch) and returns an `AppendResult` with empty `recorded_events` and unchanged stream version and global position.

**Alternatives considered:** Treating all duplicate `EventId` retries as errors. Rejected because network retries after an ambiguous commit are a primary reliability path in event-sourced systems and are explicitly verified by the conformance suite.

### RUN-1. `DeciderRunner` optimistic-concurrency retry and snapshot tail folding (`Call`)

**Constraint:** Executing a command on `"account-42"` must coordinate loading (with optional snapshot acceleration), upcasting/decoding, folding, deciding, encoding, metadata/ID assignment, and optimistic-concurrency retries while keeping the `Decider` pure.

**Decision:** Provide `DeciderRunner[C, S, E, R]` parameterized by `Decider`, `EventCodec[E]`, optional `Upcaster`, `IdGenerator`, optional `SnapshotCodec[S]` + `SnapshotStore`, and a typed `RetryPolicy` (validated max attempts `>= 1`, no silent infinite loops):

```moonbit
pub enum CommandOutcome[S, E, R] {
  Accepted(state~ : S, events~ : ReadOnlyArray[StoredEvent[E]])
  NoOp(state~ : S)
  Rejected(rejection~ : R)
}
```

See [Command execution and conflict retry flow](#command-execution-and-conflict-retry-flow) for the full loop.

#### Command execution and conflict retry flow

```mermaid
sequenceDiagram
  participant Caller
  participant Runner as DeciderRunner
  participant Snap as SnapshotStore (optional)
  participant Store as EventStore
  participant Dec as Decider (pure)

  Caller->>Runner: execute(stream_id, command, metadata)
  loop Attempt 1..=max_attempts
    opt SnapshotStore configured
      Runner->>Snap: load(stream_id)
      Snap-->>Runner: Some(snapshot at v_s) / None
    end
    Runner->>Store: read_stream(stream_id, from_version = v_s + 1)
    Store-->>Runner: raw_events (tail up to v_n)
    Runner->>Dec: fold_from(base_state, upcast_and_decode(raw_events))
    Dec-->>Runner: current_state
    Runner->>Dec: decide(command, current_state)
    alt Err(rejection)
      Runner-->>Caller: Rejected(rejection)
    else Ok([])
      Runner-->>Caller: NoOp(current_state)
    else Ok(new_events)
      Runner->>Store: append(stream_id, expected = NoStream | Exact(v_n), proposed)
      alt Append succeeds
        Store-->>Runner: AppendResult
        Runner-->>Caller: Accepted(new_state, stored_events)
      else ConcurrencyConflict and attempts remain
        Store-->>Runner: ConcurrencyConflict
      else ConcurrencyConflict and attempts exhausted
        Store-->>Runner: raise ConcurrencyConflict
      end
    end
  end
```

**Failure and recovery behavior:**
- `Ok([])` returns `CommandOutcome::NoOp(state)` and never invokes `EventStore::append`.
- `Err(r)` returns `CommandOutcome::Rejected(r)` and never invokes `EventStore::append`.
- On `ConcurrencyConflict`, `DeciderRunner` loops and reloads from the store (and snapshot store, if configured) up to `RetryPolicy.max_attempts`; once exhausted, it propagates the `EventStoreError::ConcurrencyConflict` to the caller.
- Non-conflict errors (`CodecError`, `StorageError`, `DuplicateEventId`) fail immediately without retrying.
- Optional snapshot saving occurs after a successful append when a configured `SnapshotPolicy` (for example, every `N` events) triggers; snapshot write failures do not roll back already-committed events and surface as a typed error (or explicit callback) rather than silently hiding faults.

**Alternatives considered:** Automatic infinite retries or sleeping backoff inside `moonrockz/eventing`. Rejected because sleep requires an async timer runtime (violating zero external dependencies) and infinite retries risk livelock.

### PROJ-1. Live `View` folds and durable Checkpointed catch-up projection runners (`Call`)

**Constraint:** Read models like `BalanceView` must run both on-demand against a single stream (Live) and incrementally across the global log with durable progress tracking (Checkpointed catch-up) (see [specs/event-store-contract/spec.md](specs/event-store-contract/spec.md)). Crucially, a bare `GlobalPosition` checkpoint without durable read-model state cannot recover a pure in-memory `View[S, E]` after a restart: starting from `view.initial` while skipping events up to the checkpoint would lose all prior history.

**Decision:** Separate pure in-memory `View` folding from durable checkpointed catch-up execution at the API boundary so state and position can never drift out of sync:

- **Live projection (`project_stream`):** Always folds a pure `View[S, E]` starting from `view.initial` over `EventStore::read_stream` (paginating by `BatchSize` until exhausted), applying `Upcaster` + `EventCodec::decode` and returning `S`. Optionally accepts a `SnapshotStore` + `SnapshotCodec[S]` so it can restore both `(state, stream_version)` together from a `Snapshot` and fold only tail events after `snapshot.stream_version`. Live projections never read or write a position-only `CheckpointStore`.
- **Durable Checkpointed catch-up projection (`CatchUpRunner`):** Configured with `ProjectionName`, `BatchSize`, optional `StreamType` filter, `Upcaster`, `EventCodec[E]`, `CheckpointStore`, and an explicit durable `ProjectionHandler[E]` (`async handle(Self, batch : ReadOnlyArray[StoredEvent[E]]) -> Unit raise EventStoreError`) that owns its durable read-model persistence. `CatchUpRunner` does **not** accept a bare stateless `View[S, E]` paired with a position-only checkpoint; callers who want to drive a `View[S, E]` across restarts wrap it in a handler or durable projection store that persists `(state, position)` together consistently. Each `catch_up_once` / `catch_up_all` call:
  1. Loads `last_pos = checkpoint_store.load(projection_name)`.
  2. Reads a batch via `event_store.read_all(after_position = last_pos, stream_type, batch_size)`.
  3. Upcasts and decodes each event strictly in `GlobalPosition` order.
  4. Invokes `handler.handle(decoded_batch)` so the handler updates its durable read-model state (and, when a durable backend supports transactional projection storage, may commit read-model updates and checkpoint atomically or idempotently by `GlobalPosition` / `EventId`).
  5. Persists the batch's last `GlobalPosition` to `CheckpointStore` only after `handler.handle(decoded_batch)` succeeds.
  6. Repeats until `read_all` returns fewer than `batch_size` events (or empty) and returns a summary (`events_processed`, `last_position`).

**Failure and recovery behavior:**
- After a process restart, `CatchUpRunner` resumes strictly after `checkpoint_store.load(projection_name)` while the handler's durable read-model store already holds the state through that checkpoint.
- If decoding or `handler.handle` fails midway through a batch, the checkpoint is not advanced for that batch, allowing the next run to retry cleanly from the last committed checkpoint (handlers should be idempotent on replay of the uncommitted batch, for example by guarding on `GlobalPosition` or `EventId`).
- Live `View[S, E]` projections never depend on a bare position checkpoint; restarting a process either re-folds from `view.initial` or restores a consistent `(state, stream_version)` pair from `SnapshotStore`.

**Alternatives considered:** Allowing `CatchUpRunner` to run a pure in-memory `View[S, E]` against a position-only `CheckpointStore`, or coupling projections to an infinite background daemon loop in Phase 1. Rejected running a pure `View` on a position-only checkpoint because a restart loses folded state while skipping events up to the checkpoint; rejected background daemons because daemon supervision belongs in Phase 3 (`eventing-postgres` async daemon) and Phase 4 (`moon-lander-eventing` hosting).

### MEM-1. Dual synchronous and async API on `InMemoryEventStore` (`Owner`)

**Constraint:** Developers writing unit tests for `BankAccount` should not need an async test harness to exercise `InMemoryEventStore`, while runners and the conformance suite call `EventStore` through its `async fn` trait methods (see [specs/in-memory-event-store/spec.md](specs/in-memory-event-store/spec.md)).

**Decision:** Implement all storage logic in direct synchronous methods on `InMemoryEventStore` (`append_sync`, `read_stream_sync`, `read_all_sync`, `stream_version_sync`) — and likewise synchronous `load_sync` / `save_sync` on `InMemoryCheckpointStore` and `InMemorySnapshotStore` — and implement the `EventStore`, `CheckpointStore`, and `SnapshotStore` async traits by delegating directly to the synchronous methods.

- `InMemoryEventStore::InMemoryEventStore(clock~ : Clock)` stores per-stream arrays of immutable `StoredEvent[Payload]`, a global log array indexed by `GlobalPosition - 1`, and an `EventId` index per stream for O(1) duplicate and idempotent-retry checks.
- Every read slices into a fresh `ReadOnlyArray` so no internal mutable `Array` reference ever escapes.
- Because the async trait delegates directly to the exact same synchronous core, synchronous unit tests and async conformance tests cannot diverge in behavior.

**Alternatives considered:** Providing only async methods (forcing every unit test to spin up an async block) or maintaining two separate implementations. Rejected because dual delegation eliminates ceremony for unit tests and guarantees zero behavioral drift.

### TEST-1. Zero-dependency BDD specification kit and shared `EventStore` Conformance Suite (`Owner`)

**Constraint:** `Decider` specifications must read cleanly as Given-When-Then tests with zero external dependencies while working smoothly alongside `moonrockz/expect`. Every `EventStore` backend across Phases 1–3 must execute the exact same conformance suite (see [specs/testing-kits/spec.md](specs/testing-kits/spec.md)).

**Decision:**

1. **BDD specification kit (`moonrockz/eventing/testing`):**
   - `given(decider : Decider[C, S, E, R], history : ReadOnlyArray[E]) -> GivenContext[C, S, E, R]`
   - `.when(command : C) -> WhenResult[S, E, R]`
   - Inspection accessors (`outcome() -> Result[ReadOnlyArray[E], R]`, `state_before() -> S`, `state_after() -> S`) so tests using `moonrockz/expect` can assert directly with `expect(...)`.
   - Built-in zero-dependency assertion methods (`then_events(expected : ReadOnlyArray[E]) raise BddAssertionError`, `then_no_events() raise BddAssertionError`, `then_rejected(expected : R) raise BddAssertionError`) requiring `Eq` and `Show` for clear diagnostic messages.
   - Deterministic `FakeClock` (starting at a given `Timestamp`, with `advance(millis)` and `clock() -> Clock`) and `SequentialIdGenerator` (configurable prefix, producing `prefix-1`, `prefix-2`, ..., via `id_generator() -> IdGenerator`).
2. **Shared `EventStore` Conformance Suite (`tests/event-store-conformance/`):**
   - Expose a reusable `ConformanceHarness` struct parameterized by async factory closures returning clean isolated `(EventStore, CheckpointStore, SnapshotStore, FakeClock)` instances per case.
   - Provide individual named conformance check functions plus a single `run_all_conformance_checks(harness)` entry point covering all seven required domains: optimistic concurrency, stream ordering and pagination, idempotent append retry and duplicate `EventId` rejection, `read_all` ordering and `StreamType` filtering, read-time upcasting without mutating stored events, checkpoint persistence and catch-up resumption, and snapshot persistence and `DeciderRunner` reload equivalence.
   - Phase 1 executes the full conformance suite against `InMemoryEventStore` across `wasm`, `wasm-gc`, `js`, and `native`. Phases 2 and 3 import the exact same conformance package and pass their SQLite and PostgreSQL factories.

**Alternatives considered:** Putting the conformance suite inside `pkgs/eventing/` or duplicating tests per backend. Putting it in `pkgs/eventing/` would either prevent using `moonrockz/expect` or violate zero external dependencies; duplicating tests per backend allows behavioral drift between In-Memory, SQLite, and PostgreSQL.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Async tests on `wasm` and `wasm-gc` targets can require a minimal coroutine runner if `moonbitlang/async` is not used on those targets. | Keep `InMemoryEventStore` synchronous methods testable directly on all 4 targets, and verify MoonBit core `async` test execution (`async test`) across `wasm`, `wasm-gc`, `js`, and `native` in Task Group 1 (tracer bullet) before building all runners. |
| `EventId` idempotency rules could diverge subtly between In-Memory, SQLite, and PostgreSQL if under-specified. | Specify exact prefix-match idempotency semantics in [STORE-2](#store-2-typed-eventstoreerror-mapping-and-idempotent-append-retry-semantics-call) and encode both idempotent retry and conflicting duplicate cases in the shared conformance suite (`tests/event-store-conformance/`). |
| Public `StoredEvent::StoredEvent` constructor could let callers forge positions outside a store. | Require already-validated domain types (`EventId`, `StreamId`, `StreamVersion`, `GlobalPosition`, `Timestamp`, `EventMetadata`) in `StoredEvent::StoredEvent`, document it as a store-adapter constructor, and keep `ProposedEvent` strictly separate at every write boundary. |
| Snapshot serialization drift when Decider state evolves across versions. | Pair every `Snapshot` with an explicit `SchemaVersion` and treat snapshots strictly as an optional optimization; on version mismatch or decode failure, callers can safely fall back to full stream fold from `initial`. |
| High-contention streams could hit repeated `ConcurrencyConflict` errors under `DeciderRunner`. | Require a bounded validated `RetryPolicy` (`max_attempts >= 1`) so callers control retry ceilings explicitly and never livelock. |
