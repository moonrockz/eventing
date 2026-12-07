# postgres-async-coordination Specification

## Purpose

Defines the PostgreSQL async projection wake-up and coordination primitives: dedicated-connection `LISTEN`/`NOTIFY` listening, sequence-gap-aware catch-up watermark tracking, and dedicated-session PostgreSQL advisory lock leader coordination.

## Requirements

### Requirement: Dedicated-connection LISTEN and NOTIFY isolation
When a notification listener subscribes to a validated `PgChannelName`, the system SHALL open and own a dedicated `PgConn` that is never shared with or multiplexed against regular query or pool connections, and SHALL deliver transactional `pg_notify` payloads emitted on committed appends as typed `EventNotification` values.

#### Scenario: Committed append wakes dedicated listener without losing frames
- **WHEN** a `PgNotificationListener` listens on a dedicated `PgConn` while concurrent queries execute on the store's connection pool and an `append` commits on stream `"account-42"`
- **THEN** the listener receives the typed `EventNotification` carrying the stream identifier and highest committed `GlobalPosition` without dropped `'A'` frames

#### Scenario: Rolled-back append emits no notification
- **WHEN** an `append` transaction rolls back due to an optimistic concurrency conflict or failed inline projection
- **THEN** PostgreSQL discards the transactional `pg_notify` and the dedicated listener receives no notification

### Requirement: Clean cancellation and timeout on notification listening
When a caller awaits `next_notification` with a timeout or cancels the listener task during shutdown, the listener SHALL terminate cleanly without hanging on the PostgreSQL socket and SHALL report the result through a typed discriminated union (`Received`, `TimedOut`, or `Closed`).

#### Scenario: Idle listener returns TimedOut when no append occurs
- **WHEN** `next_notification` waits with a finite timeout and no events are appended before the timeout expires
- **THEN** `next_notification` returns `TimedOut` cleanly and leaves the dedicated connection usable for subsequent waits

#### Scenario: Closing or cancelling the listener exits promptly
- **WHEN** a caller closes or cancels an active `PgNotificationListener` while it awaits `next_notification`
- **THEN** the wait unblocks promptly, returns `Closed` (or cancellation), and releases the dedicated `PgConn`

### Requirement: Sequence-gap-aware catch-up watermark tracking
When an async checkpointed projection catches up over `read_all` and observes a gap in `BIGSERIAL` `seq_id` values, the system SHALL deliver only the contiguous prefix immediately and SHALL retain the checkpoint before the gap until either the missing `seq_id` commits or PostgreSQL transaction snapshot bounds (`pg_snapshot_xmin >= observed_xmax`) prove every writer active at gap detection has finished; a timer alone SHALL NOT skip an unresolved gap.

#### Scenario: Out-of-order concurrent commit is not skipped
- **WHEN** transaction B commits `seq_id = 11` before transaction A commits `seq_id = 10`, and the catch-up runner reads while `10` is still uncommitted
- **THEN** the runner holds the checkpoint at `9`, and once transaction A commits `seq_id = 10`, the next catch-up pass delivers `10` then `11` in strict `GlobalPosition` order and advances the checkpoint to `11`

#### Scenario: Slow writer exceeding stall warning threshold is still delivered in order
- **WHEN** transaction A holds an open transaction after allocating `seq_id = 10` for longer than the configured `stall_warning_threshold` while transaction B commits `seq_id = 11`
- **THEN** catch-up reports a stall warning status, continues holding the checkpoint at `9` while `pg_snapshot_xmin < observed_xmax`, and delivers `10` then `11` in strict order once transaction A commits

#### Scenario: Permanent gap from rolled-back transaction advances after snapshot completion proof
- **WHEN** transaction A acquires an `xid8` and `seq_id = 10` and rolls back while transaction B commits `seq_id = 11`, and a subsequent snapshot proves `pg_snapshot_xmin >= observed_xmax`
- **THEN** the runner confirms no older writer remains active, skips the permanent rolled-back gap at `10`, delivers `11`, and advances the checkpoint to `11`

### Requirement: Dedicated-session advisory lock leader coordination
The system SHALL provide a PostgreSQL advisory lock leader coordinator (`PgLeaderCoordinator`) backed by a dedicated session `PgConn` (never returned to a query pool while held) using `pg_try_advisory_lock` and `pg_advisory_unlock` keyed by a validated `AdvisoryLockKey`, returning a typestate `PgLeaderLease` only to the active leader.

#### Scenario: Only one node acquires leadership for an AdvisoryLockKey
- **WHEN** two `PgLeaderCoordinator` instances attempt to acquire the same `AdvisoryLockKey` concurrently against PostgreSQL
- **THEN** exactly one receives `Acquired(PgLeaderLease)` and the other receives `AlreadyHeld`

#### Scenario: Standby acquires leadership after leader release or disconnect
- **WHEN** the active leader releases its `PgLeaderLease` or its dedicated session `PgConn` closes
- **THEN** PostgreSQL releases the session advisory lock and a standby coordinator acquires `Acquired(PgLeaderLease)` on its next attempt
