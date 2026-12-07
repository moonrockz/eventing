Feature: EventCodec serialization and read-time Upcaster schema evolution

  Scenario: Encoded event round-trips through decode
    Given the bank account event codec
    When I encode and decode a deposit of 500 EUR
    Then the decoded event is a deposit of 500 EUR

  Scenario: Renamed internal type retains wire compatibility
    Given the bank account event codec
    When I encode an opened event for "Ada"
    Then the encoded wire event type is "account.opened.v1"
    And the renamed ledger codec decodes the wire event for holder "Ada"

  Scenario: Unknown event type fails with typed error
    Given the bank account event codec
    When I decode an event with unknown type "account.unknown.v9"
    Then decoding fails with UnknownEventType "account.unknown.v9"

  Scenario: Incompatible payload variant fails with typed error
    Given the bank account event codec
    When I decode an "account.opened.v1" event with a binary payload
    Then decoding fails with PayloadMismatch expecting Json instead of Binary for "account.opened.v1"

  Scenario: Malformed payload fails with typed error
    Given the bank account event codec
    When I decode a v2 deposit missing the amount field
    Then decoding fails with MalformedPayload for "account.deposited.v2"

  Scenario: Unmatched event passes through unchanged
    Given a v1 to v2 deposit upcaster
    When I apply the upcaster to an unmatched "account.closed.v1" event
    Then the upcasted event type remains "account.closed.v1"

  Scenario: Multi-step schema evolution chains in order
    Given an ordered v1 to v2 to v3 deposit upcaster pipeline
    When I apply the upcaster to a v1 deposit of 500
    Then the upcasted event type is "account.deposited.v3"
    And the upcasted minor amount is 50000 in "USD"

  Scenario: Empty upcaster pipeline acts as identity
    Given an empty upcaster pipeline
    When I apply the upcaster to a v1 deposit of 250
    Then the upcasted event type remains "account.deposited.v1"
    And the upcasted raw amount remains 250

  Scenario: Historical v1 event decodes as current domain event without mutating the store
    Given an in-memory event store with a v1 deposit of 500 in stream "account-42"
    And the bank account event codec paired with a v1 to v2 deposit upcaster
    When I load and decode stream "account-42"
    Then the caller receives a decoded deposit of 500 USD
    And a raw read of stream "account-42" still has event type "account.deposited.v1" and amount 500
