Feature: JSONL EventStore durability, layouts, manifest guards, recovery, and cross-handle sync

  Scenario: SingleLog store persists events, checkpoints, and snapshots across reopen
    Given a fresh temporary JSONL store directory
    When I append JSON and binary events to a SingleLog store, save a checkpoint and snapshot, and reopen
    Then the reopened SingleLog store preserves all events, metadata, checkpoints, and snapshots losslessly

  Scenario: PerStream store isolates unsafe and case-distinct stream IDs across reopen
    Given a fresh temporary JSONL store directory
    When I append events to streams "session/Agent:42", "CON", "Session-A", and "session-a" in a PerStream store and reopen
    Then each stream is stored in its own safe JSONL file and global read_all returns all four events in commit order

  Scenario: Manifest guards reject layout mismatches and future format versions
    Given a fresh temporary JSONL store directory
    When I initialize a PerStream store and attempt to reopen it with SingleLog or format version 99
    Then layout mismatch raises LayoutMismatch and future format version raises UnsupportedFormatVersion

  Scenario: Torn trailing lines and incomplete batches are repaired under RepairTornTail and rejected under Strict
    Given a fresh temporary JSONL store directory
    When a committed SingleLog file ends with truncated trailing bytes or an incomplete multi-event batch
    Then Strict open fails with CorruptLog without modifying the file while RepairTornTail restores the intact prefix and accepts new appends

  Scenario: Mid-file corruption always fails without discarding committed history
    Given a fresh temporary JSONL store directory
    When a SingleLog file contains a corrupt line before valid committed lines
    Then reopening fails with CorruptLog under RepairTornTail and preserves the raw file bytes unmodified

  Scenario: Concurrent open handles synchronize incremental appends and enforce optimistic concurrency
    Given a fresh temporary JSONL store directory
    When handle A and handle B open the same PerStream directory and interleave appends
    Then handle A observes handle B's external appends and rejects a stale ExpectedVersion with ConcurrencyConflict

  Scenario: Contended exclusive lock fails within LockTimeout
    Given a fresh temporary JSONL store directory
    When an external writer holds the directory lock beyond a 50 ms LockTimeout
    Then opening raises LockTimeout and an already-open store append raises StorageError without hanging
