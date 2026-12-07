///|
/// Failure raised by `PgLeaderCoordinator` or `PgLeaderLease` when acquiring, verifying, or
/// releasing a dedicated PostgreSQL session advisory lock.
#derive(Eq, Debug)
pub(all) suberror PgCoordinatorError {
  /// Failed to open or communicate over the dedicated PostgreSQL advisory-lock session.
  ConnectionError(reason~ : String)
  /// PostgreSQL returned an `ErrorResponse` with optional structured `SqlState`.
  ServerError(sqlstate~ : @sql.SqlState?, reason~ : String)
  /// Unexpected query result shape or wire protocol error from PostgreSQL.
  ProtocolError(reason~ : String)
  /// Attempted to release a `PgLeaderLease` that has already been released or closed.
  LeaseAlreadyReleased(lock_key~ : @sql.AdvisoryLockKey)
}

///|
/// Outcome of attempting to acquire PostgreSQL session advisory-lock leadership for an
/// `@sql.AdvisoryLockKey`.
pub(all) enum LeaseAcquisition {
  /// Leadership was acquired; the caller owns the typestate `PgLeaderLease` backed by a dedicated
  /// PostgreSQL session connection.
  Acquired(PgLeaderLease)
  /// Another session currently holds the advisory lock; the temporary connection was closed
  /// immediately.
  AlreadyHeld
}

///|
priv struct LeaderSession {
  backend_pid : Int32
  is_closed : () -> Bool
  try_lock : async (@sql.AdvisoryLockKey) -> Bool raise PgCoordinatorError
  probe_alive : async () -> Bool noraise
  unlock : async (@sql.AdvisoryLockKey) -> Bool raise PgCoordinatorError
  close : async (Bool) -> Unit noraise
}

///|
fn db_error_to_coordinator_error(err : @moondb.DbError) -> PgCoordinatorError {
  match err {
    @moondb.DbError::Server(detail) =>
      PgCoordinatorError::ServerError(
        sqlstate=@sql.SqlState::parse_optional(detail.sqlstate),
        reason=detail.message,
      )
    @moondb.DbError::ConnectError(msg) =>
      PgCoordinatorError::ConnectionError(reason=msg)
    @moondb.DbError::QueryError(msg) =>
      PgCoordinatorError::ProtocolError(reason=msg)
    @moondb.DbError::TypeError(msg) =>
      PgCoordinatorError::ProtocolError(reason=msg)
    @moondb.DbError::Closed =>
      PgCoordinatorError::ConnectionError(
        reason="PostgreSQL advisory-lock session is closed",
      )
  }
}

///|
fn LeaderSession::from_pg_conn(conn : @moonpostgres.PgConn) -> LeaderSession {
  LeaderSession::{
    backend_pid: conn.backend_pid(),
    is_closed: () => conn.is_closed(),
    try_lock: key => {
      let rows = conn.query("SELECT pg_try_advisory_lock($1::bigint)", [
        @moondb.Value::Int64(key.to_int64()),
      ]) catch {
        err => raise db_error_to_coordinator_error(err)
      }
      if rows.is_empty() {
        raise PgCoordinatorError::ProtocolError(
          reason="pg_try_advisory_lock returned zero rows",
        )
      }
      rows[0].bool(0) catch {
        err => raise db_error_to_coordinator_error(err)
      }
    },
    probe_alive: () => {
      if conn.is_closed() {
        return false
      }
      let rows = conn.query("SELECT 1", []) catch { _ => return false }
      if rows.is_empty() {
        return false
      }
      (rows[0].int(0) == 1) catch {
        _ => false
      }
    },
    unlock: key => {
      let rows = conn.query("SELECT pg_advisory_unlock($1::bigint)", [
        @moondb.Value::Int64(key.to_int64()),
      ]) catch {
        err => raise db_error_to_coordinator_error(err)
      }
      if rows.is_empty() {
        raise PgCoordinatorError::ProtocolError(
          reason="pg_advisory_unlock returned zero rows",
        )
      }
      rows[0].bool(0) catch {
        err => raise db_error_to_coordinator_error(err)
      }
    },
    close: raw_only => {
      @async.protect_from_cancel(() => {
        if raw_only {
          conn.stream.close()
        } else {
          conn.close()
        }
      }) catch {
        _ => ()
      }
    },
  }
}

///|
/// Typestate proof of active PostgreSQL advisory-lock leadership backed by a dedicated session
/// connection.
///
/// Only constructed by `PgLeaderCoordinator::try_acquire` when PostgreSQL returns `true` from
/// `pg_try_advisory_lock($1::bigint)`. The underlying standalone `PgConn` is owned privately,
/// never shared with or returned to `PgPool` or `moondb/apool`, and closed automatically upon
/// `release()`, `close()`, detected disconnect in `verify_held()`, or task cancellation.
///
/// Once released or closed, the lease is permanently invalidated: `is_released()` returns `true`,
/// `verify_held()` returns `false`, and calling `release()` again raises
/// `PgCoordinatorError::LeaseAlreadyReleased`.
pub struct PgLeaderLease {
  priv session : LeaderSession
  priv lock_key : @sql.AdvisoryLockKey
  priv mut released : Bool
  priv mut close_requested : Bool
  priv mut transport_closed : Bool
  priv mut busy : Bool
  priv close_cond : @cond_var.Cond
  priv op_done_cond : @cond_var.Cond
}

///|
fn PgLeaderLease::from_session(
  session : LeaderSession,
  lock_key : @sql.AdvisoryLockKey,
) -> PgLeaderLease {
  PgLeaderLease::{
    session,
    lock_key,
    released: false,
    close_requested: false,
    transport_closed: false,
    busy: false,
    close_cond: @cond_var.Cond(),
    op_done_cond: @cond_var.Cond(),
  }
}

///|
async fn PgLeaderLease::close_transport(
  self : PgLeaderLease,
  raw_only~ : Bool,
) -> Unit noraise {
  if self.transport_closed {
    return
  }
  self.transport_closed = true
  @async.protect_from_cancel(() => (self.session.close)(raw_only)) catch {
    _ => ()
  }
}

///|
/// Return the validated `@sql.AdvisoryLockKey` held by this lease.
pub fn PgLeaderLease::lock_key(self : PgLeaderLease) -> @sql.AdvisoryLockKey {
  self.lock_key
}

///|
/// Return the PostgreSQL server backend process ID of this dedicated advisory-lock session.
pub fn PgLeaderLease::backend_pid(self : PgLeaderLease) -> Int32 {
  self.session.backend_pid
}

///|
/// Return whether this lease has been released, closed, or disconnected.
pub fn PgLeaderLease::is_released(self : PgLeaderLease) -> Bool {
  self.released || self.transport_closed || (self.session.is_closed)()
}

///|
/// Verify that this lease is still held by running a lightweight `SELECT 1` liveness probe on
/// the dedicated PostgreSQL session connection.
///
/// Returns `true` only while the lease has not been released and the dedicated session responds
/// normally. If the lease was already released or closed, returns `false` without network I/O.
/// If the liveness probe detects a dropped or terminated session (or if the task is cancelled
/// mid-probe), the lease is permanently invalidated and its dedicated connection is closed via a
/// cancel-safe `defer` so no stale socket or orphaned lock can remain.
pub async fn PgLeaderLease::verify_held(self : PgLeaderLease) -> Bool noraise {
  if self.released {
    if !self.busy {
      self.close_transport(raw_only=false)
    }
    return false
  }
  while self.busy {
    self.op_done_cond.wait()
  }
  if self.is_released() {
    self.released = true
    self.close_transport(raw_only=false)
    return false
  }
  self.busy = true
  let mut completed = false
  let mut interrupted_by_close = false
  defer {
    self.busy = false
    if !completed || interrupted_by_close {
      self.released = true
      @async.protect_from_cancel(() => self.close_transport(raw_only=true)) catch {
        _ => ()
      }
    }
    self.op_done_cond.broadcast()
  }
  let alive : Bool = @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      while !self.close_requested {
        self.close_cond.wait()
      }
      interrupted_by_close = true
      group.return_immediately(false)
    })
    (self.session.probe_alive)()
  }) catch {
    _ => {
      interrupted_by_close = true
      false
    }
  }
  if !alive ||
    self.released ||
    self.close_requested ||
    (self.session.is_closed)() {
    self.released = true
    self.close_transport(raw_only=interrupted_by_close)
    completed = true
    return false
  }
  completed = true
  true
}

///|
/// Explicitly unlock the PostgreSQL session advisory lock (`pg_advisory_unlock`) and close the
/// dedicated session connection.
///
/// Permanently invalidates this lease before issuing the unlock query so concurrent or repeated
/// `release()` calls raise `PgCoordinatorError::LeaseAlreadyReleased` and cannot reuse a released
/// lease. Always closes the dedicated connection in a cancel-safe `defer`, even if the unlock
/// query fails, `close()` interrupts a stalled unlock, or the task is cancelled, guaranteeing
/// PostgreSQL releases the session lock.
pub async fn PgLeaderLease::release(
  self : PgLeaderLease,
) -> Unit raise PgCoordinatorError {
  if self.released {
    raise PgCoordinatorError::LeaseAlreadyReleased(lock_key=self.lock_key)
  }
  while self.busy {
    self.op_done_cond.wait()
  }
  if self.released {
    raise PgCoordinatorError::LeaseAlreadyReleased(lock_key=self.lock_key)
  }
  self.released = true
  self.busy = true
  let mut completed_normally = false
  let mut interrupted_by_close = false
  defer {
    self.busy = false
    @async.protect_from_cancel(() => {
      self.close_transport(raw_only=!completed_normally || interrupted_by_close)
    }) catch {
      _ => ()
    }
    self.op_done_cond.broadcast()
  }
  if self.transport_closed || self.close_requested || (self.session.is_closed)() {
    completed_normally = true
    raise PgCoordinatorError::ConnectionError(
      reason="PostgreSQL advisory-lock session is closed",
    )
  }
  let unlock_result : Result[Bool, PgCoordinatorError] = @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        while !self.close_requested {
          self.close_cond.wait()
        }
        interrupted_by_close = true
        group.return_immediately(
          Err(
            PgCoordinatorError::ConnectionError(
              reason="PostgreSQL advisory-lock session closed while releasing lock",
            ),
          ),
        )
      })
      Ok((self.session.unlock)(self.lock_key)) catch {
        err => Err(err)
      }
    },
  ) catch {
    _ => {
      interrupted_by_close = true
      Err(
        PgCoordinatorError::ConnectionError(
          reason="PostgreSQL advisory-lock release interrupted",
        ),
      )
    }
  }
  completed_normally = true
  let unlocked = match unlock_result {
    Ok(v) => v
    Err(err) => raise err
  }
  if !unlocked {
    raise PgCoordinatorError::ProtocolError(
      reason="pg_advisory_unlock returned false for held advisory lock",
    )
  }
}

///|
/// Idempotently invalidate this lease, interrupt any stalled `verify_held` or `release` operation,
/// and close its dedicated PostgreSQL session without running `pg_advisory_unlock`.
///
/// Protected against task cancellation so `defer lease.close()` always cleans up the dedicated
/// socket promptly and lets PostgreSQL release the session advisory lock automatically if the
/// scope exits early before `release()`. Safe to call after `release()` as a no-op.
pub async fn PgLeaderLease::close(self : PgLeaderLease) -> Unit noraise {
  @async.protect_from_cancel(() => {
    self.released = true
    self.close_requested = true
    self.close_cond.broadcast()
    while self.busy {
      self.op_done_cond.wait()
    }
    self.close_transport(raw_only=false)
  }) catch {
    _ => ()
  }
}

///|
/// Dedicated-session PostgreSQL advisory lock leader coordinator.
///
/// Opens a standalone `@moonpostgres.PgConn` outside `PgPool` / `moondb/apool` for each
/// `try_acquire` attempt and executes `SELECT pg_try_advisory_lock($1::bigint)` keyed by a
/// validated `@sql.AdvisoryLockKey`. Transfers ownership of the dedicated session into
/// `PgLeaderLease` only when PostgreSQL grants the lock; otherwise closes the temporary session
/// immediately and returns `LeaseAcquisition::AlreadyHeld`.
pub struct PgLeaderCoordinator {
  priv connection : @sql.PgConnectionConfig
}

///|
/// Construct an immutable `PgLeaderCoordinator` targeting `connection`.
pub fn PgLeaderCoordinator::PgLeaderCoordinator(
  connection~ : @sql.PgConnectionConfig,
) -> PgLeaderCoordinator {
  PgLeaderCoordinator::{ connection, }
}

///|
/// Return the validated `@sql.PgConnectionConfig` used by this coordinator.
pub fn PgLeaderCoordinator::connection(
  self : PgLeaderCoordinator,
) -> @sql.PgConnectionConfig {
  self.connection
}

///|
async fn acquire_leader_from_session(
  session : LeaderSession,
  lock_key : @sql.AdvisoryLockKey,
) -> LeaseAcquisition raise PgCoordinatorError {
  let mut completed_normally = false
  let mut transferred = false
  defer (if !transferred {
    @async.protect_from_cancel(() => (session.close)(!completed_normally)) catch {
      _ => ()
    }
  })
  let acquired = (session.try_lock)(lock_key)
  completed_normally = true
  if acquired {
    transferred = true
    LeaseAcquisition::Acquired(PgLeaderLease::from_session(session, lock_key))
  } else {
    LeaseAcquisition::AlreadyHeld
  }
}

///|
/// Attempt to acquire PostgreSQL session advisory-lock leadership for `lock_key` on a dedicated
/// standalone session connection.
///
/// Never checks out a connection from `PgPool` or `moondb/apool`. Returns
/// `LeaseAcquisition::Acquired(lease)` when PostgreSQL grants `pg_try_advisory_lock($1::bigint)`
/// or `LeaseAcquisition::AlreadyHeld` (after closing the temporary connection) when another
/// session already holds `lock_key`. If `pg_try_advisory_lock` fails or the task is cancelled, a
/// cancel-safe `defer` closes the dedicated connection immediately so no lock or socket leaks.
pub async fn PgLeaderCoordinator::try_acquire(
  self : PgLeaderCoordinator,
  lock_key : @sql.AdvisoryLockKey,
) -> LeaseAcquisition raise PgCoordinatorError {
  let driver = @moonpostgres.PgDriver::new(
    host=self.connection.host(),
    port=self.connection.port(),
    user=self.connection.user(),
    password=self.connection.password(),
    database=self.connection.database(),
  )
  let conn = driver.connect() catch {
    err => raise db_error_to_coordinator_error(err)
  }
  acquire_leader_from_session(LeaderSession::from_pg_conn(conn), lock_key)
}

///|
/// Attempt to acquire PostgreSQL session advisory-lock leadership for the deterministic
/// `@sql.AdvisoryLockKey::for_projection(schema, projection)` key.
pub async fn PgLeaderCoordinator::try_acquire_for_projection(
  self : PgLeaderCoordinator,
  schema~ : @sql.PgSchemaName,
  projection~ : @eventing.ProjectionName,
) -> LeaseAcquisition raise PgCoordinatorError {
  self.try_acquire(@sql.AdvisoryLockKey::for_projection(schema, projection))
}
