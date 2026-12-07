Feature: Pure BDD Given-When-Then Decider specification kit and deterministic test doubles

  Scenario: then_events succeeds when emitted events match expected sequence
    Given a bank account specification history opened with 100
    When I issue a Deposit of 50 through the BDD specification kit
    Then then_events passes for a deposit of 50
    And the inspectable state transitions from open 100 to open 150

  Scenario: then_no_events distinguishes accepted no-op from rejection and non-empty emits
    Given a bank account specification history opened with 100 and closed
    When I issue Close through the BDD specification kit
    Then then_no_events passes and marks the state terminal

  Scenario: then_no_events fails on rejection and non-empty emits with diagnostic errors
    Given an empty bank account specification history
    When I issue Close through the BDD specification kit
    Then then_no_events fails with UnexpectedRejection

  Scenario: then_rejected verifies exact typed domain rejection
    Given a bank account specification history opened with 100
    When I issue a Withdraw of 250 through the BDD specification kit
    Then then_rejected passes for insufficient funds with balance 100 and requested 250
    And then_rejected fails with RejectionMismatch for a different rejection

  Scenario: FakeClock advances only when explicitly stepped
    Given a FakeClock initialized at 1000 milliseconds
    When I read the clock twice, advance by 1000 milliseconds, and read again
    Then the first two reads equal 1000 and the third read equals 2000

  Scenario: SequentialIdGenerator emits deterministic prefixed EventIds
    Given a SequentialIdGenerator with prefix "bank"
    When I generate 3 identifiers through IdGenerator
    Then the generated identifiers are "bank-1", "bank-2", and "bank-3"
