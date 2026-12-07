Feature: PostgreSQL dedicated-session advisory lock leader coordination

  Scenario: Single-leader exclusivity grants leadership to exactly one contender on a dedicated session
    Given a PostgreSQL test case with two PgLeaderCoordinator instances contending for the same AdvisoryLockKey
    When both coordinators attempt to acquire the same lock key concurrently alongside query-pool traffic
    Then exactly one coordinator acquires a PgLeaderLease and the other observes AlreadyHeld
    And the leader lease owns a dedicated backend session separate from pooled query connections while another key can be acquired independently

  Scenario: verify_held reports live leadership and post-release invalidation prevents lease reuse
    Given a PostgreSQL test case with an active PgLeaderLease
    When the leader checks verify_held, releases the lease, and attempts to check or release it again
    Then verify_held returns true while held and false after release
    And calling release a second time raises LeaseAlreadyReleased without reusing the session

  Scenario: Clean release hands off leadership immediately to a standby coordinator
    Given a PostgreSQL test case with an active leader holding a projection advisory lock and a standby coordinator
    When the standby observes AlreadyHeld, the leader catches up event 1 and calls release, and the standby immediately calls try_acquire
    Then the standby acquires leadership on its first attempt after release and catches up event 2 cleanly from event_progression

  Scenario: Automatic failover releases the advisory lock after leader session disconnect or termination
    Given a PostgreSQL test case exercising both client-side session close and server-side backend termination
    When leader 1 drops its dedicated session via close and leader 2 is terminated by pg_terminate_backend
    Then the standby acquires leadership automatically after client-side close
    And leader 2 observes verify_held false and LeaseAlreadyReleased after backend termination while the standby acquires leadership cleanly
