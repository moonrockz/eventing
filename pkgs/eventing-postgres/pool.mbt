///|
/// Managed asynchronous PostgreSQL connection pool wrapping `@apool.AsyncPool[@moonpostgres.PgConn]`.
///
/// Shares pooled query connections safely across `PgSchemaBootstrap`, `PgEventStore`,
/// `PgCheckpointStore`, and `PgSnapshotStore` while keeping dedicated `LISTEN` and advisory-lock
/// sessions strictly outside the pool.
pub struct PgPool {
  priv pool : @apool.AsyncPool[@moonpostgres.PgConn]
}

///|
/// Clean up any dangling transaction or closed socket before returning a connection to the pool.
async fn reset_pooled_connection(
  conn : @moonpostgres.PgConn,
) -> Unit raise @moondb.DbError {
  if conn.is_closed() {
    raise @moondb.DbError::Closed
  }
  // Best-effort ROLLBACK clears any open or aborted (25P02) transaction left by a cancelled task;
  // PostgreSQL emits only a harmless NoticeResponse when no transaction is active.
  conn.rollback()
}

///|
/// Construct a `PgPool` from validated `@sql.PgConnectionConfig` and `@sql.PoolConfig`.
///
/// Configures `max_size`, `acquire_timeout_ms`, `pre_ping=true`, and automatic connection reset
/// on release so aborted transactions never poison subsequent pool borrowers.
pub fn PgPool::PgPool(
  connection~ : @sql.PgConnectionConfig,
  pool~ : @sql.PoolConfig = @sql.PoolConfig::default(),
) -> PgPool raise @eventing.EventStoreError {
  let driver = @moonpostgres.PgDriver::new(
    host=connection.host(),
    port=connection.port(),
    user=connection.user(),
    password=connection.password(),
    database=connection.database(),
  )
  let async_pool = @apool.AsyncPool::new(
    () => driver.connect(),
    max_size=pool.max_connections(),
    acquire_timeout_ms=pool.acquire_timeout().millis(),
    pre_ping=true,
    reset=conn => reset_pooled_connection(conn),
  ) catch {
    err => raise db_error_to_storage_error(err)
  }
  PgPool::{ pool: async_pool, }
}

///|
/// Wrap an existing `@apool.AsyncPool[@moonpostgres.PgConn]` in a `PgPool`.
pub fn PgPool::from_async_pool(
  pool : @apool.AsyncPool[@moonpostgres.PgConn],
) -> PgPool {
  PgPool::{ pool, }
}

///|
/// Return the steady-state maximum connection limit of this pool.
pub fn PgPool::max_size(self : PgPool) -> Int32 {
  self.pool.max_size()
}

///|
/// Return the number of currently open connections (in use plus idle).
pub fn PgPool::open_count(self : PgPool) -> Int32 {
  self.pool.open_count()
}

///|
/// Return the number of idle connections available for immediate reuse.
pub fn PgPool::idle_count(self : PgPool) -> Int32 {
  self.pool.idle_count()
}

///|
/// Return the number of connections currently checked out.
pub fn PgPool::in_use_count(self : PgPool) -> Int32 {
  self.pool.in_use_count()
}

///|
/// Return whether `PgPool::close` has been called.
pub fn PgPool::is_closed(self : PgPool) -> Bool {
  self.pool.is_closed()
}

///|
/// Close all idle pooled connections and mark the pool closed idempotently.
///
/// Protected against task cancellation so `defer pool.close()` always drains cleanly.
pub async fn PgPool::close(self : PgPool) -> Unit noraise {
  @async.protect_from_cancel(() => self.pool.close_all()) catch {
    _ => ()
  }
}

///|
/// Borrow a connection from the pool, execute `action`, and guarantee connection release even on
/// error or task cancellation.
///
/// Registers cancellation-protected cleanup in a `defer` immediately after acquisition so task
/// cancellation while `action` is suspended never leaks a checked-out connection or pool permit.
/// If `action` exits early via cancellation (before finishing its protocol exchange), the
/// connection is closed before release so half-read wire frames cannot poison subsequent borrowers.
async fn[R] PgPool::with_conn(
  self : PgPool,
  action : async (@moonpostgres.PgConn) -> R raise @eventing.EventStoreError,
) -> R raise @eventing.EventStoreError {
  let conn = self.pool.acquire() catch {
    err => raise db_error_to_storage_error(err)
  }
  let mut finished = false
  defer (@async.protect_from_cancel(() => {
    if !finished {
      conn.close() catch {
        _ => ()
      }
    }
    self.pool.release(conn)
  }) catch {
    _ => ()
  })
  let outcome : Result[R, @eventing.EventStoreError] = Ok(action(conn)) catch {
    err => Err(err)
  }
  finished = true
  match outcome {
    Ok(value) => value
    Err(err) => raise err
  }
}

///|
/// Execute a typed `@sql.PgQuery` returning rows through the pool, preserving `$n` positional
/// parameters and JSONB `?` / `?|` / `?&` existence operators safely.
pub async fn PgPool::query(
  self : PgPool,
  query : @sql.PgQuery,
) -> ReadOnlyArray[@moondb.Row] raise @eventing.EventStoreError {
  let (sql, params) = prepare_pg_query_for_driver(query)
  self.with_conn(conn => {
    let rows = conn.query(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    }
    ReadOnlyArray::from_array(rows)
  })
}

///|
/// Execute a typed `@sql.PgQuery` statement without returning rows through the pool, preserving
/// `$n` positional parameters and JSONB `?` / `?|` / `?&` existence operators safely.
pub async fn PgPool::execute(
  self : PgPool,
  query : @sql.PgQuery,
) -> @moondb.ExecResult raise @eventing.EventStoreError {
  let (sql, params) = prepare_pg_query_for_driver(query)
  self.with_conn(conn => {
    conn.execute(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    }
  })
}
