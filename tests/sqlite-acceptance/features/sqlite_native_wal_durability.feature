Feature: Native SQLite file-backed WAL durability, pragmas, and schema version guard

  Scenario: File-backed native databases activate WAL and DELETE journal modes with configured pragmas
    Given an isolated temporary directory for native SQLite files
    When I open a WAL file-backed database with busy timeout 5000 and a DELETE file-backed database with busy timeout 1200
    Then the WAL database operates with foreign_keys 1, busy_timeout 5000, journal_mode "wal", synchronous 1, and user_version 1
    And the DELETE database operates with foreign_keys 1, busy_timeout 1200, journal_mode "delete", and user_version 1

  Scenario: File-backed WAL database persists events, checkpoints, snapshots, and inline projections across close and reopen
    Given an isolated temporary directory for native SQLite files
    When I commit events, checkpoints, JSON and binary snapshots, and an inline balance update to a WAL file and reopen it
    Then the reopened WAL database preserves all events, metadata, binary payloads, idempotent retry coordinates, and monotonic positions
    And the reopened WAL database preserves the inline balance 500, checkpoint position 12, and binary snapshot at version 20

  Scenario: Opening a database with an unsupported newer schema version fails without modifying the file
    Given an isolated temporary directory with a legacy database at PRAGMA user_version 2
    When I attempt to open the newer-schema database through SqliteDatabase::open
    Then opening fails with UnsupportedSchemaVersion found 2 max_supported 1
    And the database file keeps user_version 2, journal_mode "delete", zero eventing tables, and its legacy marker row
