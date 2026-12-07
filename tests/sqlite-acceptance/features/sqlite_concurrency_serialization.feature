Feature: SQLite exclusive connection serialization across concurrent async calls

  Scenario: Yielding inline projection hook serializes concurrent reads, appends, checkpoints, and snapshots in FIFO order
    Given an in-memory SQLite database executing concurrent async calls while append A yields in its inline projection hook
    When the concurrent commit batch finishes
    Then the FIFO execution timeline completes append A before concurrent read, query, append B, checkpoint save, and snapshot save
    And the concurrent stream read observed 1 committed event and inline balance 500
    And the concurrent checkpoint and snapshot saves persisted cleanly

  Scenario: Failing yielding inline projection hook rolls back without exposing uncommitted rows to concurrent readers
    Given an in-memory SQLite database executing concurrent async calls while append C yields and fails in its inline projection hook
    When the concurrent rollback batch finishes
    Then append C failed with StorageError
    And concurrent stream read observed 0 events and no inline balance row for "account-conc-c"
