# testing-kits Specification

## Purpose

Defines the zero-dependency BDD Given-When-Then `Decider` specification kit for pure domain tests and the shared backend-agnostic `EventStore` Conformance Suite reused across in-memory, SQLite, and PostgreSQL stores.

## Requirements

### Requirement: Pure BDD Given-When-Then Decider specification kit
The system SHALL provide a pure Given-When-Then specification kit (`given` -> `when` -> `then_events`, `then_no_events`, `then_rejected`) with zero external dependencies that executes any `Decider[C, S, E, R]` purely and exposes inspectable outcomes usable with `moonrockz/expect`.

#### Scenario: then_events succeeds when emitted events match expected sequence
- **WHEN** a test runs `given(decider, history).when(command).then_events(expected)` and `decide` emits events equal to `expected`
- **THEN** the specification passes without error

#### Scenario: then_no_events distinguishes accepted no-op from rejection
- **WHEN** a test calls `then_no_events()` after a command returns `Ok([])`
- **THEN** the specification passes, whereas returning `Err(rejection)` or non-empty `Ok(events)` fails with a diagnostic mismatch error

#### Scenario: then_rejected verifies exact typed domain rejection
- **WHEN** a test calls `then_rejected(expected_rejection)` after `decide` returns `Err(actual)`
- **THEN** the specification passes only when `actual == expected_rejection` and fails with both expected and actual outcomes otherwise

### Requirement: Deterministic test doubles for Clock and IdGenerator
The testing kit SHALL provide deterministic `Clock` and `IdGenerator` doubles (a controllable fake clock and a sequential identifier generator) with zero external dependencies for reproducible tests across all four targets.

#### Scenario: Fake clock advances only when explicitly stepped
- **WHEN** a test reads the fake clock twice without advancing it, then advances it by `1000` milliseconds
- **THEN** the first two reads return the initial `Timestamp` and the third read returns `initial + 1000` milliseconds

### Requirement: Shared backend-agnostic EventStore Conformance Suite
The workspace SHALL provide a shared `EventStore` Conformance Suite under `tests/event-store-conformance/` parameterized by a store factory so any `EventStore`, `CheckpointStore`, and `SnapshotStore` implementation executes the identical contract suite.

#### Scenario: Conformance suite verifies all seven contract areas
- **WHEN** the conformance suite runs against a backend factory
- **THEN** it verifies optimistic concurrency, stream ordering and pagination, idempotent append retry, `read_all` global ordering and category filtering, read-time upcasting, checkpoint persistence and catch-up resumption, and snapshot persistence and reload equivalence

#### Scenario: InMemoryEventStore passes the full conformance suite on all targets
- **WHEN** `tests/event-store-conformance/` executes against `InMemoryEventStore`
- **THEN** every conformance check runs and passes on `wasm`, `wasm-gc`, `js`, and `native` with non-zero executed tests on every target
