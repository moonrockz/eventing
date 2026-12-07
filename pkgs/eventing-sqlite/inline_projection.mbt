///|
/// Convert an immutable `ReadOnlyArray[@moondb.Value]` into a fresh bind parameter array for
/// `@moonsqlite.SqliteDriver`.
fn to_param_array(
  params : ReadOnlyArray[@moondb.Value],
) -> Array[@moondb.Value] {
  let out : Array[@moondb.Value] = []
  for param in params {
    out.push(param)
  }
  out
}

///|
/// Scoped SQLite handle passed to `SqliteInlineProjection::apply` inside an active
/// `BEGIN IMMEDIATE` append transaction.
///
/// Operates directly on the already-owned transaction connection without re-acquiring the outer
/// `SqliteDatabase` gate, and exposes only parameterized SQL execution and queries (no `begin`,
/// `commit`, `rollback`, or raw driver access). The handle is invalidated immediately when `apply`
/// returns; any call on an escaped handle raises `EventStoreError::StorageError`.
///
/// Inline projection hooks MUST use this handle and MUST NOT call outer `SqliteDatabase`,
/// `SqliteEventStore`, `SqliteCheckpointStore`, or `SqliteSnapshotStore` methods inside `apply`
/// (doing so would deadlock waiting for the outer exclusive connection gate), and MUST NOT execute
/// standalone transaction control SQL (`COMMIT` / `ROLLBACK`).
pub struct SqliteTransaction {
  priv driver : @moonsqlite.SqliteDriver
  priv mut active : Bool
}

///|
fn SqliteTransaction::create(
  driver : @moonsqlite.SqliteDriver,
) -> SqliteTransaction {
  SqliteTransaction::{ driver, active: true, }
}

///|
fn SqliteTransaction::invalidate(self : SqliteTransaction) -> Unit {
  self.active = false
}

///|
fn SqliteTransaction::ensure_active(
  self : SqliteTransaction,
) -> Unit raise @eventing.EventStoreError {
  if !self.active || self.driver.is_closed() {
    raise @eventing.EventStoreError::StorageError(
      reason="SQLite transaction is no longer active",
    )
  }
}

///|
/// Execute a parameterized SQL statement (`INSERT`, `UPDATE`, `DELETE`, or DDL) within the active
/// `BEGIN IMMEDIATE` transaction and return the number of affected rows.
///
/// `sql` accepts arbitrary caller-authored SQLite SQL for read-model tables. Raises
/// `EventStoreError::StorageError` if the handle is no longer active or SQLite returns an error.
pub fn SqliteTransaction::execute(
  self : SqliteTransaction,
  sql : String,
  params : ReadOnlyArray[@moondb.Value],
) -> Int64 raise @eventing.EventStoreError {
  self.ensure_active()
  let result = self.driver.execute(sql, to_param_array(params)) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  result.rows_affected
}

///|
/// Execute a parameterized SQL query within the active `BEGIN IMMEDIATE` transaction and return
/// all matching rows as an immutable `ReadOnlyArray`.
///
/// `sql` accepts arbitrary caller-authored SQLite SQL for read-model tables. Raises
/// `EventStoreError::StorageError` if the handle is no longer active or SQLite returns an error.
pub fn SqliteTransaction::query(
  self : SqliteTransaction,
  sql : String,
  params : ReadOnlyArray[@moondb.Value],
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  self.ensure_active()
  let rows = self.driver.query(sql, to_param_array(params)) catch {
    err => raise @eventing.EventStoreError::StorageError(reason=err.to_string())
  }
  ReadOnlyArray::from_array(rows)
}

///|
/// Execute a parameterized SQL query within the active `BEGIN IMMEDIATE` transaction and return
/// the first matching row, or `None` when no rows match.
///
/// `sql` accepts arbitrary caller-authored SQLite SQL for read-model tables. Raises
/// `EventStoreError::StorageError` if the handle is no longer active or SQLite returns an error.
pub fn SqliteTransaction::query_one(
  self : SqliteTransaction,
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
/// Open trait for transactional inline projection hooks that execute inside the exact same
/// `BEGIN IMMEDIATE` transaction as `SqliteEventStore::append`.
///
/// Hooks run in registration order only for newly inserted non-empty batches (never on empty
/// batches, conflicts, or idempotent `EventId` retries). Any error raised by `apply` rolls back
/// both the appended events and all prior inline projection writes atomically.
pub(open) trait SqliteInlineProjection {
  async fn apply(
    Self,
    tx : SqliteTransaction,
    events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError
}

///|
/// Functional adapter implementing `SqliteInlineProjection` from an async callback.
pub struct SqliteInlineProjectionFn {
  priv apply_fn : async (
    SqliteTransaction,
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError
}

///|
/// Construct a `SqliteInlineProjectionFn` from an async callback function.
pub fn SqliteInlineProjectionFn::SqliteInlineProjectionFn(
  apply : async (
    SqliteTransaction,
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError,
) -> SqliteInlineProjectionFn {
  SqliteInlineProjectionFn::{ apply_fn: apply, }
}

///|
pub impl SqliteInlineProjection for SqliteInlineProjectionFn with fn apply(
  self,
  tx,
  events,
) {
  (self.apply_fn)(tx, events)
}

///|
/// Construct a `&SqliteInlineProjection` trait object from an async callback function.
pub fn inline_projection(
  apply : async (
    SqliteTransaction,
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError,
) -> &SqliteInlineProjection {
  SqliteInlineProjectionFn(apply)
}
