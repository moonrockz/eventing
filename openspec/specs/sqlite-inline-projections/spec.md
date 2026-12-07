# sqlite-inline-projections Specification

## Purpose

Defines transactional inline projection hooks that execute read-model SQL updates inside the exact same `BEGIN IMMEDIATE` SQLite transaction as `EventStore::append`, guaranteeing atomic consistency between committed events and inline read models.

## Requirements

### Requirement: Transactional inline projection execution during append
When one or more inline projection hooks are registered on a SQLite event store and `append` inserts a non-empty batch of new events, the system SHALL execute every registered hook inside the same `BEGIN IMMEDIATE` transaction before committing, passing the newly recorded `StoredEvent[Payload]` sequence with finalized `StreamVersion`, `GlobalPosition`, and `Timestamp` values.

#### Scenario: Inline read-model writes commit atomically with appended events
- **WHEN** an inline balance projection hook updates an `account_balances` table during `append` on stream `"account-42"`
- **THEN** both the appended rows in `eventing_events` and the updated balance row in `account_balances` become visible together upon commit and persist across database reopens

#### Scenario: Multiple inline projection hooks execute in registration order
- **WHEN** hook A and hook B are registered in that order on the SQLite event store and a batch is appended
- **THEN** hook A completes before hook B runs inside the same transaction, and hook B can observe writes made by hook A

### Requirement: Atomic rollback on inline projection failure
When any registered inline projection hook raises an error during `append`, the system SHALL roll back the enclosing `BEGIN IMMEDIATE` transaction so neither the appended events nor any writes from earlier inline projection hooks persist, and SHALL propagate the typed `EventStoreError` to the caller.

#### Scenario: Failing second hook rolls back events and first hook writes
- **WHEN** hook A writes a read-model row and hook B raises `EventStoreError::StorageError` during `append`
- **THEN** the transaction rolls back completely, `eventing_events` contains zero new rows from the batch, hook A's read-model write is undone, and `append` raises the error from hook B

#### Scenario: Concurrency conflict skips inline projection hooks
- **WHEN** `append` fails its `ExpectedVersion` precondition check with `EventStoreError::ConcurrencyConflict`
- **THEN** zero inline projection hooks are invoked and no read-model tables are modified

### Requirement: Exactly-once invocation across retries and empty batches
When `append` handles an idempotent retry of an already-committed `EventId` batch or an empty `events` batch, the system SHALL NOT invoke registered inline projection hooks.

#### Scenario: Idempotent append retry does not re-apply inline projections
- **WHEN** a batch `[e1, e2]` commits once (incrementing an inline projection balance by `500`) and the identical `append` call is retried with the same `EventId` sequence and pre-append `ExpectedVersion`
- **THEN** the retry returns the original `AppendResult` without invoking inline projection hooks a second time, leaving the balance at `500`

#### Scenario: Empty append batch does not invoke inline projections
- **WHEN** `append` succeeds with an empty `events` array `[]`
- **THEN** zero inline projection hooks are invoked

### Requirement: Scoped transaction handle for inline projections
The system SHALL pass inline projection hooks a scoped SQLite transaction handle that supports parameterized SQL execution and queries within the active write transaction while preventing hooks from issuing standalone transaction commit or rollback lifecycle calls through the handle.

#### Scenario: Hook executes parameterized SQL through the scoped transaction handle
- **WHEN** an inline projection hook runs parameterized `INSERT`, `UPDATE`, or `SELECT` statements via the provided transaction handle
- **THEN** the statements execute on the active `BEGIN IMMEDIATE` connection and participate in the store's commit or rollback boundary
