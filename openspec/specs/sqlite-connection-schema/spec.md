# sqlite-connection-schema Specification

## Purpose

Defines the typed SQLite storage configuration, target-gated database opening behavior, connection pragma initialization, idempotent strict schema setup, and workspace target isolation for the embedded SQLite eventing adapter.

## Requirements

### Requirement: Validated SQLite storage configuration
When a caller constructs a SQLite storage configuration, the system SHALL represent the storage mode as an explicit choice between in-memory storage and a validated file path paired with a file journal mode, SHALL enforce a non-negative bounded busy timeout, and SHALL require an explicit `Clock` value.

#### Scenario: Empty or reserved file path is rejected
- **WHEN** a caller constructs a file path from an empty string, a string with leading or trailing whitespace, a string with ASCII control characters, or the reserved literal `":memory:"`
- **THEN** construction fails with a typed configuration error naming the violated path rule

#### Scenario: Negative or out-of-range busy timeout is rejected
- **WHEN** a caller constructs a busy timeout from a negative millisecond value or a value above the configured upper bound
- **THEN** construction fails with a typed configuration error naming the invalid timeout value

#### Scenario: In-memory configuration cannot request file WAL mode
- **WHEN** a caller constructs an in-memory SQLite configuration
- **THEN** the configuration type provides no file journal mode field, making WAL mode on an in-memory database unrepresentable

### Requirement: Target-gated database opening and storage modes
The SQLite adapter SHALL support the `native` and `js` targets only, SHALL isolate `wasm` and `wasm-gc` workspace targets from SQLite and async runtime dependencies, and SHALL preserve zero external dependencies on the pure `moonrockz/eventing` core module.

#### Scenario: Native target opens both in-memory and file-backed databases
- **WHEN** a caller opens a SQLite database on the `native` target with either an in-memory configuration or a valid file path configuration
- **THEN** the database opens cleanly and is ready for store operations

#### Scenario: JavaScript target opens in-memory databases and rejects file paths by default
- **WHEN** a caller opens a SQLite database on the `js` target with an in-memory configuration
- **THEN** the database opens cleanly, whereas supplying a file path without a mounted virtual file system fails with a typed unsupported-target-storage error

#### Scenario: Core module and wasm targets remain unaffected
- **WHEN** the workspace builds and tests across `wasm`, `wasm-gc`, `js`, and `native`
- **THEN** `moonrockz/eventing` retains zero external dependencies and `wasm` and `wasm-gc` builds exclude the SQLite adapter module cleanly

### Requirement: Connection pragma initialization
When a SQLite database connection opens, the system SHALL enable foreign key enforcement (`PRAGMA foreign_keys=ON`), SHALL apply the configured busy timeout (`PRAGMA busy_timeout`), and SHALL enable write-ahead logging (`PRAGMA journal_mode=WAL`) for file-backed databases configured with WAL mode.

#### Scenario: File-backed native database enables WAL, foreign keys, and busy timeout
- **WHEN** a file-backed database opens on `native` with default WAL journal mode and a busy timeout of `5000` milliseconds
- **THEN** the connection operates with `foreign_keys = 1`, `busy_timeout = 5000`, and `journal_mode = wal`

#### Scenario: In-memory database enables foreign keys and busy timeout without failing on WAL
- **WHEN** an in-memory database opens on `native` or `js` with a busy timeout of `2000` milliseconds
- **THEN** the connection operates with `foreign_keys = 1` and `busy_timeout = 2000` without attempting to switch an in-memory database into file WAL mode

### Requirement: Idempotent strict schema bootstrap and version guard
When a SQLite database opens, the system SHALL initialize strict tables for events, checkpoints, and snapshots with monotonic global positioning and composite stream uniqueness constraints idempotently, and SHALL reject opening a database whose recorded schema version exceeds the highest version this adapter supports.

#### Scenario: Reopening an existing database preserves all data
- **WHEN** an initialized file-backed database with committed events, checkpoints, and snapshots is closed and opened again
- **THEN** schema initialization succeeds without altering or deleting existing rows

#### Scenario: Newer unsupported schema version fails cleanly on open
- **WHEN** a caller opens a SQLite database whose stored schema version is greater than the adapter's supported version
- **THEN** opening fails with a typed unsupported-schema-version error without modifying database tables

### Requirement: Safe database closing lifecycle
When a caller closes an opened SQLite database, the system SHALL release underlying resources idempotently, and subsequent store operations against that closed database SHALL fail with a typed `EventStoreError::StorageError` rather than panicking.

#### Scenario: Closing a database twice succeeds without error
- **WHEN** a caller invokes `close` on an already-closed SQLite database
- **THEN** the second call returns cleanly without error or panic

#### Scenario: Store operations after close return typed storage errors
- **WHEN** a caller calls `append`, `read_stream`, `read_all`, `stream_version`, checkpoint `load`/`save`, or snapshot `load`/`save` after closing the database
- **THEN** the operation raises `EventStoreError::StorageError`

### Requirement: Exclusive connection serialization across shared database operations
When multiple asynchronous callers share one `SqliteDatabase` instance across event store, checkpoint store, snapshot store, or database SQL helper calls, the system SHALL serialize access through exclusive connection ownership held for the entire transaction boundary (including inline projection hooks), while inline projection handles operate directly on the already-owned connection.

#### Scenario: Concurrent async appends sharing one database serialize cleanly
- **WHEN** append A yields asynchronously inside an inline projection hook while append B starts concurrently on the same `SqliteDatabase`
- **THEN** append B waits until append A commits or rolls back, neither caller hits a nested-transaction error, and append B cannot roll back append A's transaction

#### Scenario: Concurrent reads and checkpoint saves wait for active write transactions
- **WHEN** append A holds an uncommitted write transaction on a `SqliteDatabase` and a concurrent `read_stream`, `read_all`, or `CheckpointStore::save` executes on the same `SqliteDatabase`
- **THEN** the concurrent operation waits until append A finishes and never reads uncommitted rows or joins append A's transaction
