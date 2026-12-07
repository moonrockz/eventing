Feature: DeciderRunner command execution and Live and Checkpointed projection runners

  Scenario: Accepted idempotent no-op skips store append
    Given a bank account runner with stream "account-42" opened with 100 and closed
    When I execute Close on stream "account-42"
    Then the command outcome is NoOp with balance 100
    And the event store recorded no additional append

  Scenario: Domain rejection skips store append
    Given a bank account runner with stream "account-42" opened with 100
    When I execute Withdraw of 250 on stream "account-42"
    Then the command outcome is Rejected for insufficient funds with balance 100
    And the event store recorded no additional append

  Scenario: Concurrency conflict retries within configured RetryPolicy and succeeds
    Given a bank account runner with stream "account-42" opened with 100 and retry limit 2
    And a concurrent deposit of 25 occurs before the first append attempt
    When I execute Deposit of 50 on stream "account-42"
    Then the command outcome is Accepted with open balance 175
    And the runner attempted 2 appends

  Scenario: Concurrency conflict propagates once RetryPolicy is exhausted
    Given a bank account runner with stream "account-42" opened with 100 and retry limit 2
    And every append attempt faces a concurrent deposit of 1
    When I execute Deposit of 50 on stream "account-42"
    Then command execution fails with ConcurrencyConflict on stream "account-42"
    And the runner attempted 2 appends

  Scenario: Snapshot accelerates DeciderRunner reload without changing folded state
    Given stream "account-42" has 8 persisted events starting from 100 with seven deposits of 10
    And a Decider snapshot exists for "account-42" at version 5 with open balance 140
    When I execute Deposit of 30 on stream "account-42" with snapshots enabled
    Then the command outcome is Accepted with open balance 200
    And stream reads started from version 6

  Scenario: Live projection computes current read state without checkpointing
    Given stream "account-42" has events opening with 100, depositing 50 via v1, and withdrawing 20
    When I run a Live balance projection over stream "account-42"
    Then the Live balance is 130 across 3 events

  Scenario: Live projection resumes from a Snapshot carrying state and version
    Given stream "account-42" has 5 persisted events starting from 100 with four deposits of 25
    And a Live balance snapshot exists for "account-42" at version 3 with balance 150 and 3 events
    When I run a Live balance projection over stream "account-42" with snapshots enabled
    Then the Live balance is 200 across 5 events
    And stream reads started from version 4

  Scenario: Catch-up projection resumes strictly after its saved checkpoint with durable handler state
    Given an event store with 3 account events and 1 order event
    When I run the "account-balances" catch-up projection with batch size 2
    And 2 more account events are appended and the projection restarts
    And I run the "account-balances" catch-up projection with batch size 2
    Then the checkpoint for "account-balances" is at global position 6
    And the durable projection processed 5 account events without replaying prior positions

  Scenario: Failed catch-up batch does not advance checkpoint
    Given an event store with 3 account events processed by "account-balances"
    And 2 more account events are appended while the durable handler fails on global position 5
    When I run the "account-balances" catch-up projection with batch size 2
    Then catch-up fails with StorageError and checkpoint for "account-balances" remains 3
    When the handler failure is cleared and I re-run "account-balances"
    Then the checkpoint for "account-balances" is at global position 5
    And the durable projection processed 5 account events without replaying prior positions
