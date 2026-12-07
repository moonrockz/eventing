///|
priv struct ConcurrentTrafficTrace {
  listener_pid : Int32
  pool_pids_distinct : Bool
  concurrent_queries_completed : Int32
  expected_notifications : ReadOnlyArray[@eventing_postgres.EventNotification]
  received_notifications : ReadOnlyArray[@eventing_postgres.EventNotification]
  pool_in_use_after : Int32
}

///|
priv struct RolledBackNotifyTrace {
  initial_received : Bool
  conflict_raised : Bool
  inline_rollback_raised : Bool
  tx_rollback_raised : Bool
  poll_after_rollbacks : @eventing_postgres.NotificationPollResult
  followup_received_seq : Int64?
  followup_expected_seq : Int64?
}

///|
priv struct ShutdownLifecycleTrace {
  idle_poll : @eventing_postgres.NotificationPollResult
  still_open_after_timeout : Bool
  post_timeout_received : Bool
  concurrent_close_result : @eventing_postgres.NotificationPollResult?
  closed_flag_after_close : Bool
  poll_after_close : @eventing_postgres.NotificationPollResult
  cancelled_listener_closed : Bool
  cancelled_poll_after : @eventing_postgres.NotificationPollResult
}

///|
priv struct DelayedCommitGapTrace {
  initial_delivered : ReadOnlyArray[Int64]
  initial_checkpoint : @eventing.GlobalPosition?
  poll1_processed : Int32
  poll1_checkpoint : @eventing.GlobalPosition?
  poll1_status : @eventing_postgres.CatchUpStatus
  poll2_processed : Int32
  poll2_checkpoint : @eventing.GlobalPosition?
  poll2_status : @eventing_postgres.CatchUpStatus
  poll3_processed : Int32
  poll3_checkpoint : @eventing.GlobalPosition?
  poll3_status : @eventing_postgres.CatchUpStatus
  all_delivered_positions : ReadOnlyArray[Int64]
  persisted_checkpoint : @eventing.GlobalPosition?
  pending_gap_after : @eventing_postgres.PendingGap?
}

///|
priv struct RolledBackGapTrace {
  initial_checkpoint : @eventing.GlobalPosition?
  while_open_hold_status : @eventing_postgres.CatchUpStatus
  while_open_stall_status : @eventing_postgres.CatchUpStatus
  while_open_checkpoint : @eventing.GlobalPosition?
  after_rollback_status : @eventing_postgres.CatchUpStatus
  after_rollback_checkpoint : @eventing.GlobalPosition?
  after_rollback_pending_gap : @eventing_postgres.PendingGap?
  followup_status : @eventing_postgres.CatchUpStatus
  followup_checkpoint : @eventing.GlobalPosition?
  delivered_positions : ReadOnlyArray[Int64]
  persisted_checkpoint : @eventing.GlobalPosition?
}

///|
priv struct PgListenGapsTraces {
  concurrent_traffic : ConcurrentTrafficTrace
  rolled_back_notify : RolledBackNotifyTrace
  shutdown_lifecycle : ShutdownLifecycleTrace
  delayed_commit_gap : DelayedCommitGapTrace
  rolled_back_gap : RolledBackGapTrace
}

///|
fn make_raw_passthrough_codec() -> @eventing.EventCodec[@eventing.Payload] {
  @eventing.EventCodec(
    encode=payload => {
      @eventing.EncodedEvent(
        event_type=try! @eventing.EventType("account.event.v1"),
        payload~,
      )
    },
    decode=(_event_type, payload) => payload,
  )
}

///|
/// Scenario 1: Zero dropped 'A' notification frames under concurrent query-pool traffic.
async fn run_case_listen_concurrent_traffic(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> ConcurrentTrafficTrace {
  let schema = @eventing_postgres.PgSchemaName("listen_case_1")
  let channel = @eventing_postgres.PgChannelName("chan_listen_1")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_001_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema~,
    notify_channel=Some(channel),
  )
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)

  let listener = @eventing_postgres.PgNotificationListener::connect(
    connection=conn_cfg,
    channel~,
  )
  defer @async.protect_from_cancel(() => listener.close())
  let listener_pid = listener.backend_pid()

  let expected : Array[@eventing_postgres.EventNotification] = []
  let received : Array[@eventing_postgres.EventNotification] = []
  let mut pool_pids_distinct = true
  let mut concurrent_queries_completed = 0

  @async.with_task_group(group => {
    // Dedicated reader task draining all 12 notifications concurrently.
    let reader_task = group.spawn(() => {
      for _ in 0..<12 {
        match
          listener.next_notification(
            timeout=Some(@eventing_postgres.DurationMillis(10_000L)),
          ) {
          @eventing_postgres.NotificationPollResult::Received(notif) =>
            received.push(notif)
          other =>
            fail(
              "expected Received notification during concurrent traffic, got \{@debug.to_string(other)}",
            )
        }
      }
    })

    // Concurrent query-pool traffic executing SELECT pg_backend_pid() and read_all in parallel.
    let traffic_task = group.spawn(() => {
      @async.with_task_group(sub => {
        for q in 0..<24 {
          sub.spawn_bg(() => {
            let rows = pool.query(
              @eventing_postgres.PgQuery::from_sql("SELECT pg_backend_pid()"),
            )
            if !rows.is_empty() {
              let pid = rows[0].int(0)
              if pid == listener_pid {
                pool_pids_distinct = false
              }
            }
            if q % 3 == 0 {
              ignore(
                @eventing.EventStore::read_all(
                  store,
                  options=@eventing.ReadAllOptions::default(),
                ),
              )
            }
            concurrent_queries_completed += 1
          })
        }
      })
    })

    // 12 sequential committed appends mixing 1-event and 2-event batches and optional StreamType.
    for i in 1..<=12 {
      let sid = @eventing.StreamId("account-traffic-\{i}")
      let st : @eventing.StreamType? = if i % 2 == 0 {
        Some(@eventing.StreamType("account"))
      } else {
        None
      }
      let batch : ReadOnlyArray[@eventing.ProposedEvent] = if i % 3 == 0 {
        [
          make_amount_event("tr-\{i}-a", "account.opened.v1", i * 10),
          make_amount_event("tr-\{i}-b", "account.deposited.v1", i * 5),
        ]
      } else {
        [make_amount_event("tr-\{i}-a", "account.opened.v1", i * 10)]
      }
      let res = store_append(
        store,
        sid,
        @eventing.ExpectedVersion::NoStream,
        batch,
        st,
      )
      expected.push(
        @eventing_postgres.EventNotification(
          stream_id=sid,
          stream_type=st,
          last_global_position=res.last_global_position().unwrap(),
          event_count=@eventing.BatchSize(batch.length()),
        ),
      )
    }

    traffic_task.wait()
    reader_task.wait()
  })

  ConcurrentTrafficTrace::{
    listener_pid,
    pool_pids_distinct,
    concurrent_queries_completed,
    expected_notifications: ReadOnlyArray::from_array(expected),
    received_notifications: ReadOnlyArray::from_array(received),
    pool_in_use_after: pool.in_use_count(),
  }
}

///|
/// Scenario 2: Rolled-back appends emit no PostgreSQL notification.
async fn run_case_rolled_back_notify(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> RolledBackNotifyTrace {
  let schema = @eventing_postgres.PgSchemaName("listen_case_2")
  let channel = @eventing_postgres.PgChannelName("chan_listen_2")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_002_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema~,
    notify_channel=Some(channel),
  )
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let base_store = @eventing_postgres.PgEventStore::open(pool~, config~)

  let listener = @eventing_postgres.PgNotificationListener::connect(
    connection=conn_cfg,
    channel~,
  )
  defer @async.protect_from_cancel(() => listener.close())

  let sid = @eventing.StreamId("account-rb")
  ignore(
    store_append(
      base_store,
      sid,
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("rb-init", "account.opened.v1", 100)],
      Some(@eventing.StreamType("account")),
    ),
  )
  let initial_received = match
    listener.next_notification(
      timeout=Some(@eventing_postgres.DurationMillis(3_000L)),
    ) {
    @eventing_postgres.NotificationPollResult::Received(n) =>
      n.stream_id() == sid && n.event_count().to_int() == 1
    _ => false
  }

  // 2a: Optimistic concurrency conflict.
  let conflict_raised = try {
    ignore(
      store_append(
        base_store,
        sid,
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("rb-conflict", "account.opened.v1", 200)],
        Some(@eventing.StreamType("account")),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::ConcurrencyConflict(..) => true
    _ => false
  }

  // 2b: Failing inline projection rolls back events + deferred pg_notify.
  let failing_store = base_store.with_inline_projection(
    @eventing_postgres.inline_projection(
      name=@eventing.ProjectionName("failing-inline"),
      apply=(_tx, _events) => {
        raise @eventing.EventStoreError::StorageError(
          reason="simulated inline projection failure",
        )
      },
    ),
  )
  let inline_rollback_raised = try {
    ignore(
      store_append(
        failing_store,
        @eventing.StreamId("account-rb-inline"),
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("rb-inline-1", "account.opened.v1", 300)],
        None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }

  // 2c: Caller-owned transaction rollback discards pg_notify emitted inside the tx.
  let rb_tx_stream = @eventing.StreamId("account-rb-tx")
  let rb_tx_event = make_amount_event("rb-tx-1", "account.opened.v1", 400)
  let tx_rollback_raised = try {
    let _ : Unit = base_store.with_transaction(tx => {
      ignore(
        tx.append_in_tx(rb_tx_stream, @eventing.ExpectedVersion::NoStream, [
          rb_tx_event,
        ]),
      )
      raise @eventing.EventStoreError::StorageError(
        reason="intentional outer transaction rollback",
      )
    })
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }

  let poll_after_rollbacks = listener.next_notification(
    timeout=Some(@eventing_postgres.DurationMillis(250L)),
  )

  // Follow-up real commit must still wake the exact same dedicated listener cleanly.
  let followup = store_append(
    base_store,
    sid,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
    [make_amount_event("rb-followup", "account.deposited.v1", 50)],
    None,
  )
  let followup_received_seq = match
    listener.next_notification(
      timeout=Some(@eventing_postgres.DurationMillis(3_000L)),
    ) {
    @eventing_postgres.NotificationPollResult::Received(n) =>
      Some(n.last_global_position().to_int64())
    _ => None
  }

  RolledBackNotifyTrace::{
    initial_received,
    conflict_raised,
    inline_rollback_raised,
    tx_rollback_raised,
    poll_after_rollbacks,
    followup_received_seq,
    followup_expected_seq: followup
    .last_global_position()
    .map(p => p.to_int64()),
  }
}

///|
/// Scenario 3: Clean TimedOut, concurrent Closed, and external cancellation shutdown.
async fn run_case_shutdown_lifecycle(
  pool : @eventing_postgres.PgPool,
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> ShutdownLifecycleTrace {
  let schema = @eventing_postgres.PgSchemaName("listen_case_3")
  let channel = @eventing_postgres.PgChannelName("chan_listen_3")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_003_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema~,
    notify_channel=Some(channel),
  )
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)

  // Part A: TimedOut leaves connection usable, then concurrent close() unblocks wait with Closed.
  let l1 = @eventing_postgres.PgNotificationListener::connect(
    connection=conn_cfg,
    channel~,
  )
  defer @async.protect_from_cancel(() => l1.close())

  let idle_poll = l1.next_notification(
    timeout=Some(@eventing_postgres.DurationMillis(80L)),
  )
  let still_open_after_timeout = !l1.is_closed()

  ignore(
    store_append(
      store,
      @eventing.StreamId("account-after-timeout"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("to-1", "account.opened.v1", 75)],
      None,
    ),
  )
  let post_timeout_received = match
    l1.next_notification(
      timeout=Some(@eventing_postgres.DurationMillis(3_000L)),
    ) {
    @eventing_postgres.NotificationPollResult::Received(n) =>
      n.stream_id() == @eventing.StreamId("account-after-timeout")
    _ => false
  }

  let mut concurrent_close_result : @eventing_postgres.NotificationPollResult? = None
  @async.with_task_group(group => {
    group.spawn_bg(() => concurrent_close_result = Some(l1.next_notification()))
    @async.sleep(60)
    l1.close()
  })
  let closed_flag_after_close = l1.is_closed()
  let poll_after_close = l1.next_notification(
    timeout=Some(@eventing_postgres.DurationMillis(50L)),
  )

  // Part B: External task cancellation closes the dedicated PgConn cleanly.
  let l2 = @eventing_postgres.PgNotificationListener::connect(
    connection=conn_cfg,
    channel~,
  )
  defer @async.protect_from_cancel(() => l2.close())

  @async.with_task_group(group => {
    let waiter = group.spawn(allow_failure=true, () => {
      ignore(l2.next_notification())
    })
    @async.sleep(60)
    waiter.cancel()
    ignore(@async.handle_cancellation(() => waiter.wait()) catch { _ => None })
  })
  let cancelled_listener_closed = l2.is_closed()
  let cancelled_poll_after = l2.next_notification(
    timeout=Some(@eventing_postgres.DurationMillis(50L)),
  )

  ShutdownLifecycleTrace::{
    idle_poll,
    still_open_after_timeout,
    post_timeout_received,
    concurrent_close_result,
    closed_flag_after_close,
    poll_after_close,
    cancelled_listener_closed,
    cancelled_poll_after,
  }
}

///|
/// Scenario 4: Delayed concurrent BIGSERIAL commit exceeding stall_warning_threshold is delivered
/// in strict order without skipping.
async fn run_case_delayed_commit_gap(
  pool : @eventing_postgres.PgPool,
) -> DelayedCommitGapTrace {
  let schema = @eventing_postgres.PgSchemaName("gap_case_4")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_004_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let checkpoints = @eventing_postgres.PgCheckpointStore(pool~, config~)
  let proj_name = @eventing.ProjectionName("audit-delayed-gap")

  let delivered : Array[Int64] = []
  let handler = @eventing.ProjectionHandler(batch => {
    for ev in batch {
      delivered.push(ev.global_position().to_int64())
    }
  })
  let policy = @eventing_postgres.GapPolicy(
    stall_warning_threshold=@eventing_postgres.DurationMillis(100L),
  )
  let catch_up = @eventing_postgres.GapAwareCatchUp(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(32),
    codec=make_raw_passthrough_codec(),
    handler~,
    policy~,
    clock=clock.clock(),
  )

  // Append seq_id = 1 and catch up to checkpoint 1.
  ignore(
    store_append(
      store,
      @eventing.StreamId("account-base"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("dg-1", "account.opened.v1", 100)],
      Some(@eventing.StreamType("account")),
    ),
  )
  let init_summary = catch_up.catch_up_once()
  let initial_delivered = ReadOnlyArray::from_array(delivered.copy())
  let initial_checkpoint = init_summary.last_position()

  // Writer A opens a transaction, allocates xid8 + BIGSERIAL seq_id = 2, and holds the tx open.
  let mut writer_a_allocated = false
  let mut allow_writer_a_commit = false
  let writer_a_ready_cond = @cond_var.Cond()
  let writer_a_commit_cond = @cond_var.Cond()

  let mut poll1_summary : @eventing_postgres.GapCatchUpSummary? = None
  let mut poll2_summary : @eventing_postgres.GapCatchUpSummary? = None
  let mut poll3_summary : @eventing_postgres.GapCatchUpSummary? = None

  let slow_stream = @eventing.StreamId("account-slow")
  let slow_event = make_amount_event("dg-2-slow", "account.opened.v1", 200)
  let slow_type = Some(@eventing.StreamType("account"))

  @async.with_task_group(group => {
    let writer_a = group.spawn(() => {
      store.with_transaction(tx => {
        ignore(
          tx.append_in_tx(
            slow_stream,
            @eventing.ExpectedVersion::NoStream,
            [slow_event],
            stream_type=slow_type,
          ),
        )
        writer_a_allocated = true
        writer_a_ready_cond.broadcast()
        while !allow_writer_a_commit {
          writer_a_commit_cond.wait()
        }
      })
    })

    while !writer_a_allocated {
      writer_a_ready_cond.wait()
    }

    // Writer B allocates seq_id = 3 and commits immediately while Writer A is still open.
    ignore(
      store_append(
        store,
        @eventing.StreamId("account-fast"),
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("dg-3-fast", "account.opened.v1", 300)],
        Some(@eventing.StreamType("account")),
      ),
    )

    // Poll 1: detects gap at 2 (HoldingGap), keeps checkpoint at 1.
    poll1_summary = Some(catch_up.catch_up_once())

    // Advance simulated clock by 500ms (5x threshold = 100ms) + real sleep while Writer A stays open.
    clock.advance(500L)
    @async.sleep(150)

    // Poll 2: must emit WaitingForActiveWriters and NEVER skip seq_id = 2!
    poll2_summary = Some(catch_up.catch_up_once())

    // Release Writer A to commit seq_id = 2.
    allow_writer_a_commit = true
    writer_a_commit_cond.broadcast()
    writer_a.wait()

    // Poll 3: delivers [2, 3] in strict order and advances checkpoint to 3.
    clock.advance(50L)
    poll3_summary = Some(catch_up.catch_up_all())
  })

  let p1 = poll1_summary.unwrap()
  let p2 = poll2_summary.unwrap()
  let p3 = poll3_summary.unwrap()
  let persisted_checkpoint = cp_load(checkpoints, proj_name)

  DelayedCommitGapTrace::{
    initial_delivered,
    initial_checkpoint,
    poll1_processed: p1.events_processed(),
    poll1_checkpoint: p1.last_position(),
    poll1_status: p1.status(),
    poll2_processed: p2.events_processed(),
    poll2_checkpoint: p2.last_position(),
    poll2_status: p2.status(),
    poll3_processed: p3.events_processed(),
    poll3_checkpoint: p3.last_position(),
    poll3_status: p3.status(),
    all_delivered_positions: ReadOnlyArray::from_array(delivered),
    persisted_checkpoint,
    pending_gap_after: catch_up.pending_gap(),
  }
}

///|
/// Scenario 5: Permanent rolled-back gap advances only once pg_snapshot_xmin >= observed_xmax.
async fn run_case_rolled_back_gap(
  pool : @eventing_postgres.PgPool,
) -> RolledBackGapTrace {
  let schema = @eventing_postgres.PgSchemaName("gap_case_5")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_005_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let checkpoints = @eventing_postgres.PgCheckpointStore(pool~, config~)
  let proj_name = @eventing.ProjectionName("audit-rollback-gap")

  let delivered : Array[Int64] = []
  let handler = @eventing.ProjectionHandler(batch => {
    for ev in batch {
      delivered.push(ev.global_position().to_int64())
    }
  })
  let policy = @eventing_postgres.GapPolicy(
    stall_warning_threshold=@eventing_postgres.DurationMillis(100L),
  )
  let catch_up = @eventing_postgres.GapAwareCatchUp(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(32),
    codec=make_raw_passthrough_codec(),
    handler~,
    policy~,
    clock=clock.clock(),
  )

  // Append seq_id = 1 and catch up.
  ignore(
    store_append(
      store,
      @eventing.StreamId("account-base-rb"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("rg-1", "account.opened.v1", 100)],
      None,
    ),
  )
  let init_summary = catch_up.catch_up_once()

  // Writer A allocates xid8 + BIGSERIAL seq_id = 2 and then intentionally rolls back.
  let mut writer_a_allocated = false
  let mut allow_writer_a_rollback = false
  let writer_a_ready_cond = @cond_var.Cond()
  let writer_a_rollback_cond = @cond_var.Cond()

  let mut hold_summary : @eventing_postgres.GapCatchUpSummary? = None
  let mut stall_summary : @eventing_postgres.GapCatchUpSummary? = None
  let mut skip_summary : @eventing_postgres.GapCatchUpSummary? = None

  let aborted_stream = @eventing.StreamId("account-aborted")
  let aborted_event = make_amount_event(
    "rg-2-aborted", "account.opened.v1", 200,
  )

  @async.with_task_group(group => {
    let writer_a = group.spawn(() => {
      try {
        let _ : Unit = store.with_transaction(tx => {
          ignore(
            tx.append_in_tx(
              aborted_stream,
              @eventing.ExpectedVersion::NoStream,
              [aborted_event],
            ),
          )
          writer_a_allocated = true
          writer_a_ready_cond.broadcast()
          while !allow_writer_a_rollback {
            writer_a_rollback_cond.wait()
          }
          raise @eventing.EventStoreError::StorageError(
            reason="intentional rollback to create permanent BIGSERIAL gap",
          )
        })
      } catch {
        @eventing.EventStoreError::StorageError(_) => ()
        err => raise err
      }
    })

    while !writer_a_allocated {
      writer_a_ready_cond.wait()
    }

    // Writer B commits seq_id = 3 while Writer A is still open.
    ignore(
      store_append(
        store,
        @eventing.StreamId("account-committed-3"),
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("rg-3-committed", "account.opened.v1", 300)],
        None,
      ),
    )

    // Poll 1: records PendingGap(missing_from=2, observed_xmax=...).
    hold_summary = Some(catch_up.catch_up_once())

    // Poll 2: advance clock past threshold while Writer A is still active -> WaitingForActiveWriters.
    clock.advance(400L)
    stall_summary = Some(catch_up.catch_up_once())

    // Now release Writer A to roll back seq_id = 2!
    allow_writer_a_rollback = true
    writer_a_rollback_cond.broadcast()
    writer_a.wait()

    // Poll 3: pg_snapshot_xmin >= observed_xmax proves seq_id = 2 permanently rolled back!
    clock.advance(50L)
    skip_summary = Some(catch_up.catch_up_once())
  })

  // Append seq_id = 4 and verify normal contiguous catch-up resumes cleanly.
  ignore(
    store_append(
      store,
      @eventing.StreamId("account-committed-4"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("rg-4-committed", "account.opened.v1", 400)],
      None,
    ),
  )
  let followup = catch_up.catch_up_once()
  let persisted_checkpoint = cp_load(checkpoints, proj_name)

  let h = hold_summary.unwrap()
  let st = stall_summary.unwrap()
  let sk = skip_summary.unwrap()

  RolledBackGapTrace::{
    initial_checkpoint: init_summary.last_position(),
    while_open_hold_status: h.status(),
    while_open_stall_status: st.status(),
    while_open_checkpoint: st.last_position(),
    after_rollback_status: sk.status(),
    after_rollback_checkpoint: sk.last_position(),
    after_rollback_pending_gap: catch_up.pending_gap(),
    followup_status: followup.status(),
    followup_checkpoint: followup.last_position(),
    delivered_positions: ReadOnlyArray::from_array(delivered),
    persisted_checkpoint,
  }
}

///|
priv struct PgListenGapsWorld {
  traces : PgListenGapsTraces
  mut active_case : String
}

///|
impl @moonspec.World for PgListenGapsWorld with fn configure(self, setup) {
  setup.given0(
    "a PostgreSQL test case with a dedicated PgNotificationListener and active query pool",
    () => self.active_case = "concurrent_traffic",
  )
  setup.when0(
    "12 committed appends execute alongside concurrent query-pool traffic",
    () => @expect.expect(self.active_case).to_equal("concurrent_traffic"),
  )
  setup.then0(
    "the listener uses a dedicated backend session separate from pooled query connections",
    () => {
      let t = self.traces.concurrent_traffic
      @expect.expect_all(s => {
        s.expect(t.listener_pid > 0).to_be_true()
        s.expect(t.pool_pids_distinct).to_be_true()
        s.expect(t.concurrent_queries_completed).to_equal(24)
        s.expect(t.pool_in_use_after).to_equal(0)
      })
    },
  )
  setup.then0(
    "all 12 typed EventNotification values arrive with exact stream and GlobalPosition metadata and zero dropped frames",
    () => {
      let t = self.traces.concurrent_traffic
      @expect.expect_all(s => {
        s.expect(t.received_notifications.length()).to_equal(12)
        s.expect(t.received_notifications).to_equal(t.expected_notifications)
      })
    },
  )

  setup.given0(
    "a PostgreSQL test case with a dedicated PgNotificationListener on a configured channel",
    () => self.active_case = "rolled_back_notify",
  )
  setup.when0(
    "a conflict, a failed inline projection, and a rolled-back with_transaction attempt to append",
    () => @expect.expect(self.active_case).to_equal("rolled_back_notify"),
  )
  setup.then0("no notification arrives for any rolled-back append", () => {
    let t = self.traces.rolled_back_notify
    @expect.expect_all(s => {
      s.expect(t.initial_received).to_be_true()
      s.expect(t.conflict_raised).to_be_true()
      s.expect(t.inline_rollback_raised).to_be_true()
      s.expect(t.tx_rollback_raised).to_be_true()
      s
      .expect(t.poll_after_rollbacks)
      .to_equal(@eventing_postgres.NotificationPollResult::TimedOut)
    })
  })
  setup.then0(
    "a subsequent committed append still wakes the same listener cleanly",
    () => {
      let t = self.traces.rolled_back_notify
      @expect.expect_all(s => {
        s.expect(t.followup_expected_seq is Some(_)).to_be_true()
        s.expect(t.followup_received_seq).to_equal(t.followup_expected_seq)
      })
    },
  )

  setup.given0(
    "a PostgreSQL test case exercising idle timeouts, explicit close, and task cancellation on PgNotificationListener",
    () => self.active_case = "shutdown_lifecycle",
  )
  setup.when0(
    "the listener times out while idle, is closed concurrently during an active wait, and is cancelled externally",
    () => @expect.expect(self.active_case).to_equal("shutdown_lifecycle"),
  )
  setup.then0(
    "the idle wait returns TimedOut and leaves the dedicated connection usable for later notifications",
    () => {
      let t = self.traces.shutdown_lifecycle
      @expect.expect_all(s => {
        s
        .expect(t.idle_poll)
        .to_equal(@eventing_postgres.NotificationPollResult::TimedOut)
        s.expect(t.still_open_after_timeout).to_be_true()
        s.expect(t.post_timeout_received).to_be_true()
      })
    },
  )
  setup.then0(
    "closing concurrently unblocks the active wait promptly with Closed",
    () => {
      let t = self.traces.shutdown_lifecycle
      @expect.expect_all(s => {
        s
        .expect(t.concurrent_close_result)
        .to_equal(Some(@eventing_postgres.NotificationPollResult::Closed))
        s.expect(t.closed_flag_after_close).to_be_true()
        s
        .expect(t.poll_after_close)
        .to_equal(@eventing_postgres.NotificationPollResult::Closed)
      })
    },
  )
  setup.then0(
    "cancelling an active wait releases the dedicated connection immediately",
    () => {
      let t = self.traces.shutdown_lifecycle
      @expect.expect_all(s => {
        s.expect(t.cancelled_listener_closed).to_be_true()
        s
        .expect(t.cancelled_poll_after)
        .to_equal(@eventing_postgres.NotificationPollResult::Closed)
      })
    },
  )

  setup.given0(
    "a PostgreSQL test case with GapAwareCatchUp and a slow concurrent writer holding seq_id 2",
    () => self.active_case = "delayed_commit_gap",
  )
  setup.when0(
    "a faster writer commits seq_id 3 and elapsed time exceeds stall_warning_threshold before writer A commits seq_id 2",
    () => @expect.expect(self.active_case).to_equal("delayed_commit_gap"),
  )
  setup.then0(
    "catch-up holds the checkpoint at 1 and reports HoldingGap then WaitingForActiveWriters without skipping seq_id 2",
    () => {
      let t = self.traces.delayed_commit_gap
      let pos1 = Some(@eventing.GlobalPosition(1L))
      let pos2 = @eventing.GlobalPosition(2L)
      let poll1_is_holding = match t.poll1_status {
        @eventing_postgres.CatchUpStatus::HoldingGap(missing_from~, ..) =>
          missing_from == pos2
        _ => false
      }
      @expect.expect_all(s => {
        s.expect(t.initial_delivered).to_equal([1L])
        s.expect(t.initial_checkpoint).to_equal(pos1)
        s.expect(t.poll1_processed).to_equal(0)
        s.expect(t.poll1_checkpoint).to_equal(pos1)
        s.expect(poll1_is_holding).to_be_true()
        s.expect(t.poll2_processed).to_equal(0)
        s.expect(t.poll2_checkpoint).to_equal(pos1)
        s
        .expect(t.poll2_status)
        .to_equal(
          @eventing_postgres.CatchUpStatus::WaitingForActiveWriters(
            missing_from=pos2,
            elapsed_ms=@eventing_postgres.DurationMillis(500L),
          ),
        )
      })
    },
  )
  setup.then0(
    "once writer A commits seq_id 2 catch-up delivers positions 2 and 3 in strict order and saves checkpoint 3",
    () => {
      let t = self.traces.delayed_commit_gap
      let pos3 = Some(@eventing.GlobalPosition(3L))
      @expect.expect_all(s => {
        s.expect(t.poll3_processed).to_equal(2)
        s.expect(t.poll3_checkpoint).to_equal(pos3)
        s
        .expect(t.poll3_status)
        .to_equal(@eventing_postgres.CatchUpStatus::CaughtUp)
        s.expect(t.all_delivered_positions).to_equal([1L, 2L, 3L])
        s.expect(t.persisted_checkpoint).to_equal(pos3)
        s.expect(t.pending_gap_after).to_equal(None)
      })
    },
  )

  setup.given0(
    "a PostgreSQL test case with GapAwareCatchUp and a concurrent writer that allocates seq_id 2 and later rolls back",
    () => self.active_case = "rolled_back_gap",
  )
  setup.when0(
    "a faster writer commits seq_id 3 while writer A is still active and writer A then rolls back",
    () => @expect.expect(self.active_case).to_equal("rolled_back_gap"),
  )
  setup.then0(
    "catch-up holds checkpoint 1 while writer A remains active even past stall_warning_threshold",
    () => {
      let t = self.traces.rolled_back_gap
      let pos1 = Some(@eventing.GlobalPosition(1L))
      let pos2 = @eventing.GlobalPosition(2L)
      let held = match t.while_open_hold_status {
        @eventing_postgres.CatchUpStatus::HoldingGap(missing_from~, ..) =>
          missing_from == pos2
        _ => false
      }
      @expect.expect_all(s => {
        s.expect(t.initial_checkpoint).to_equal(pos1)
        s.expect(held).to_be_true()
        s
        .expect(t.while_open_stall_status)
        .to_equal(
          @eventing_postgres.CatchUpStatus::WaitingForActiveWriters(
            missing_from=pos2,
            elapsed_ms=@eventing_postgres.DurationMillis(400L),
          ),
        )
        s.expect(t.while_open_checkpoint).to_equal(pos1)
      })
    },
  )
  setup.then0(
    "once writer A rolls back and pg_snapshot_xmin reaches observed_xmax catch-up skips permanent gap 2, delivers 3, and saves checkpoint 3",
    () => {
      let t = self.traces.rolled_back_gap
      let pos2 = @eventing.GlobalPosition(2L)
      let pos3 = Some(@eventing.GlobalPosition(3L))
      let pos4 = Some(@eventing.GlobalPosition(4L))
      let skipped_2 = match t.after_rollback_status {
        @eventing_postgres.CatchUpStatus::AdvancedPastPermanentGap(skipped~) =>
          skipped.from() == pos2 && skipped.through() == pos2
        _ => false
      }
      @expect.expect_all(s => {
        s.expect(skipped_2).to_be_true()
        s.expect(t.after_rollback_checkpoint).to_equal(pos3)
        s.expect(t.after_rollback_pending_gap).to_equal(None)
        s
        .expect(t.followup_status)
        .to_equal(@eventing_postgres.CatchUpStatus::Delivered)
        s.expect(t.followup_checkpoint).to_equal(pos4)
        s.expect(t.delivered_positions).to_equal([1L, 3L, 4L])
        s.expect(t.persisted_checkpoint).to_equal(pos4)
      })
    },
  )
}

///|
let postgres_listen_and_gaps_feature : String =
  #|Feature: PostgreSQL dedicated LISTEN/NOTIFY listener and sequence-gap-aware catch-up watermark
  #|
  #|  Scenario: Dedicated notification listener delivers every committed notification under concurrent query-pool traffic
  #|    Given a PostgreSQL test case with a dedicated PgNotificationListener and active query pool
  #|    When 12 committed appends execute alongside concurrent query-pool traffic
  #|    Then the listener uses a dedicated backend session separate from pooled query connections
  #|    And all 12 typed EventNotification values arrive with exact stream and GlobalPosition metadata and zero dropped frames
  #|
  #|  Scenario: Rolled-back appends emit no PostgreSQL notification
  #|    Given a PostgreSQL test case with a dedicated PgNotificationListener on a configured channel
  #|    When a conflict, a failed inline projection, and a rolled-back with_transaction attempt to append
  #|    Then no notification arrives for any rolled-back append
  #|    And a subsequent committed append still wakes the same listener cleanly
  #|
  #|  Scenario: Notification listener supports clean TimedOut, concurrent Closed, and external cancellation shutdown
  #|    Given a PostgreSQL test case exercising idle timeouts, explicit close, and task cancellation on PgNotificationListener
  #|    When the listener times out while idle, is closed concurrently during an active wait, and is cancelled externally
  #|    Then the idle wait returns TimedOut and leaves the dedicated connection usable for later notifications
  #|    And closing concurrently unblocks the active wait promptly with Closed
  #|    And cancelling an active wait releases the dedicated connection immediately
  #|
  #|  Scenario: Delayed concurrent BIGSERIAL commit exceeding stall warning threshold is delivered in strict order
  #|    Given a PostgreSQL test case with GapAwareCatchUp and a slow concurrent writer holding seq_id 2
  #|    When a faster writer commits seq_id 3 and elapsed time exceeds stall_warning_threshold before writer A commits seq_id 2
  #|    Then catch-up holds the checkpoint at 1 and reports HoldingGap then WaitingForActiveWriters without skipping seq_id 2
  #|    And once writer A commits seq_id 2 catch-up delivers positions 2 and 3 in strict order and saves checkpoint 3
  #|
  #|  Scenario: Permanent rolled-back BIGSERIAL gap advances only after pg_snapshot_xmin proves transaction completion
  #|    Given a PostgreSQL test case with GapAwareCatchUp and a concurrent writer that allocates seq_id 2 and later rolls back
  #|    When a faster writer commits seq_id 3 while writer A is still active and writer A then rolls back
  #|    Then catch-up holds checkpoint 1 while writer A remains active even past stall_warning_threshold
  #|    And once writer A rolls back and pg_snapshot_xmin reaches observed_xmax catch-up skips permanent gap 2, delivers 3, and saves checkpoint 3
  #|

///|
/// Real-PostgreSQL Gherkin acceptance suite verifying dedicated-connection `PgNotificationListener`
/// isolation, clean timeout/close/cancellation shutdown, and `GapAwareCatchUp` sequence-gap
/// recovery against `moonrockz/testcontainers-postgres` with non-`pg_` schema isolation.
async test "acceptance: PostgreSQL dedicated LISTEN/NOTIFY and sequence-gap-aware catch-up" {
  @tc_runtime.with_session(session => {
    @pg_runtime.with_postgres(session, @pg_container.PostgresRequest(), pg => {
      let info = pg.connection()
      let conn_cfg = make_pg_connection(info)
      let pool_cfg = @eventing_postgres.PoolConfig(
        min_connections=0,
        max_connections=12,
        acquire_timeout=@eventing_postgres.DurationMillis(10_000L),
      )
      let pool = @eventing_postgres.PgPool(connection=conn_cfg, pool=pool_cfg)
      defer @async.protect_from_cancel(() => pool.close())

      let traces = PgListenGapsTraces::{
        concurrent_traffic: run_case_listen_concurrent_traffic(pool, conn_cfg) catch {
          err =>
            fail(
              "run_case_listen_concurrent_traffic failed: \{@debug.to_string(err)}",
            )
        },
        rolled_back_notify: run_case_rolled_back_notify(pool, conn_cfg) catch {
          err =>
            fail("run_case_rolled_back_notify failed: \{@debug.to_string(err)}")
        },
        shutdown_lifecycle: run_case_shutdown_lifecycle(pool, conn_cfg) catch {
          err =>
            fail("run_case_shutdown_lifecycle failed: \{@debug.to_string(err)}")
        },
        delayed_commit_gap: run_case_delayed_commit_gap(pool) catch {
          err =>
            fail("run_case_delayed_commit_gap failed: \{@debug.to_string(err)}")
        },
        rolled_back_gap: run_case_rolled_back_gap(pool) catch {
          err =>
            fail("run_case_rolled_back_gap failed: \{@debug.to_string(err)}")
        },
      }
      run_gherkin_feature(
        "features/postgres_listen_and_gaps.feature",
        postgres_listen_and_gaps_feature,
        () => PgListenGapsWorld::{ traces, active_case: "", },
      )
    })
  })
}
