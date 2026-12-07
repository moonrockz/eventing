///|
/// Highest SQLite `PRAGMA user_version` schema revision supported by this adapter.
let current_schema_version : Int32 = 1

///|
/// DDL for the `STRICT` SQLite event log table with monotonic `GlobalPosition` and
/// composite `(stream_id, stream_version)` optimistic concurrency enforcement.
let create_events_table_sql : String =
  #|CREATE TABLE IF NOT EXISTS eventing_events (
  #|  global_position INTEGER PRIMARY KEY AUTOINCREMENT,
  #|  event_id        TEXT    NOT NULL UNIQUE,
  #|  stream_id       TEXT    NOT NULL,
  #|  stream_type     TEXT,
  #|  stream_version  INTEGER NOT NULL CHECK (stream_version >= 1),
  #|  event_type      TEXT    NOT NULL,
  #|  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  #|  recorded_at     INTEGER NOT NULL CHECK (recorded_at >= 0),
  #|  correlation_id  TEXT,
  #|  causation_id    TEXT,
  #|  metadata_json   TEXT    NOT NULL,
  #|  payload_kind    TEXT    NOT NULL CHECK (payload_kind IN ('json', 'binary')),
  #|  content_type    TEXT,
  #|  payload_json    TEXT,
  #|  payload_blob    BLOB,
  #|  UNIQUE (stream_id, stream_version),
  #|  CHECK (
  #|    (payload_kind = 'json' AND payload_json IS NOT NULL AND payload_blob IS NULL AND content_type IS NULL) OR
  #|    (payload_kind = 'binary' AND payload_json IS NULL AND payload_blob IS NOT NULL AND content_type IS NOT NULL)
  #|  )
  #|) STRICT;

///|
/// Category index accelerating `read_all` queries filtered by `StreamType`.
let create_events_stream_type_index_sql : String =
  #|CREATE INDEX IF NOT EXISTS idx_eventing_events_stream_type_global_pos
  #|  ON eventing_events (stream_type, global_position)
  #|  WHERE stream_type IS NOT NULL;

///|
/// DDL for the `STRICT` SQLite projection checkpoints table.
let create_checkpoints_table_sql : String =
  #|CREATE TABLE IF NOT EXISTS eventing_checkpoints (
  #|  projection_name TEXT    PRIMARY KEY,
  #|  global_position INTEGER NOT NULL CHECK (global_position >= 1),
  #|  updated_at      INTEGER NOT NULL CHECK (updated_at >= 0)
  #|) STRICT;

///|
/// DDL for the `STRICT` SQLite stream snapshots table.
let create_snapshots_table_sql : String =
  #|CREATE TABLE IF NOT EXISTS eventing_snapshots (
  #|  stream_id       TEXT    PRIMARY KEY,
  #|  stream_version  INTEGER NOT NULL CHECK (stream_version >= 1),
  #|  schema_version  INTEGER NOT NULL CHECK (schema_version >= 1),
  #|  payload_kind    TEXT    NOT NULL CHECK (payload_kind IN ('json', 'binary')),
  #|  content_type    TEXT,
  #|  payload_json    TEXT,
  #|  payload_blob    BLOB,
  #|  recorded_at     INTEGER NOT NULL CHECK (recorded_at >= 0),
  #|  CHECK (
  #|    (payload_kind = 'json' AND payload_json IS NOT NULL AND payload_blob IS NULL AND content_type IS NULL) OR
  #|    (payload_kind = 'binary' AND payload_json IS NULL AND payload_blob IS NOT NULL AND content_type IS NOT NULL)
  #|  )
  #|) STRICT;

///|
/// An opened embedded SQLite database handle backing `SqliteEventStore`, `SqliteCheckpointStore`,
/// and `SqliteSnapshotStore`.
///
/// Serializes all store operations, SQL helpers, and `close()` through a single FIFO exclusive
/// connection gate so concurrent async callers never interleave on the shared SQLite connection.
pub struct SqliteDatabase {
  priv driver : @moonsqlite.SqliteDriver
  priv clock : @eventing.Clock
  priv gate : @async.Mutex
  priv mut closed : Bool
}

///|
/// Resolve the SQLite DSN for `storage` on `target`, raising `UnsupportedTargetStorage` when
/// file-backed storage is requested on a target without a mounted file system.
fn validate_storage_for_target(
  storage : SqliteStorage,
  target : String,
  supports_file_storage : Bool,
) -> String raise SqliteOpenError {
  match storage {
    Memory => ":memory:"
    File(path~, ..) =>
      if supports_file_storage {
        path.as_string()
      } else {
        raise SqliteOpenError::UnsupportedTargetStorage(
          target~,
          reason="file-backed SQLite storage '\{path}' is not supported on the \{target} target without a mounted virtual file system; use SqliteConfig::in_memory",
        )
      }
  }
}

///|
fn rollback_quietly(driver : @moonsqlite.SqliteDriver) -> Unit {
  try driver.execute("ROLLBACK", []) |> ignore catch {
    _ => ()
  }
}

///|
/// Read the database's `PRAGMA user_version` integer.
fn read_user_version(
  driver : @moonsqlite.SqliteDriver,
) -> Int32 raise SqliteOpenError {
  let rows = driver.query("PRAGMA user_version", []) catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  if rows.is_empty() {
    raise SqliteOpenError::DriverError(
      reason="PRAGMA user_version returned no row",
    )
  }
  rows[0].int(0) catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
}

///|
/// Verify that `found` is within `0..=current_schema_version`.
fn ensure_supported_schema_version(found : Int32) -> Unit raise SqliteOpenError {
  if found < 0 || found > current_schema_version {
    raise SqliteOpenError::UnsupportedSchemaVersion(
      found~,
      max_supported=current_schema_version,
    )
  }
}

///|
/// Run idempotent `STRICT` DDL initialization inside an explicit `BEGIN IMMEDIATE` transaction
/// guarded by `PRAGMA user_version`.
fn bootstrap_schema(
  driver : @moonsqlite.SqliteDriver,
) -> Unit raise SqliteOpenError {
  ignore(
    driver.execute("BEGIN IMMEDIATE", []) catch {
      err => raise SqliteOpenError::DriverError(reason=err.to_string())
    },
  )
  let mut in_tx = true
  errdefer (if in_tx { rollback_quietly(driver) })
  let schema_version = read_user_version(driver)
  ensure_supported_schema_version(schema_version)
  try {
    driver.execute(create_events_table_sql, []) |> ignore
    driver.execute(create_events_stream_type_index_sql, []) |> ignore
    driver.execute(create_checkpoints_table_sql, []) |> ignore
    driver.execute(create_snapshots_table_sql, []) |> ignore
    if schema_version == 0 {
      driver.execute("PRAGMA user_version = \{current_schema_version}", [])
      |> ignore
    }
    driver.execute("COMMIT", []) |> ignore
  } catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  in_tx = false
}

///|
/// Apply connection pragmas, validate `PRAGMA user_version`, and bootstrap the `STRICT` schema
/// inside an explicit `BEGIN IMMEDIATE` transaction.
///
/// Checks `PRAGMA user_version` before modifying journal mode or opening a write transaction so
/// databases with an unsupported schema version are never modified on disk.
fn initialize_connection(
  driver : @moonsqlite.SqliteDriver,
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  errdefer driver.close()
  try {
    driver.execute("PRAGMA foreign_keys = ON", []) |> ignore
    let timeout_ms = config.busy_timeout().millis()
    driver.execute("PRAGMA busy_timeout = \{timeout_ms}", []) |> ignore
  } catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  let initial_version = read_user_version(driver)
  ensure_supported_schema_version(initial_version)
  match config.storage() {
    Memory => ()
    File(journal_mode=Wal, ..) => {
      let rows = driver.query("PRAGMA journal_mode = WAL", []) catch {
        err => raise SqliteOpenError::DriverError(reason=err.to_string())
      }
      let active_mode = if rows.is_empty() {
        ""
      } else {
        rows[0].text(0) catch {
          err => raise SqliteOpenError::DriverError(reason=err.to_string())
        }
      }
      if active_mode.to_lower() != "wal" {
        raise SqliteOpenError::DriverError(
          reason="SQLite did not activate WAL journal mode (got '\{active_mode}')",
        )
      }
      try driver.execute("PRAGMA synchronous = NORMAL", []) |> ignore catch {
        err => raise SqliteOpenError::DriverError(reason=err.to_string())
      }
    }
    File(journal_mode=Delete, ..) => {
      let rows = driver.query("PRAGMA journal_mode = DELETE", []) catch {
        err => raise SqliteOpenError::DriverError(reason=err.to_string())
      }
      let active_mode = if rows.is_empty() {
        ""
      } else {
        rows[0].text(0) catch {
          err => raise SqliteOpenError::DriverError(reason=err.to_string())
        }
      }
      if active_mode.to_lower() != "delete" {
        raise SqliteOpenError::DriverError(
          reason="SQLite did not activate DELETE journal mode (got '\{active_mode}')",
        )
      }
    }
  }
  bootstrap_schema(driver)
  SqliteDatabase::{
    driver,
    clock: config.clock(),
    gate: @async.Mutex(),
    closed: false,
  }
}

///|
/// Return whether this `SqliteDatabase` has been closed.
pub fn SqliteDatabase::is_closed(self : SqliteDatabase) -> Bool {
  self.closed
}

///|
/// Close the underlying SQLite connection idempotently after waiting for any in-flight operation
/// holding the connection gate to finish.
///
/// Protected against task cancellation so `defer db.close()` always drains and releases the
/// underlying SQLite handle cleanly. Subsequent store operations against this database fail with
/// `EventStoreError::StorageError`.
pub async fn SqliteDatabase::close(
  self : SqliteDatabase,
) -> Unit noraise + nocancel {
  @async.protect_from_cancel(() => {
    self.gate.acquire()
    defer self.gate.release()
    if !self.closed {
      self.closed = true
      self.driver.close()
    }
  }) catch {
    _ => ()
  }
}

///|
/// Create a `SqliteEventStore` backed by this database connection with optional ordered
/// `inline_projections` hooks executed inside each `append` `BEGIN IMMEDIATE` transaction.
pub fn SqliteDatabase::event_store(
  self : SqliteDatabase,
  inline_projections~ : ReadOnlyArray[&SqliteInlineProjection] = [],
) -> SqliteEventStore {
  SqliteEventStore::{ db: self, inline_projections, }
}

///|
/// Create a `SqliteCheckpointStore` backed by this database connection.
pub fn SqliteDatabase::checkpoint_store(
  self : SqliteDatabase,
) -> SqliteCheckpointStore {
  SqliteCheckpointStore::{ db: self, }
}

///|
/// Create a `SqliteSnapshotStore` backed by this database connection.
pub fn SqliteDatabase::snapshot_store(
  self : SqliteDatabase,
) -> SqliteSnapshotStore {
  SqliteSnapshotStore::{ db: self, }
}

///|
/// Execute a parameterized SQL statement against this database through its exclusive FIFO
/// connection gate and return the number of affected rows.
///
/// Intended for creating and maintaining caller-owned inline projection tables outside `append`.
/// `sql` accepts arbitrary caller-authored SQLite SQL. Never call this method from inside a
/// `SqliteInlineProjection::apply` hook (use the provided `SqliteTransaction` instead).
pub async fn SqliteDatabase::execute(
  self : SqliteDatabase,
  sql : String,
  params : ReadOnlyArray[@moondb.Value],
) -> Int64 raise @eventing.EventStoreError {
  self.with_connection_sync(driver => {
    let result = driver.execute(sql, to_param_array(params)) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    result.rows_affected
  })
}

///|
/// Execute a parameterized SQL query against this database through its exclusive FIFO connection
/// gate and return all matching rows as an immutable `ReadOnlyArray`.
///
/// Intended for querying caller-owned read-model tables safely alongside concurrent appends.
/// `sql` accepts arbitrary caller-authored SQLite SQL. Never call this method from inside a
/// `SqliteInlineProjection::apply` hook (use the provided `SqliteTransaction` instead).
pub async fn SqliteDatabase::query(
  self : SqliteDatabase,
  sql : String,
  params : ReadOnlyArray[@moondb.Value],
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  self.with_connection_sync(driver => {
    let rows = driver.query(sql, to_param_array(params)) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    ReadOnlyArray::from_array(rows)
  })
}

///|
/// Execute a parameterized SQL query against this database through its exclusive FIFO connection
/// gate and return the first matching row, or `None` when no rows match.
///
/// Intended for single-row lookups against caller-owned read-model tables safely alongside
/// concurrent appends. `sql` accepts arbitrary caller-authored SQLite SQL. Never call this method
/// from inside a `SqliteInlineProjection::apply` hook (use the provided `SqliteTransaction`
/// instead).
pub async fn SqliteDatabase::query_one(
  self : SqliteDatabase,
  sql : String,
  params : ReadOnlyArray[@moondb.Value],
) -> @moondb.Row? raise @eventing.EventStoreError {
  let rows = self.query(sql, params)
  if rows.is_empty() {
    None
  } else {
    Some(rows[0])
  }
}

///|
fn SqliteDatabase::ensure_open(
  self : SqliteDatabase,
) -> Unit raise @eventing.EventStoreError {
  if self.closed || self.driver.is_closed() {
    raise @eventing.EventStoreError::StorageError(
      reason="SQLite database is closed",
    )
  }
}

///|
/// Acquire exclusive FIFO connection ownership, verify the database is open, and run synchronous
/// `action` against the underlying driver before releasing ownership.
async fn[T] SqliteDatabase::with_connection_sync(
  self : SqliteDatabase,
  action : (@moonsqlite.SqliteDriver) -> T raise @eventing.EventStoreError,
) -> T raise @eventing.EventStoreError {
  self.gate.acquire()
  defer self.gate.release()
  self.ensure_open()
  action(self.driver)
}

///|
/// Outcome returned by an internal `with_immediate_transaction` closure to control whether the
/// active `BEGIN IMMEDIATE` transaction commits writes or rolls back a read-only fast path.
priv enum ImmediateTxOutcome[T] {
  Commit(T)
  Rollback(T)
}

///|
/// Acquire exclusive FIFO connection ownership, verify the database is open, and run `action`
/// inside an explicit `BEGIN IMMEDIATE` transaction (never calling `Driver::begin`).
///
/// Rolls back only when `BEGIN IMMEDIATE` succeeded, preserves the original error if a secondary
/// `ROLLBACK` fails, and always releases the connection gate on exit.
async fn[T] SqliteDatabase::with_immediate_transaction(
  self : SqliteDatabase,
  action : (@moonsqlite.SqliteDriver) -> ImmediateTxOutcome[T] raise @eventing.EventStoreError,
) -> T raise @eventing.EventStoreError {
  self.gate.acquire()
  defer self.gate.release()
  self.ensure_open()
  ignore(
    self.driver.execute("BEGIN IMMEDIATE", []) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    },
  )
  let mut in_tx = true
  errdefer (if in_tx { rollback_quietly(self.driver) })
  match action(self.driver) {
    Commit(result) => {
      ignore(
        self.driver.execute("COMMIT", []) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        },
      )
      in_tx = false
      result
    }
    Rollback(result) => {
      ignore(
        self.driver.execute("ROLLBACK", []) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        },
      )
      in_tx = false
      result
    }
  }
}

///|
/// Acquire exclusive FIFO connection ownership, verify the database is open, and run an async
/// `action` inside an explicit `BEGIN IMMEDIATE` transaction (never calling `Driver::begin`).
///
/// Holds exclusive connection ownership across every `await` inside `action` (such as async inline
/// projection hooks) until `COMMIT` or `ROLLBACK` finishes, rolls back only when `BEGIN IMMEDIATE`
/// succeeded, preserves the original error if a secondary `ROLLBACK` fails, and always releases
/// the connection gate on exit.
async fn[T] SqliteDatabase::with_immediate_transaction_async(
  self : SqliteDatabase,
  action : async (@moonsqlite.SqliteDriver) -> ImmediateTxOutcome[T] raise @eventing.EventStoreError,
) -> T raise @eventing.EventStoreError {
  self.gate.acquire()
  defer self.gate.release()
  self.ensure_open()
  ignore(
    self.driver.execute("BEGIN IMMEDIATE", []) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    },
  )
  let mut in_tx = true
  errdefer (if in_tx { rollback_quietly(self.driver) })
  match action(self.driver) {
    Commit(result) => {
      ignore(
        self.driver.execute("COMMIT", []) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        },
      )
      in_tx = false
      result
    }
    Rollback(result) => {
      ignore(
        self.driver.execute("ROLLBACK", []) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        },
      )
      in_tx = false
      result
    }
  }
}
