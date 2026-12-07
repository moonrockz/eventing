///|
priv struct ExclusivityTrace {
  acquired_count : Int32
  already_held_count : Int32
  second_contender_already_held : Bool
  distinct_key_acquired : Bool
  leader_pid : Int32
  pool_pids_distinct : Bool
  pool_in_use_after : Int32
}

///|
priv struct VerifyAndInvalidationTrace {
  held_before_release : Bool
  released_flag_before : Bool
  released_flag_after : Bool
  held_after_release : Bool
  second_release_already_released : Bool
  expected_lock_key : @eventing_postgres.AdvisoryLockKey
  observed_lease_key : @eventing_postgres.AdvisoryLockKey
}

///|
priv struct CleanHandoffTrace {
  standby_blocked_while_held : Bool
  leader1_processed : Int32
  leader1_checkpoint : @eventing.GlobalPosition?
  standby_acquired_immediately : Bool
  standby_verify_held : Bool
  standby_distinct_pid : Bool
  leader2_processed : Int32
  leader2_checkpoint : @eventing.GlobalPosition?
  delivered_positions : ReadOnlyArray[Int64]
  persisted_checkpoint : @eventing.GlobalPosition?
}

///|
priv struct DisconnectFailoverTrace {
  client_close_invalidated : Bool
  client_close_verify_false : Bool
  standby_acquired_after_close : Bool
  standby_verify_after_close : Bool
  terminated_backend_ok : Bool
  terminated_leader_verify_false : Bool
  terminated_leader_is_released : Bool
  terminated_leader_release_already_released : Bool
  standby_acquired_after_terminate : Bool
  standby_verify_after_terminate : Bool
}

///|
priv struct PgLeaderTraces {
  exclusivity : ExclusivityTrace
  verify_invalidation : VerifyAndInvalidationTrace
  clean_handoff : CleanHandoffTrace
  disconnect_failover : DisconnectFailoverTrace
}

///|
async fn wait_acquire_after_disconnect(
  coordinator : @eventing_postgres.PgLeaderCoordinator,
  lock_key : @eventing_postgres.AdvisoryLockKey,
) -> @eventing_postgres.PgLeaderLease? {
  for _ in 0..<100 {
    match coordinator.try_acquire(lock_key) {
      @eventing_postgres.LeaseAcquisition::Acquired(lease) => return Some(lease)
      @eventing_postgres.LeaseAcquisition::AlreadyHeld => @async.sleep(25)
    }
  }
  None
}

///|
/// Scenario 1: Single-leader exclusivity under concurrent contention and query-pool traffic.
async fn run_case_leader_exclusivity(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> ExclusivityTrace {
  let schema = @eventing_postgres.PgSchemaName("leader_case_1")
  let proj_a = @eventing.ProjectionName("audit-summary")
  let proj_b = @eventing.ProjectionName("billing-rollup")
  let key_a = @eventing_postgres.AdvisoryLockKey::for_projection(schema, proj_a)
  let key_b = @eventing_postgres.AdvisoryLockKey::for_projection(schema, proj_b)

  let coord_1 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  let coord_2 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)

  let mut acq_1 : @eventing_postgres.LeaseAcquisition? = None
  let mut acq_2 : @eventing_postgres.LeaseAcquisition? = None
  @async.with_task_group(group => {
    let t1 = group.spawn(() => coord_1.try_acquire(key_a))
    let t2 = group.spawn(() => coord_2.try_acquire(key_a))
    acq_1 = Some(t1.wait())
    acq_2 = Some(t2.wait())
  })

  let mut acquired_count = 0
  let mut already_held_count = 0
  let mut winner_opt : @eventing_postgres.PgLeaderLease? = None
  for item in [acq_1, acq_2] {
    match item {
      Some(@eventing_postgres.LeaseAcquisition::Acquired(lease)) => {
        acquired_count += 1
        winner_opt = Some(lease)
      }
      Some(@eventing_postgres.LeaseAcquisition::AlreadyHeld) =>
        already_held_count += 1
      None => ()
    }
  }
  guard winner_opt is Some(winner) else {
    fail("expected exactly one contender to acquire leadership")
  }
  defer @async.protect_from_cancel(() => winner.close())

  let leader_pid = winner.backend_pid()
  let mut pool_pids_distinct = true
  for _ in 0..<8 {
    let rows = pool.query(
      @eventing_postgres.PgQuery::from_sql("SELECT pg_backend_pid()"),
    )
    if !rows.is_empty() && rows[0].int(0) == leader_pid {
      pool_pids_distinct = false
    }
  }

  // Additional contender for the same key observes AlreadyHeld.
  let second_contender_already_held = match coord_2.try_acquire(key_a) {
    @eventing_postgres.LeaseAcquisition::AlreadyHeld => true
    @eventing_postgres.LeaseAcquisition::Acquired(extra) => {
      extra.close()
      false
    }
  }

  // Distinct AdvisoryLockKey can be acquired independently at the same time.
  let distinct_key_acquired = match coord_2.try_acquire(key_b) {
    @eventing_postgres.LeaseAcquisition::Acquired(other_lease) => {
      defer @async.protect_from_cancel(() => other_lease.close())
      let ok = other_lease.verify_held()
      other_lease.release()
      ok
    }
    @eventing_postgres.LeaseAcquisition::AlreadyHeld => false
  }

  winner.release()
  ExclusivityTrace::{
    acquired_count,
    already_held_count,
    second_contender_already_held,
    distinct_key_acquired,
    leader_pid,
    pool_pids_distinct,
    pool_in_use_after: pool.in_use_count(),
  }
}

///|
/// Scenario 2: verify_held liveness and post-release invalidation.
async fn run_case_verify_and_invalidation(
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> VerifyAndInvalidationTrace {
  let schema = @eventing_postgres.PgSchemaName("leader_case_2")
  let projection = @eventing.ProjectionName("verify-lifecycle")
  let lock_key = @eventing_postgres.AdvisoryLockKey::for_projection(
    schema, projection,
  )
  let coordinator = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  guard coordinator.try_acquire_for_projection(schema~, projection~)
    is @eventing_postgres.LeaseAcquisition::Acquired(lease) else {
    fail("expected initial acquisition for verify_held lifecycle test")
  }
  defer @async.protect_from_cancel(() => lease.close())

  let observed_lease_key = lease.lock_key()
  let released_flag_before = lease.is_released()
  let held_before_release = lease.verify_held()

  lease.release()
  let released_flag_after = lease.is_released()
  let held_after_release = lease.verify_held()
  let second_release_already_released = try {
    lease.release()
    false
  } catch {
    @eventing_postgres.PgCoordinatorError::LeaseAlreadyReleased(lock_key=k) =>
      k == lock_key
    _ => false
  }

  VerifyAndInvalidationTrace::{
    held_before_release,
    released_flag_before,
    released_flag_after,
    held_after_release,
    second_release_already_released,
    expected_lock_key: lock_key,
    observed_lease_key,
  }
}

///|
/// Scenario 3: Clean release handoff paired with GapAwareCatchUp over event_progression.
async fn run_case_clean_handoff(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> CleanHandoffTrace {
  let schema = @eventing_postgres.PgSchemaName("leader_case_3")
  let projection = @eventing.ProjectionName("handoff-audit")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_010_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let checkpoints = @eventing_postgres.PgCheckpointStore::open(pool~, config~)

  let coord_1 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  let coord_2 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  let lock_key = @eventing_postgres.AdvisoryLockKey::for_projection(
    schema, projection,
  )

  guard coord_1.try_acquire(lock_key)
    is @eventing_postgres.LeaseAcquisition::Acquired(lease_1) else {
    fail("expected leader 1 to acquire lock")
  }
  defer @async.protect_from_cancel(() => lease_1.close())
  let pid_1 = lease_1.backend_pid()

  let standby_blocked_while_held = match coord_2.try_acquire(lock_key) {
    @eventing_postgres.LeaseAcquisition::AlreadyHeld => true
    @eventing_postgres.LeaseAcquisition::Acquired(unexpected) => {
      unexpected.close()
      false
    }
  }

  // Leader 1 catches up event 1 and persists checkpoint 1.
  ignore(
    store_append(
      store,
      @eventing.StreamId("account-handoff-1"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("ho-1", "account.opened.v1", 100)],
      Some(@eventing.StreamType("account")),
    ),
  )
  let delivered : Array[Int64] = []
  let runner_1 = @eventing_postgres.GapAwareCatchUp(
    store~,
    checkpoints~,
    projection_name=projection,
    batch_size=@eventing.BatchSize(10),
    codec=make_raw_passthrough_codec(),
    handler=@eventing.ProjectionHandler(batch => {
      for evt in batch {
        delivered.push(evt.global_position().to_int64())
      }
    }),
  )
  let sum_1 = runner_1.catch_up_all()

  // Cleanly release leadership on leader 1; standby must acquire immediately on first attempt.
  lease_1.release()

  let mut standby_acquired_immediately = false
  let mut standby_verify_held = false
  let mut standby_distinct_pid = false
  let mut leader2_processed = 0
  let mut leader2_checkpoint : @eventing.GlobalPosition? = None

  match coord_2.try_acquire(lock_key) {
    @eventing_postgres.LeaseAcquisition::Acquired(lease_2) => {
      defer @async.protect_from_cancel(() => lease_2.close())
      standby_acquired_immediately = true
      standby_verify_held = lease_2.verify_held()
      standby_distinct_pid = lease_2.backend_pid() != pid_1

      // Append event 2; standby resumes from checkpoint 1 and delivers only event 2.
      ignore(
        store_append(
          store,
          @eventing.StreamId("account-handoff-2"),
          @eventing.ExpectedVersion::NoStream,
          [make_amount_event("ho-2", "account.opened.v1", 250)],
          Some(@eventing.StreamType("account")),
        ),
      )
      let runner_2 = @eventing_postgres.GapAwareCatchUp(
        store~,
        checkpoints~,
        projection_name=projection,
        batch_size=@eventing.BatchSize(10),
        codec=make_raw_passthrough_codec(),
        handler=@eventing.ProjectionHandler(batch => {
          for evt in batch {
            delivered.push(evt.global_position().to_int64())
          }
        }),
      )
      let sum_2 = runner_2.catch_up_all()
      leader2_processed = sum_2.events_processed()
      leader2_checkpoint = sum_2.last_position()
      lease_2.release()
    }
    @eventing_postgres.LeaseAcquisition::AlreadyHeld => ()
  }

  let persisted_checkpoint = cp_load(checkpoints, projection)
  CleanHandoffTrace::{
    standby_blocked_while_held,
    leader1_processed: sum_1.events_processed(),
    leader1_checkpoint: sum_1.last_position(),
    standby_acquired_immediately,
    standby_verify_held,
    standby_distinct_pid,
    leader2_processed,
    leader2_checkpoint,
    delivered_positions: ReadOnlyArray::from_array(delivered),
    persisted_checkpoint,
  }
}

///|
/// Scenario 4: Automatic failover after client-side session close and server-side termination.
async fn run_case_disconnect_failover(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> DisconnectFailoverTrace {
  let schema = @eventing_postgres.PgSchemaName("leader_case_4")
  let key_close = @eventing_postgres.AdvisoryLockKey::for_projection(
    schema,
    @eventing.ProjectionName("failover-close"),
  )
  let key_term = @eventing_postgres.AdvisoryLockKey::for_projection(
    schema,
    @eventing.ProjectionName("failover-terminate"),
  )
  let coord_1 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  let coord_2 = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)

  // Part A: Client-side session drop via close() (no pg_advisory_unlock call).
  guard coord_1.try_acquire(key_close)
    is @eventing_postgres.LeaseAcquisition::Acquired(lease_close) else {
    fail("expected leader 1 to acquire key_close")
  }
  lease_close.close()
  let client_close_invalidated = lease_close.is_released()
  let client_close_verify_false = !lease_close.verify_held()
  let mut standby_acquired_after_close = false
  let mut standby_verify_after_close = false
  match wait_acquire_after_disconnect(coord_2, key_close) {
    Some(standby) => {
      defer @async.protect_from_cancel(() => standby.close())
      standby_acquired_after_close = true
      standby_verify_after_close = standby.verify_held()
      standby.release()
    }
    None => ()
  }

  // Part B: Server-side backend termination via pg_terminate_backend(pid) simulating crash/network drop.
  guard coord_1.try_acquire(key_term)
    is @eventing_postgres.LeaseAcquisition::Acquired(lease_term) else {
    fail("expected leader 1 to acquire key_term")
  }
  defer @async.protect_from_cancel(() => lease_term.close())
  let victim_pid = lease_term.backend_pid()
  let term_rows = pool.query(
    @eventing_postgres.PgQuery()
    .sql("SELECT pg_terminate_backend(")
    .param(@eventing_postgres.PgParam::Int(victim_pid))
    .sql(")"),
  )
  let terminated_backend_ok = !term_rows.is_empty() && term_rows[0].bool(0)

  // Wait until standby acquires leadership, proving PostgreSQL auto-released the session advisory lock.
  let mut standby_acquired_after_terminate = false
  let mut standby_verify_after_terminate = false
  match wait_acquire_after_disconnect(coord_2, key_term) {
    Some(standby) => {
      defer @async.protect_from_cancel(() => standby.close())
      standby_acquired_after_terminate = true
      standby_verify_after_terminate = standby.verify_held()
      standby.release()
    }
    None => ()
  }

  // Now verify_held on the terminated leader detects the broken session, returns false, and invalidates it.
  let terminated_leader_verify_false = !lease_term.verify_held()
  let terminated_leader_is_released = lease_term.is_released()
  let terminated_leader_release_already_released = try {
    lease_term.release()
    false
  } catch {
    @eventing_postgres.PgCoordinatorError::LeaseAlreadyReleased(lock_key=k) =>
      k == key_term
    _ => false
  }

  DisconnectFailoverTrace::{
    client_close_invalidated,
    client_close_verify_false,
    standby_acquired_after_close,
    standby_verify_after_close,
    terminated_backend_ok,
    terminated_leader_verify_false,
    terminated_leader_is_released,
    terminated_leader_release_already_released,
    standby_acquired_after_terminate,
    standby_verify_after_terminate,
  }
}

///|
priv struct PgLeaderWorld {
  traces : PgLeaderTraces
  mut active_case : String
}

///|
impl @moonspec.World for PgLeaderWorld with fn configure(self, setup) {
  setup.given0(
    "a PostgreSQL test case with two PgLeaderCoordinator instances contending for the same AdvisoryLockKey",
    () => self.active_case = "exclusivity",
  )
  setup.when0(
    "both coordinators attempt to acquire the same lock key concurrently alongside query-pool traffic",
    () => @expect.expect(self.active_case).to_equal("exclusivity"),
  )
  setup.then0(
    "exactly one coordinator acquires a PgLeaderLease and the other observes AlreadyHeld",
    () => {
      let t = self.traces.exclusivity
      @expect.expect_all(s => {
        s.expect(t.acquired_count).to_equal(1)
        s.expect(t.already_held_count).to_equal(1)
        s.expect(t.second_contender_already_held).to_be_true()
      })
    },
  )
  setup.then0(
    "the leader lease owns a dedicated backend session separate from pooled query connections while another key can be acquired independently",
    () => {
      let t = self.traces.exclusivity
      @expect.expect_all(s => {
        s.expect(t.leader_pid > 0).to_be_true()
        s.expect(t.pool_pids_distinct).to_be_true()
        s.expect(t.distinct_key_acquired).to_be_true()
        s.expect(t.pool_in_use_after).to_equal(0)
      })
    },
  )

  setup.given0("a PostgreSQL test case with an active PgLeaderLease", () => {
    self.active_case = "verify_invalidation"
  })
  setup.when0(
    "the leader checks verify_held, releases the lease, and attempts to check or release it again",
    () => @expect.expect(self.active_case).to_equal("verify_invalidation"),
  )
  setup.then0("verify_held returns true while held and false after release", () => {
    let t = self.traces.verify_invalidation
    @expect.expect_all(s => {
      s.expect(t.observed_lease_key).to_equal(t.expected_lock_key)
      s.expect(t.released_flag_before).to_be_false()
      s.expect(t.held_before_release).to_be_true()
      s.expect(t.released_flag_after).to_be_true()
      s.expect(t.held_after_release).to_be_false()
    })
  })
  setup.then0(
    "calling release a second time raises LeaseAlreadyReleased without reusing the session",
    () => {
      let t = self.traces.verify_invalidation
      @expect.expect(t.second_release_already_released).to_be_true()
    },
  )

  setup.given0(
    "a PostgreSQL test case with an active leader holding a projection advisory lock and a standby coordinator",
    () => self.active_case = "clean_handoff",
  )
  setup.when0(
    "the standby observes AlreadyHeld, the leader catches up event 1 and calls release, and the standby immediately calls try_acquire",
    () => @expect.expect(self.active_case).to_equal("clean_handoff"),
  )
  setup.then0(
    "the standby acquires leadership on its first attempt after release and catches up event 2 cleanly from event_progression",
    () => {
      let t = self.traces.clean_handoff
      let pos1 = Some(@eventing.GlobalPosition(1L))
      let pos2 = Some(@eventing.GlobalPosition(2L))
      @expect.expect_all(s => {
        s.expect(t.standby_blocked_while_held).to_be_true()
        s.expect(t.leader1_processed).to_equal(1)
        s.expect(t.leader1_checkpoint).to_equal(pos1)
        s.expect(t.standby_acquired_immediately).to_be_true()
        s.expect(t.standby_verify_held).to_be_true()
        s.expect(t.standby_distinct_pid).to_be_true()
        s.expect(t.leader2_processed).to_equal(1)
        s.expect(t.leader2_checkpoint).to_equal(pos2)
        s.expect(t.delivered_positions).to_equal([1L, 2L])
        s.expect(t.persisted_checkpoint).to_equal(pos2)
      })
    },
  )

  setup.given0(
    "a PostgreSQL test case exercising both client-side session close and server-side backend termination",
    () => self.active_case = "disconnect_failover",
  )
  setup.when0(
    "leader 1 drops its dedicated session via close and leader 2 is terminated by pg_terminate_backend",
    () => @expect.expect(self.active_case).to_equal("disconnect_failover"),
  )
  setup.then0(
    "the standby acquires leadership automatically after client-side close",
    () => {
      let t = self.traces.disconnect_failover
      @expect.expect_all(s => {
        s.expect(t.client_close_invalidated).to_be_true()
        s.expect(t.client_close_verify_false).to_be_true()
        s.expect(t.standby_acquired_after_close).to_be_true()
        s.expect(t.standby_verify_after_close).to_be_true()
      })
    },
  )
  setup.then0(
    "leader 2 observes verify_held false and LeaseAlreadyReleased after backend termination while the standby acquires leadership cleanly",
    () => {
      let t = self.traces.disconnect_failover
      @expect.expect_all(s => {
        s.expect(t.terminated_backend_ok).to_be_true()
        s.expect(t.standby_acquired_after_terminate).to_be_true()
        s.expect(t.standby_verify_after_terminate).to_be_true()
        s.expect(t.terminated_leader_verify_false).to_be_true()
        s.expect(t.terminated_leader_is_released).to_be_true()
        s.expect(t.terminated_leader_release_already_released).to_be_true()
      })
    },
  )
}

///|
let postgres_leader_coordination_feature : String =
  #|Feature: PostgreSQL dedicated-session advisory lock leader coordination
  #|
  #|  Scenario: Single-leader exclusivity grants leadership to exactly one contender on a dedicated session
  #|    Given a PostgreSQL test case with two PgLeaderCoordinator instances contending for the same AdvisoryLockKey
  #|    When both coordinators attempt to acquire the same lock key concurrently alongside query-pool traffic
  #|    Then exactly one coordinator acquires a PgLeaderLease and the other observes AlreadyHeld
  #|    And the leader lease owns a dedicated backend session separate from pooled query connections while another key can be acquired independently
  #|
  #|  Scenario: verify_held reports live leadership and post-release invalidation prevents lease reuse
  #|    Given a PostgreSQL test case with an active PgLeaderLease
  #|    When the leader checks verify_held, releases the lease, and attempts to check or release it again
  #|    Then verify_held returns true while held and false after release
  #|    And calling release a second time raises LeaseAlreadyReleased without reusing the session
  #|
  #|  Scenario: Clean release hands off leadership immediately to a standby coordinator
  #|    Given a PostgreSQL test case with an active leader holding a projection advisory lock and a standby coordinator
  #|    When the standby observes AlreadyHeld, the leader catches up event 1 and calls release, and the standby immediately calls try_acquire
  #|    Then the standby acquires leadership on its first attempt after release and catches up event 2 cleanly from event_progression
  #|
  #|  Scenario: Automatic failover releases the advisory lock after leader session disconnect or termination
  #|    Given a PostgreSQL test case exercising both client-side session close and server-side backend termination
  #|    When leader 1 drops its dedicated session via close and leader 2 is terminated by pg_terminate_backend
  #|    Then the standby acquires leadership automatically after client-side close
  #|    And leader 2 observes verify_held false and LeaseAlreadyReleased after backend termination while the standby acquires leadership cleanly
  #|

///|
/// Real-PostgreSQL Gherkin acceptance suite verifying dedicated-session `PgLeaderCoordinator`
/// exclusivity, `verify_held` liveness, post-release invalidation, clean handoff, and automatic
/// session-disconnect failover against `moonrockz/testcontainers-postgres`.
async test "acceptance: PostgreSQL dedicated-session advisory lock leader coordination" {
  @tc_runtime.with_session(session => {
    @pg_runtime.with_postgres(session, @pg_container.PostgresRequest(), pg => {
      let info = pg.connection()
      let conn_cfg = make_pg_connection(info)
      let pool_cfg = @eventing_postgres.PoolConfig(
        min_connections=0,
        max_connections=8,
        acquire_timeout=@eventing_postgres.DurationMillis(10_000L),
      )
      let pool = @eventing_postgres.PgPool(connection=conn_cfg, pool=pool_cfg)
      defer @async.protect_from_cancel(() => pool.close())

      let traces = PgLeaderTraces::{
        exclusivity: run_case_leader_exclusivity(pool, conn_cfg) catch {
          err =>
            fail("run_case_leader_exclusivity failed: \{@debug.to_string(err)}")
        },
        verify_invalidation: run_case_verify_and_invalidation(conn_cfg) catch {
          err =>
            fail(
              "run_case_verify_and_invalidation failed: \{@debug.to_string(err)}",
            )
        },
        clean_handoff: run_case_clean_handoff(pool, conn_cfg) catch {
          err => fail("run_case_clean_handoff failed: \{@debug.to_string(err)}")
        },
        disconnect_failover: run_case_disconnect_failover(pool, conn_cfg) catch {
          err =>
            fail(
              "run_case_disconnect_failover failed: \{@debug.to_string(err)}",
            )
        },
      }
      run_gherkin_feature(
        "features/postgres_leader_coordination.feature",
        postgres_leader_coordination_feature,
        () => PgLeaderWorld::{ traces, active_case: "", },
      )
    })
  })
}
