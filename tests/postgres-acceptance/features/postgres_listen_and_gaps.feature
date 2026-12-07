Feature: PostgreSQL dedicated LISTEN/NOTIFY listener and sequence-gap-aware catch-up watermark

  Scenario: Dedicated notification listener delivers every committed notification under concurrent query-pool traffic
    Given a PostgreSQL test case with a dedicated PgNotificationListener and active query pool
    When 12 committed appends execute alongside concurrent query-pool traffic
    Then the listener uses a dedicated backend session separate from pooled query connections
    And all 12 typed EventNotification values arrive with exact stream and GlobalPosition metadata and zero dropped frames

  Scenario: Rolled-back appends emit no PostgreSQL notification
    Given a PostgreSQL test case with a dedicated PgNotificationListener on a configured channel
    When a conflict, a failed inline projection, and a rolled-back with_transaction attempt to append
    Then no notification arrives for any rolled-back append
    And a subsequent committed append still wakes the same listener cleanly

  Scenario: Notification listener supports clean TimedOut, concurrent Closed, and external cancellation shutdown
    Given a PostgreSQL test case exercising idle timeouts, explicit close, and task cancellation on PgNotificationListener
    When the listener times out while idle, is closed concurrently during an active wait, and is cancelled externally
    Then the idle wait returns TimedOut and leaves the dedicated connection usable for later notifications
    And closing concurrently unblocks the active wait promptly with Closed
    And cancelling an active wait releases the dedicated connection immediately

  Scenario: Delayed concurrent BIGSERIAL commit exceeding stall warning threshold is delivered in strict order
    Given a PostgreSQL test case with GapAwareCatchUp and a slow concurrent writer holding seq_id 2
    When a faster writer commits seq_id 3 and elapsed time exceeds stall_warning_threshold before writer A commits seq_id 2
    Then catch-up holds the checkpoint at 1 and reports HoldingGap then WaitingForActiveWriters without skipping seq_id 2
    And once writer A commits seq_id 2 catch-up delivers positions 2 and 3 in strict order and saves checkpoint 3

  Scenario: Permanent rolled-back BIGSERIAL gap advances only after pg_snapshot_xmin proves transaction completion
    Given a PostgreSQL test case with GapAwareCatchUp and a concurrent writer that allocates seq_id 2 and later rolls back
    When a faster writer commits seq_id 3 while writer A is still active and writer A then rolls back
    Then catch-up holds checkpoint 1 while writer A remains active even past stall_warning_threshold
    And once writer A rolls back and pg_snapshot_xmin reaches observed_xmax catch-up skips permanent gap 2, delivers 3, and saves checkpoint 3
