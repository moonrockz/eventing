Feature: IndexedDB EventStore durability, open guards, sequential inline projections, BroadcastChannel sync, and close lifecycle

  Scenario: Reopening preserves JSON and binary events, metadata, checkpoints, snapshots, and projections
    Given a fresh fake-indexeddb environment
    When I append JSON and binary events with full metadata, update inline projections, save checkpoint and snapshot, and reopen
    Then the reopened store restores every event, metadata entry, checkpoint, snapshot, and projection record losslessly

  Scenario: Open guards enforce schema format version, version bounds, drift checks, availability, and blocking
    Given a fresh fake-indexeddb environment
    When I test unavailable indexedDB, future schema format version upgrade, version too low, missing projection store, foreign database, and blocked upgrade
    Then each invalid open raises its typed IndexedDbOpenError variant without corrupting existing stores

  Scenario: Sequential inline projections observe earlier writes and roll back atomically on failure
    Given a fresh fake-indexeddb environment
    When projection A writes account balance and projection B derives summary or fails on cap or undeclared store
    Then successful appends commit both read models atomically while failures roll back events and earlier projection writes

  Scenario: Idempotent retries and empty batches skip inline projections and notifications
    Given a fresh fake-indexeddb environment
    When I commit a batch, retry the identical batch at its original ExpectedVersion, and append an empty batch
    Then the inline projection runs once and only one CommitNotification is emitted

  Scenario: BroadcastChannel delivers same-tab and cross-tab notifications while filtering untrusted payloads
    Given a fresh fake-indexeddb environment
    When tab A and tab B subscribe on the same database and channel while malformed and other-database messages are posted
    Then both tabs receive valid notifications, ignore untrusted or other-database messages, stop after unsubscribe, and emit zero notifications on conflicts

  Scenario: Explicit close and VersionChange transitions mark the store closed and reject subsequent operations
    Given a fresh fake-indexeddb environment
    When handle A is closed explicitly and handle B experiences a versionchange upgrade from handle C
    Then handle A records Explicit close, handle B records VersionChange close, and both reject subsequent operations with StorageError
