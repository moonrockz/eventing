Feature: SQLite connection pragmas, code 2067 normalization, and close lifecycle

  Scenario: In-memory SQLite database applies foreign keys, custom busy timeout, and schema version pragmas
    Given an in-memory SQLite database opened with a busy timeout of 2000 milliseconds
    When I inspect active connection pragmas
    Then foreign_keys is 1, busy_timeout is 2000, and user_version is 1

  Scenario: Code 2067 unique-constraint violations normalize to DuplicateEventId or ConcurrencyConflict
    Given an in-memory SQLite database for error normalization
    When I commit event "evt-shared" on stream "account-1"
    And I attempt to append a batch containing duplicate EventId "evt-intra" on stream "account-2"
    And I attempt to reuse "evt-shared" on stream "account-2"
    And I attempt to reuse "evt-shared" at Exact version 1 on stream "account-1"
    And I attempt a stale NoStream append with a different EventId on stream "account-1"
    Then the intra-batch duplicate failed with DuplicateEventId "evt-intra" on "account-2"
    And the cross-stream code 2067 violation normalized to DuplicateEventId "evt-shared" on "account-2"
    And the same-stream code 2067 violation normalized to DuplicateEventId "evt-shared" on "account-1"
    And the stale expectation normalized to ConcurrencyConflict on "account-1" with actual version 1
    And stream "account-2" still has no recorded events

  Scenario: Closing a SQLite database is idempotent and subsequent store operations fail with StorageError
    Given an in-memory SQLite database for close lifecycle checks
    When I close the database twice
    Then the database reports closed
    And subsequent event, checkpoint, and snapshot store calls raise StorageError
