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
/// An opened embedded SQLite database handle backing `SqliteEventStore`.
pub struct SqliteDatabase {
  priv driver : @moonsqlite.SqliteDriver
  priv clock : @eventing.Clock
  priv mut closed : Bool
}

///|
fn rollback_quietly(driver : @moonsqlite.SqliteDriver) -> Unit {
  try driver.execute("ROLLBACK", []) |> ignore catch {
    _ => ()
  }
}

///|
/// Run DDL initialization inside an explicit `BEGIN IMMEDIATE` transaction.
fn bootstrap_schema(
  driver : @moonsqlite.SqliteDriver,
) -> Unit raise @moondb.DbError {
  driver.execute("BEGIN IMMEDIATE", []) |> ignore
  let mut in_tx = true
  errdefer (if in_tx { rollback_quietly(driver) })
  driver.execute(create_events_table_sql, []) |> ignore
  driver.execute(create_events_stream_type_index_sql, []) |> ignore
  driver.execute("COMMIT", []) |> ignore
  in_tx = false
}

///|
/// Apply connection pragmas (`foreign_keys` and `busy_timeout`) and initialize the `STRICT`
/// event table inside an explicit `BEGIN IMMEDIATE` transaction.
fn initialize_connection(
  driver : @moonsqlite.SqliteDriver,
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  errdefer driver.close()
  try {
    driver.execute("PRAGMA foreign_keys = ON", []) |> ignore
    let timeout_ms = config.busy_timeout().millis()
    driver.execute("PRAGMA busy_timeout = \{timeout_ms}", []) |> ignore
    bootstrap_schema(driver)
  } catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  SqliteDatabase::{ driver, clock: config.clock(), closed: false, }
}

///|
/// Return whether this `SqliteDatabase` has been closed.
pub fn SqliteDatabase::is_closed(self : SqliteDatabase) -> Bool {
  self.closed
}

///|
/// Close the underlying SQLite connection idempotently.
///
/// Subsequent store operations against this database fail with `EventStoreError::StorageError`.
pub fn SqliteDatabase::close(self : SqliteDatabase) -> Unit {
  if !self.closed {
    self.closed = true
    self.driver.close()
  }
}

///|
/// Create a `SqliteEventStore` backed by this database connection.
pub fn SqliteDatabase::event_store(self : SqliteDatabase) -> SqliteEventStore {
  SqliteEventStore::{ db: self, }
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
/// Run `action` inside an explicit `BEGIN IMMEDIATE` transaction (never calling `Driver::begin`).
///
/// Rolls back only when `BEGIN IMMEDIATE` succeeded, and preserves the original error if a
/// secondary `ROLLBACK` fails.
fn[T] SqliteDatabase::with_immediate_transaction(
  self : SqliteDatabase,
  action : (@moonsqlite.SqliteDriver) -> T raise @eventing.EventStoreError,
) -> T raise @eventing.EventStoreError {
  self.ensure_open()
  ignore(
    self.driver.execute("BEGIN IMMEDIATE", []) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    },
  )
  let mut in_tx = true
  errdefer (if in_tx { rollback_quietly(self.driver) })
  let result = action(self.driver)
  ignore(
    self.driver.execute("COMMIT", []) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    },
  )
  in_tx = false
  result
}
