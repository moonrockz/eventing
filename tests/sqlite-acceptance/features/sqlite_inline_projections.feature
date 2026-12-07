Feature: SQLite transactional inline projection hooks

  Scenario: Multiple inline projection hooks execute in order and commit atomically
    Given an in-memory SQLite database with inline projection tables
    And ordered inline projection hooks A and B registered on the event store
    When I append an opening event of 500 to stream "account-42"
    Then stream "account-42" has version 1
    And the inline balance for "account-42" is 500
    And hook B observed hook A's write of 500 in the same transaction

  Scenario: Failing second inline hook rolls back events and first hook writes atomically
    Given an in-memory SQLite database with inline projection tables
    And ordered inline projection hooks where hook B fails with a storage error
    When I attempt to append an opening event of 750 to stream "account-rollback"
    Then the append fails with StorageError
    And stream "account-rollback" has no recorded events
    And no inline balance row exists for "account-rollback"

  Scenario: Concurrency conflict and empty batch skip inline projection hooks
    Given an in-memory SQLite database with inline projection tables
    And a counted inline balance projection hook registered on the event store
    When I append an opening event of 200 to stream "account-skip"
    And I attempt a conflicting NoStream append of 999 to stream "account-skip"
    And I append an empty batch at Exact version 1 to stream "account-skip"
    Then the last append failed with ConcurrencyConflict on "account-skip"
    And the inline projection hook invocation count is 1
    And the inline balance for "account-skip" is 200

  Scenario: Idempotent append retry returns original coordinates without re-applying inline projections
    Given an in-memory SQLite database with inline projection tables
    And a counted inline balance projection hook registered on the event store
    When I append the initial batch of 200 and 300 to stream "account-idem"
    And I retry the identical initial batch on stream "account-idem" after advancing the clock
    Then the retry returns the identical AppendResult
    And the inline projection hook invocation count is 1
    And the inline balance for "account-idem" is 500
    And stream "account-idem" contains 2 events

  Scenario: Escaped SqliteTransaction handle fails deterministically after apply returns
    Given an in-memory SQLite database with inline projection tables
    And an inline projection hook that retains its transaction handle
    When I append an opening event of 100 to stream "account-escape"
    Then invoking the escaped transaction handle raises StorageError
