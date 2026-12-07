///|
priv struct FakeLeaderState {
  mut closed : Bool
  mut close_count : Int32
  mut last_close_raw_only : Bool?
  lock_granted : Bool
  mut alive : Bool
  unlock_result : Bool
  mut unlock_calls : Int32
  mut probe_calls : Int32
  mut fail_try_lock : PgCoordinatorError?
  mut fail_unlock : PgCoordinatorError?
  mut stall_try_lock : Bool
  mut stall_probe : Bool
  mut stall_unlock_ms : Int32
}

///|
fn make_fake_leader_session(
  pid~ : Int32 = 4242,
  lock_granted~ : Bool = true,
  alive~ : Bool = true,
  unlock_result~ : Bool = true,
) -> (LeaderSession, FakeLeaderState) {
  let state = FakeLeaderState::{
    closed: false,
    close_count: 0,
    last_close_raw_only: None,
    lock_granted,
    alive,
    unlock_result,
    unlock_calls: 0,
    probe_calls: 0,
    fail_try_lock: None,
    fail_unlock: None,
    stall_try_lock: false,
    stall_probe: false,
    stall_unlock_ms: 0,
  }
  let session = LeaderSession::{
    backend_pid: pid,
    is_closed: () => state.closed,
    try_lock: _key => {
      if state.stall_try_lock {
        @async.sleep(5_000)
      }
      match state.fail_try_lock {
        Some(err) => raise err
        None => state.lock_granted
      }
    },
    probe_alive: () => {
      state.probe_calls += 1
      if state.stall_probe {
        @async.sleep(5_000)
      }
      !state.closed && state.alive
    },
    unlock: _key => {
      state.unlock_calls += 1
      if state.stall_unlock_ms > 0 {
        @async.sleep(state.stall_unlock_ms)
        if state.closed {
          raise PgCoordinatorError::ConnectionError(
            reason="transport closed during active unlock",
          )
        }
      }
      match state.fail_unlock {
        Some(err) => raise err
        None => state.unlock_result
      }
    },
    close: raw_only => {
      state.closed = true
      state.close_count += 1
      state.last_close_raw_only = Some(raw_only)
    },
  }
  (session, state)
}

///|
async test "acquire_leader_from_session transfers ownership on grant and closes immediately on AlreadyHeld" {
  let key = @sql.AdvisoryLockKey::for_projection(
    @sql.PgSchemaName("banking"),
    @eventing.ProjectionName("audit-summary"),
  )

  // 1. Grant transfers session ownership without closing it.
  let (s1, st1) = make_fake_leader_session(pid=1001, lock_granted=true)
  let acq1 = acquire_leader_from_session(s1, key)
  guard acq1 is LeaseAcquisition::Acquired(lease) else {
    fail("expected LeaseAcquisition::Acquired")
  }
  assert_eq(lease.lock_key(), key)
  assert_eq(lease.backend_pid(), 1001)
  assert_false(lease.is_released())
  assert_false(st1.closed)
  assert_eq(st1.close_count, 0)
  assert_true(lease.verify_held())
  assert_eq(st1.probe_calls, 1)

  // Clean release unlocks once, invalidates the lease, and closes the dedicated session.
  lease.release()
  assert_true(lease.is_released())
  assert_eq(st1.unlock_calls, 1)
  assert_true(st1.closed)
  assert_eq(st1.close_count, 1)

  // Post-release invalidation: verify_held returns false without hitting network, second release raises.
  assert_false(lease.verify_held())
  assert_eq(st1.probe_calls, 1)
  let second_release_err : PgCoordinatorError? = try {
    lease.release()
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    second_release_err,
    Some(PgCoordinatorError::LeaseAlreadyReleased(lock_key=key)),
  )
  // Idempotent close after release is a no-op.
  lease.close()
  assert_eq(st1.close_count, 1)

  // 2. Contention (lock_granted=false) closes the temporary session immediately and returns AlreadyHeld.
  let (s2, st2) = make_fake_leader_session(pid=1002, lock_granted=false)
  let acq2 = acquire_leader_from_session(s2, key)
  assert_true(acq2 is LeaseAcquisition::AlreadyHeld)
  assert_true(st2.closed)
  assert_eq(st2.close_count, 1)

  // 3. Error during try_lock closes the temporary session immediately via defer.
  let (s3, st3) = make_fake_leader_session(pid=1003, lock_granted=true)
  st3.fail_try_lock = Some(
    PgCoordinatorError::ProtocolError(reason="unexpected row"),
  )
  let try_err : PgCoordinatorError? = try {
    ignore(acquire_leader_from_session(s3, key))
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    try_err,
    Some(PgCoordinatorError::ProtocolError(reason="unexpected row")),
  )
  assert_true(st3.closed)
  assert_eq(st3.close_count, 1)
}

///|
async test "PgLeaderLease invalidates on verify_held disconnect and closes session on unlock error" {
  let key = @sql.AdvisoryLockKey::from_int64(9001L)

  // 1. Disconnected probe invalidates lease and closes local socket.
  let (s1, st1) = make_fake_leader_session(pid=2001, lock_granted=true)
  guard acquire_leader_from_session(s1, key)
    is LeaseAcquisition::Acquired(lease1) else {
    fail("expected Acquired")
  }
  assert_true(lease1.verify_held())
  st1.alive = false
  assert_false(lease1.verify_held())
  assert_true(lease1.is_released())
  assert_true(st1.closed)
  assert_eq(st1.close_count, 1)
  let after_disconnect : PgCoordinatorError? = try {
    lease1.release()
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    after_disconnect,
    Some(PgCoordinatorError::LeaseAlreadyReleased(lock_key=key)),
  )

  // 2. Unlock failure still invalidates and closes the dedicated session via defer.
  let (s2, st2) = make_fake_leader_session(pid=2002, lock_granted=true)
  st2.fail_unlock = Some(
    PgCoordinatorError::ServerError(
      sqlstate=Some(@sql.SqlState("57P01")),
      reason="terminating connection",
    ),
  )
  guard acquire_leader_from_session(s2, key)
    is LeaseAcquisition::Acquired(lease2) else {
    fail("expected Acquired")
  }
  let unlock_err : PgCoordinatorError? = try {
    lease2.release()
    None
  } catch {
    err => Some(err)
  }
  assert_eq(
    unlock_err,
    Some(
      PgCoordinatorError::ServerError(
        sqlstate=Some(@sql.SqlState("57P01")),
        reason="terminating connection",
      ),
    ),
  )
  assert_true(lease2.is_released())
  assert_true(st2.closed)
  assert_eq(st2.close_count, 1)
  assert_false(lease2.verify_held())

  // 3. pg_advisory_unlock returning false raises ProtocolError and still closes the session.
  let (s3, st3) = make_fake_leader_session(
    pid=2003,
    lock_granted=true,
    unlock_result=false,
  )
  guard acquire_leader_from_session(s3, key)
    is LeaseAcquisition::Acquired(lease3) else {
    fail("expected Acquired")
  }
  let false_unlock_err : PgCoordinatorError? = try {
    lease3.release()
    None
  } catch {
    err => Some(err)
  }
  assert_true(false_unlock_err is Some(PgCoordinatorError::ProtocolError(_)))
  assert_true(lease3.is_released())
  assert_true(st3.closed)
  assert_eq(st3.close_count, 1)
}

///|
async test "PgLeaderCoordinator and PgLeaderLease clean up sessions on task cancellation" {
  let key = @sql.AdvisoryLockKey::from_int64(9002L)

  // 1. Cancellation during try_lock closes the dedicated session immediately via defer.
  let (s1, st1) = make_fake_leader_session(pid=3001, lock_granted=true)
  st1.stall_try_lock = true
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      ignore(acquire_leader_from_session(s1, key))
    })
    @async.sleep(25)
    task.cancel()
    ignore(@async.handle_cancellation(() => task.wait()) catch { _ => None })
  })
  assert_true(st1.closed)
  assert_eq(st1.close_count, 1)

  // 2. Cancellation during verify_held invalidates the lease and closes the session via defer.
  let (s2, st2) = make_fake_leader_session(pid=3002, lock_granted=true)
  guard acquire_leader_from_session(s2, key)
    is LeaseAcquisition::Acquired(lease) else {
    fail("expected Acquired")
  }
  st2.stall_probe = true
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => ignore(lease.verify_held()))
    @async.sleep(25)
    task.cancel()
    ignore(@async.handle_cancellation(() => task.wait()) catch { _ => None })
  })
  assert_true(lease.is_released())
  assert_true(st2.closed)
  assert_eq(st2.close_count, 1)
  assert_false(lease.verify_held())

  // 3. Concurrent verify_held during in-flight release returns false without closing transport early.
  let (s3, st3) = make_fake_leader_session(pid=3003, lock_granted=true)
  st3.stall_unlock_ms = 50
  guard acquire_leader_from_session(s3, key)
    is LeaseAcquisition::Acquired(lease3) else {
    fail("expected Acquired")
  }
  let mut verify_during_release = true
  let mut closed_during_verify = true
  @async.with_task_group(group => {
    let release_task = group.spawn(() => lease3.release())
    @async.sleep(15)
    verify_during_release = lease3.verify_held()
    closed_during_verify = st3.closed
    release_task.wait()
  })
  assert_false(verify_during_release)
  assert_false(closed_during_verify)
  assert_eq(st3.probe_calls, 0)
  assert_eq(st3.unlock_calls, 1)
  assert_true(st3.closed)
  assert_eq(st3.close_count, 1)
  assert_eq(st3.last_close_raw_only, Some(false))

  // 4. close() promptly interrupts a stalled verify_held without hanging shutdown.
  let (s4, st4) = make_fake_leader_session(pid=3004, lock_granted=true)
  st4.stall_probe = true
  guard acquire_leader_from_session(s4, key)
    is LeaseAcquisition::Acquired(lease4) else {
    fail("expected Acquired")
  }
  let mut probe_result = true
  let closed_promptly_probe = @async.with_timeout_opt(500, () => {
    @async.with_task_group(group => {
      let probe_task = group.spawn(() => probe_result = lease4.verify_held())
      @async.sleep(15)
      lease4.close()
      probe_task.wait()
    })
  })
  assert_true(closed_promptly_probe is Some(_))
  assert_false(probe_result)
  assert_true(lease4.is_released())
  assert_true(st4.closed)
  assert_eq(st4.close_count, 1)
  assert_eq(st4.last_close_raw_only, Some(true))

  // 5. close() promptly interrupts a stalled release without hanging shutdown.
  let (s5, st5) = make_fake_leader_session(pid=3005, lock_granted=true)
  st5.stall_unlock_ms = 5_000
  guard acquire_leader_from_session(s5, key)
    is LeaseAcquisition::Acquired(lease5) else {
    fail("expected Acquired")
  }
  let mut stalled_release_err : PgCoordinatorError? = None
  let closed_promptly_release = @async.with_timeout_opt(500, () => {
    @async.with_task_group(group => {
      let release_task = group.spawn(() => {
        stalled_release_err = try {
          lease5.release()
          None
        } catch {
          err => Some(err)
        }
      })
      @async.sleep(15)
      lease5.close()
      release_task.wait()
    })
  })
  assert_true(closed_promptly_release is Some(_))
  assert_true(
    stalled_release_err is Some(PgCoordinatorError::ConnectionError(_)),
  )
  assert_true(lease5.is_released())
  assert_true(st5.closed)
  assert_eq(st5.close_count, 1)
  assert_eq(st5.last_close_raw_only, Some(true))
}

///|
test "db_error_to_coordinator_error maps structured DbError variants without message matching" {
  let server_err = db_error_to_coordinator_error(
    @moondb.DbError::Server(@moondb.ServerDetail::{
      kind: @moondb.ErrorKind::Operational,
      message: "terminating connection",
      sqlstate: Some("57P01"),
      code: None,
      detail: None,
      hint: None,
      severity: None,
    }),
  )
  assert_eq(
    server_err,
    PgCoordinatorError::ServerError(
      sqlstate=Some(@sql.SqlState("57P01")),
      reason="terminating connection",
    ),
  )
  assert_eq(
    db_error_to_coordinator_error(@moondb.DbError::ConnectError("refused")),
    PgCoordinatorError::ConnectionError(reason="refused"),
  )
  assert_eq(
    db_error_to_coordinator_error(@moondb.DbError::QueryError("bad wire")),
    PgCoordinatorError::ProtocolError(reason="bad wire"),
  )
  assert_eq(
    db_error_to_coordinator_error(@moondb.DbError::TypeError("not bool")),
    PgCoordinatorError::ProtocolError(reason="not bool"),
  )
  assert_true(
    db_error_to_coordinator_error(@moondb.DbError::Closed)
    is PgCoordinatorError::ConnectionError(_),
  )
  let conn_cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    database="banking",
  )
  let coordinator = PgLeaderCoordinator(connection=conn_cfg)
  assert_true(coordinator.connection() == conn_cfg)
}
