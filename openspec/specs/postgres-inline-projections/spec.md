# postgres-inline-projections Specification

## Purpose

Defines the transactional inline projection hook contract (`PgInlineProjection`) and typed PostgreSQL transaction handle (`PgTx`) that execute read-model updates atomically inside the same database transaction as event appends.

## Requirements

### Requirement: Transactional inline projection execution inside append
When inline projections (`PgInlineProjection`) are registered on a PostgreSQL event store and a non-empty batch of new events is appended, the store SHALL execute each inline projection in registration order inside the exact same PostgreSQL transaction as the event insert so events and read-model updates commit atomically.

#### Scenario: Inline projection updates read model in the same commit
- **WHEN** an inline balance projection is registered and a deposit event is appended to stream `"account-42"`
- **THEN** once `append` returns `AppendResult`, both the recorded event and the updated balance row are visible in PostgreSQL in the same committed transaction

#### Scenario: Multiple inline projections run in deterministic registration order
- **WHEN** two inline projections `A` and `B` are registered in order `[A, B]` and an append commits two events
- **THEN** `A` observes the committed batch inside the transaction before `B`, and both see the exact `StoredEvent[Payload]` values with assigned `StreamVersion` and `GlobalPosition`

### Requirement: Atomic rollback on inline projection failure
When any registered inline projection raises an error during `append`, the store SHALL roll back the entire PostgreSQL transaction so neither the appended events nor any earlier inline projection writes persist, and SHALL propagate the typed `EventStoreError` to the caller.

#### Scenario: Failed inline projection leaves event log and read models unchanged
- **WHEN** inline projection `A` updates a table and inline projection `B` raises an `EventStoreError` during `append`
- **THEN** PostgreSQL rolls back the transaction, the stream version remains unchanged, `A`'s write is not persisted, no `NOTIFY` event is emitted, and the caller receives the typed error

### Requirement: No duplicate inline execution on idempotent retry or empty batch
When `append` resolves as an idempotent retry of already-committed `EventId` values or receives an empty `ProposedEvent` batch, the store SHALL NOT invoke registered inline projections.

#### Scenario: Idempotent append retry skips inline projections
- **WHEN** an append of `[e1]` succeeds and invokes an inline projection once, and the identical append is retried with the same `ExpectedVersion` and `EventId`
- **THEN** the retry returns the original `AppendResult` without invoking the inline projection a second time

### Requirement: Typed PostgreSQL transaction handle for atomic projection writes
The store SHALL expose a typed `PgTx` transaction handle for inline projections and transactional catch-up handlers that supports PostgreSQL `$1`/`$2` parameterized SQL and typed `PgQuery` execution with JSONB operator escaping (`??`, `??|`, `??&`) preserving bind parameters, plus atomic `CheckpointStore` updates inside one PostgreSQL transaction.

#### Scenario: Durable catch-up handler commits read model and checkpoint atomically
- **WHEN** a catch-up projection handler executes read-model SQL and updates `event_progression` through the same `PgTx`
- **THEN** both updates commit together or roll back together if an error occurs before commit

#### Scenario: Inline projection executes mixed positional parameters and JSONB operators
- **WHEN** an inline projection runs `UPDATE account_balances SET balance = $1 WHERE metadata ? $2` through `PgTx`
- **THEN** PostgreSQL binds `$1` and `$2` as parameters and evaluates `?` as the JSONB key-existence operator without placeholder corruption

#### Scenario: Concurrent first-append race with inline projections avoids aborted-transaction errors
- **WHEN** two concurrent callers append to an absent stream while inline projections are registered (or inside `with_transaction`)
- **THEN** unique-violation recovery rolls back or restores its savepoint before post-conflict inspection or `Any` retry so callers receive clean `AppendResult` or `EventStoreError::ConcurrencyConflict` without `SQLSTATE 25P02` errors and without preserving aborted writes
