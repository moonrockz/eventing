Feature: PostgreSQL transactional inline projection hooks and typed PgTx handle

  Scenario: Single-transaction commit visibility for inline balance projection and deferred notification
    Given a PostgreSQL test case with inline projection tables and notification listener
    When I append a deposit batch to stream "account-42" with an inline balance projection
    Then stream "account-42" has version 2 and committed balance 750
    And the deferred PostgreSQL notification was delivered with stream "account-42" and event count 2

  Scenario: Multiple inline projections execute in deterministic registration order inside one transaction
    Given a PostgreSQL test case with ordered inline projections A and B
    When I append two opening and deposit events to stream "account-order"
    Then projection A ran before projection B with exact StreamVersion and GlobalPosition values
    And projection B observed projection A's balance write of 600 inside the same transaction

  Scenario: Failed second inline projection rolls back events, earlier writes, and deferred notification atomically
    Given a PostgreSQL test case where inline projection A writes and inline projection B fails
    When I attempt to append an opening event of 900 to stream "account-rollback"
    Then the failing inline append raised StorageError
    And stream "account-rollback" has no recorded events and no persisted balance row
    And no PostgreSQL notification was emitted for the rolled-back append

  Scenario: Concurrent first-append races with inline projections and with_transaction avoid SQLSTATE 25P02 errors
    Given a PostgreSQL test case exercising concurrent NoStream and Any first-append races
    When concurrent writers race with inline projections enabled and inside with_transaction
    Then the NoStream race with inline projections commits exactly one writer and returns ConcurrencyConflict without SQLSTATE 25P02
    And the Any race with inline projections commits both batches consecutively with combined balance 350 and zero conflicts
    And the with_transaction NoStream and Any races plus caught duplicate EventId savepoint recovery keep outer transactions healthy without SQLSTATE 25P02

  Scenario: Idempotent append retry, empty batch, and conflict skip inline projections and notifications
    Given a PostgreSQL test case with a counted inline projection and notification listener
    When I append an initial batch, retry it idempotently, append an empty batch, and attempt a conflicting append
    Then the idempotent retry returned the identical AppendResult without invoking the hook again
    And the inline projection invocation count is 1 with committed balance 500
    And only 1 PostgreSQL notification was emitted across all four calls

  Scenario: PgTx executes mixed positional bind parameters with JSONB existence operators safely
    Given a PostgreSQL test case with a JSONB metadata column on the read-model table
    When an inline projection updates and queries rows using mixed positional parameters and JSONB operators through PgTx
    Then PostgreSQL bound positional parameters and evaluated JSONB existence operators without placeholder corruption

  Scenario: Durable catch-up handler commits and rolls back read model and checkpoint atomically via PgTx
    Given a PostgreSQL test case for transactional catch-up read-model and checkpoint writes
    When a catch-up handler commits batch 1 and then rolls back batch 2 inside with_transaction
    Then the committed read-model balance is 400 and checkpoint is at GlobalPosition 10
    And the rolled-back batch left both the read-model balance and checkpoint unchanged

  Scenario: Escaped PgTx handles are invalidated after apply, with_transaction, and mid-query cancellation
    Given a PostgreSQL test case that captures PgTx handles from inline apply, with_transaction, and a cancelled transaction
    When the escaped PgTx handles are invoked after transaction completion and append_in_tx is attempted inside inline apply
    Then every operation on an escaped PgTx handle raises StorageError
    And calling append_in_tx inside an inline projection hook raises StorageError and rolls back atomically
    And cancelling a slow with_transaction rolls back uncommitted writes, invalidates its PgTx, and leaks zero pooled connections
