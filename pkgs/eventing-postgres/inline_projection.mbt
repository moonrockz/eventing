///|
/// Scoped PostgreSQL transaction handle passed to `PgInlineProjection::apply` and
/// `PgEventStore::with_transaction`.
///
/// Wraps an active `@moonpostgres.PgConn` transaction without exposing transaction lifecycle
/// control (`BEGIN`, `COMMIT`, `ROLLBACK`) or raw connection access. Supports both composable
/// `@sql.PgQuery` values and `$1`/`$2` parameterized SQL strings with automatic JSONB `?`/`?|`/`?&`
/// operator escaping, atomic `save_checkpoint` / `load_checkpoint` operations against
/// `event_progression`, and savepoint-guarded `append_in_tx` inside `with_transaction`.
///
/// The handle is invalidated immediately when the transaction callback returns or fails; any
/// subsequent call on an escaped `PgTx` raises `EventStoreError::StorageError`.
///
/// Callers MUST NOT invoke standalone transaction-control SQL (`BEGIN`, `COMMIT`, `ROLLBACK`)
/// through `PgTx`.
pub struct PgTx {
  priv conn : @moonpostgres.PgConn
  priv store : PgEventStore
  priv mut active : Bool
  priv allow_append : Bool
}

///|
fn PgTx::create(
  conn : @moonpostgres.PgConn,
  store : PgEventStore,
  allow_append~ : Bool,
) -> PgTx {
  PgTx::{ conn, store, active: true, allow_append, }
}

///|
fn PgTx::invalidate(self : PgTx) -> Unit {
  self.active = false
}

///|
fn PgTx::ensure_active(self : PgTx) -> Unit raise @eventing.EventStoreError {
  if !self.active || self.conn.is_closed() {
    raise @eventing.EventStoreError::StorageError(
      reason="PostgreSQL transaction is no longer active",
    )
  }
}

///|
/// Return the `@sql.PgSchemaLayout` of the `PgEventStore` owning this transaction.
pub fn PgTx::layout(self : PgTx) -> @sql.PgSchemaLayout {
  self.store.layout
}

///|
/// Execute a typed `@sql.PgQuery` statement without returning rows inside the active PostgreSQL
/// transaction, preserving `$n` positional bind parameters and JSONB `?`/`?|`/`?&` operators.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::execute(
  self : PgTx,
  query : @sql.PgQuery,
) -> @moondb.ExecResult raise @eventing.EventStoreError {
  self.ensure_active()
  let (sql, params) = prepare_pg_query_for_driver(query)
  self.conn.execute(sql, params) catch {
    err => raise db_error_to_storage_error(err)
  }
}

///|
/// Execute a typed `@sql.PgQuery` returning all matching rows as an immutable `ReadOnlyArray`
/// inside the active PostgreSQL transaction.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query(
  self : PgTx,
  query : @sql.PgQuery,
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  self.ensure_active()
  let (sql, params) = prepare_pg_query_for_driver(query)
  let rows = self.conn.query(sql, params) catch {
    err => raise db_error_to_storage_error(err)
  }
  ReadOnlyArray::from_array(rows)
}

///|
/// Execute a typed `@sql.PgQuery` inside the active PostgreSQL transaction and return the first
/// matching row, or `None` when no rows match.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query_one(
  self : PgTx,
  query : @sql.PgQuery,
) -> @moondb.Row? raise @eventing.EventStoreError {
  let rows = self.query(query)
  if rows.is_empty() {
    None
  } else {
    Some(rows[0])
  }
}

///|
/// Execute an unescaped `@sql.RawSql` statement (`INSERT`, `UPDATE`, `DELETE`, or DDL) inside the
/// active transaction using `$1`, `$2`, ... positional bind placeholders.
///
/// Escapes unquoted JSONB existence operators (`?`, `?|`, `?&`) once through `@sql.RawSql::prepare`
/// while preserving `$1`/`$2` bind parameters, literals, and comments verbatim. Accepting
/// `@sql.RawSql` enforces the `RawSql` -> `PgSql` typestate boundary so already-prepared SQL cannot
/// be double-escaped; use `PgTx::execute_prepared` for reusable `@sql.PgSql` statements.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::execute_sql(
  self : PgTx,
  sql : @sql.RawSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> @moondb.ExecResult raise @eventing.EventStoreError {
  self.ensure_active()
  let (prepared_sql, db_params) = prepare_raw_sql_for_driver(sql, params)
  self.conn.execute(prepared_sql, db_params) catch {
    err => raise db_error_to_storage_error(err)
  }
}

///|
/// Execute an unescaped `@sql.RawSql` query inside the active transaction using `$1`, `$2`, ...
/// positional bind placeholders and return all matching rows as an immutable `ReadOnlyArray`.
///
/// Escapes unquoted JSONB existence operators (`?`, `?|`, `?&`) once through `@sql.RawSql::prepare`
/// while preserving `$1`/`$2` bind parameters, literals, and comments verbatim.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query_sql(
  self : PgTx,
  sql : @sql.RawSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  self.ensure_active()
  let (prepared_sql, db_params) = prepare_raw_sql_for_driver(sql, params)
  let rows = self.conn.query(prepared_sql, db_params) catch {
    err => raise db_error_to_storage_error(err)
  }
  ReadOnlyArray::from_array(rows)
}

///|
/// Execute an unescaped `@sql.RawSql` query inside the active transaction using `$1`, `$2`, ...
/// positional bind placeholders and return the first matching row, or `None` when no rows match.
///
/// Escapes unquoted JSONB existence operators (`?`, `?|`, `?&`) once through `@sql.RawSql::prepare`.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query_one_sql(
  self : PgTx,
  sql : @sql.RawSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> @moondb.Row? raise @eventing.EventStoreError {
  let rows = self.query_sql(sql, params)
  if rows.is_empty() {
    None
  } else {
    Some(rows[0])
  }
}

///|
/// Execute an already-prepared `@sql.PgSql` statement without returning rows inside the active
/// transaction without re-escaping JSONB operators.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::execute_prepared(
  self : PgTx,
  sql : @sql.PgSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> @moondb.ExecResult raise @eventing.EventStoreError {
  self.ensure_active()
  let (prepared_sql, db_params) = prepare_pg_sql_for_driver(sql, params)
  self.conn.execute(prepared_sql, db_params) catch {
    err => raise db_error_to_storage_error(err)
  }
}

///|
/// Execute an already-prepared `@sql.PgSql` query inside the active transaction and return all
/// matching rows as an immutable `ReadOnlyArray` without re-escaping JSONB operators.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query_prepared(
  self : PgTx,
  sql : @sql.PgSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  self.ensure_active()
  let (prepared_sql, db_params) = prepare_pg_sql_for_driver(sql, params)
  let rows = self.conn.query(prepared_sql, db_params) catch {
    err => raise db_error_to_storage_error(err)
  }
  ReadOnlyArray::from_array(rows)
}

///|
/// Execute an already-prepared `@sql.PgSql` query inside the active transaction and return the
/// first matching row, or `None` when no rows match.
///
/// Raises `EventStoreError::StorageError` if this handle is no longer active or PostgreSQL returns
/// an error.
pub async fn PgTx::query_one_prepared(
  self : PgTx,
  sql : @sql.PgSql,
  params : ReadOnlyArray[@sql.PgParam],
) -> @moondb.Row? raise @eventing.EventStoreError {
  let rows = self.query_prepared(sql, params)
  if rows.is_empty() {
    None
  } else {
    Some(rows[0])
  }
}

///|
/// Atomically upsert the durable projection checkpoint in `<schema>.<prefix>event_progression`
/// inside this active PostgreSQL transaction using the store's injected `@eventing.Clock`.
///
/// Enables durable catch-up handlers running inside `PgEventStore::with_transaction` to commit
/// read-model updates and checkpoint progression in one atomic PostgreSQL transaction.
pub async fn PgTx::save_checkpoint(
  self : PgTx,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  self.ensure_active()
  let updated_at = self.store.config.clock().now()
  save_checkpoint_on_conn(
    self.conn,
    self.store.layout,
    projection,
    position,
    updated_at,
  )
}

///|
/// Load the last committed `@eventing.GlobalPosition` for `projection` inside this active
/// PostgreSQL transaction, or `None` when absent.
pub async fn PgTx::load_checkpoint(
  self : PgTx,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  self.ensure_active()
  load_checkpoint_on_conn(self.conn, self.store.layout, projection)
}

///|
/// Append a batch of `ProposedEvent` values to `stream_id` inside this caller-owned PostgreSQL
/// transaction (`PgEventStore::with_transaction`), using `SAVEPOINT` recovery on `SQLSTATE 23505`
/// so concurrent first-append races never abort the enclosing transaction (`SQLSTATE 25P02`).
///
/// When inline projections are registered on the owning `PgEventStore`, newly inserted non-empty
/// batches run all registered inline projections in registration order inside this transaction
/// (deferring `pg_notify` until they succeed, and rolling back to a savepoint on any failure).
/// Idempotent retries and empty batches skip inline projections and `pg_notify`.
///
/// Calling `append_in_tx` from inside a `PgInlineProjection::apply` hook raises
/// `EventStoreError::StorageError`.
pub async fn PgTx::append_in_tx(
  self : PgTx,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type~ : @eventing.StreamType? = None,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  self.ensure_active()
  if !self.allow_append {
    raise @eventing.EventStoreError::StorageError(
      reason="append_in_tx cannot be called inside an inline projection hook",
    )
  }
  self.store.append_in_tx_on_conn(
    self.conn,
    stream_id,
    expected_version,
    events,
    stream_type,
  )
}

///|
/// Open async trait for Marten-inspired transactional inline projection hooks that execute inside
/// the exact same PostgreSQL transaction as `PgEventStore::append`.
///
/// Registered hooks execute in registration order only for newly inserted non-empty event batches
/// (never on empty batches, conflicts, or idempotent `EventId` retries). Any error raised by
/// `apply` rolls back both the appended events and all earlier inline projection writes atomically
/// and discards any deferred `pg_notify`.
pub(open) trait PgInlineProjection {
  /// Return the validated `@eventing.ProjectionName` identifying this inline projection.
  fn name(Self) -> @eventing.ProjectionName
  /// Apply a newly recorded non-empty batch of stored events using the scoped `PgTx` handle.
  async fn apply(
    Self,
    tx : PgTx,
    events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError
}

///|
/// Functional adapter implementing `PgInlineProjection` from a validated `@eventing.ProjectionName`
/// and an async callback function.
pub struct PgInlineProjectionFn {
  priv projection_name : @eventing.ProjectionName
  priv apply_fn : async (
    PgTx,
    ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  ) -> Unit raise @eventing.EventStoreError
}

///|
/// Construct a `PgInlineProjectionFn` from a validated `@eventing.ProjectionName` and an async
/// projection callback.
pub fn PgInlineProjectionFn::PgInlineProjectionFn(
  name~ : @eventing.ProjectionName,
  apply~ : async (PgTx, ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> Unit raise @eventing.EventStoreError,
) -> PgInlineProjectionFn {
  PgInlineProjectionFn::{ projection_name: name, apply_fn: apply, }
}

///|
pub impl PgInlineProjection for PgInlineProjectionFn with fn name(self) {
  self.projection_name
}

///|
pub impl PgInlineProjection for PgInlineProjectionFn with fn apply(
  self,
  tx,
  events,
) {
  (self.apply_fn)(tx, events)
}

///|
/// Construct a `&PgInlineProjection` trait object from a validated `@eventing.ProjectionName` and
/// an async callback function.
pub fn inline_projection(
  name~ : @eventing.ProjectionName,
  apply~ : async (PgTx, ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]) -> Unit raise @eventing.EventStoreError,
) -> &PgInlineProjection {
  PgInlineProjectionFn(name~, apply~)
}
