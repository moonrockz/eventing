///|
priv struct CommitVisibilityTrace {
  stream_id : String
  stream_version : @eventing.StreamVersion?
  committed_balance : Int64?
  notification_channel : String?
  notification_stream_id : String?
  notification_stream_type : String?
  notification_event_count : Int64?
  notification_last_seq_id : Int64?
  expected_last_seq_id : Int64?
}

///|
priv struct OrderingTrace {
  execution_order : ReadOnlyArray[String]
  proj_a_versions : ReadOnlyArray[Int64]
  proj_b_versions : ReadOnlyArray[Int64]
  proj_a_positions : ReadOnlyArray[Int64]
  proj_b_positions : ReadOnlyArray[Int64]
  proj_b_observed_balance : Int64?
  audit_balance : Int64?
}

///|
priv struct RollbackTrace {
  error_was_storage : Bool
  stream_version : @eventing.StreamVersion?
  stream_event_count : Int32
  balance_row_absent : Bool
  notification_received : Bool
}

///|
priv struct ConcurrentRacesTrace {
  // Inline projections + NoStream race
  inline_nostream_ok : Int32
  inline_nostream_conflict : Int32
  inline_nostream_25p02 : Int32
  inline_nostream_other_err : Int32
  inline_nostream_final_version : @eventing.StreamVersion?
  inline_nostream_hook_runs : Int32
  // Inline projections + Any race
  inline_any_ok : Int32
  inline_any_conflict : Int32
  inline_any_25p02 : Int32
  inline_any_other_err : Int32
  inline_any_versions : ReadOnlyArray[Int64]
  inline_any_balance : Int64?
  // with_transaction + NoStream race
  tx_nostream_ok : Int32
  tx_nostream_conflict : Int32
  tx_nostream_25p02 : Int32
  tx_nostream_other_err : Int32
  tx_nostream_outer_query_ok_after_conflict : Bool
  // with_transaction + Any race
  tx_any_ok : Int32
  tx_any_conflict : Int32
  tx_any_25p02 : Int32
  tx_any_other_err : Int32
  tx_any_versions : ReadOnlyArray[Int64]
  // Real SQLSTATE 23505 (cross-stream duplicate EventId) caught inside with_transaction
  tx_dup_23505_mapped_to_duplicate_event_id : Bool
  tx_dup_23505_outer_tx_remained_healthy : Bool
}

///|
priv struct IdempotentSkipTrace {
  initial_result : @eventing.AppendResult
  retry_result : @eventing.AppendResult
  hook_invocations : Int32
  committed_balance : Int64?
  stream_event_count : Int32
  conflict_was_concurrency : Bool
  notification_count : Int32
}

///|
priv struct JsonbParamsTrace {
  vip_updated_rows : Int64
  vip_balance_after_update : Int64?
  non_vip_balance_unchanged : Int64?
  any_key_match_ids : ReadOnlyArray[String]
  all_keys_match_ids : ReadOnlyArray[String]
}

///|
priv struct CatchUpAtomicTrace {
  after_commit_balance : Int64?
  after_commit_checkpoint : @eventing.GlobalPosition?
  batch2_failed_with_storage_error : Bool
  after_rollback_balance : Int64?
  after_rollback_checkpoint : @eventing.GlobalPosition?
}

///|
priv struct EscapedHandleTrace {
  inline_tx_all_ops_rejected : Bool
  with_tx_all_ops_rejected : Bool
  append_in_tx_inside_inline_rejected : Bool
  append_in_tx_inside_inline_rolled_back : Bool
  cancelled_tx_timed_out_promptly : Bool
  cancelled_tx_uncommitted_rolled_back : Bool
  cancelled_tx_handle_invalidated : Bool
  cancelled_tx_pool_in_use_zero : Bool
}

///|
priv struct PgInlineSuiteTraces {
  commit_visibility : CommitVisibilityTrace
  ordering : OrderingTrace
  rollback : RollbackTrace
  concurrent_races : ConcurrentRacesTrace
  idempotent_skip : IdempotentSkipTrace
  jsonb_params : JsonbParamsTrace
  catchup_atomic : CatchUpAtomicTrace
  escaped_handles : EscapedHandleTrace
}

///|
fn parse_notify_fields(
  payload : String,
) -> (String?, String?, Int64?, Int64?) raise {
  let parsed = @json.parse(payload)
  match parsed {
    Object(map) => {
      let sid = match map.get("stream_id") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let st = match map.get("stream_type") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let seq = match map.get("last_seq_id") {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      let cnt = match map.get("event_count") {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      (sid, st, seq, cnt)
    }
    _ => (None, None, None, None)
  }
}

///|
async fn setup_balance_tables(
  pool : @eventing_postgres.PgPool,
  schema : @eventing_postgres.PgSchemaName,
) -> Unit {
  let q = schema.quoted()
  ignore(
    pool.execute(
      @eventing_postgres.PgQuery::from_sql(
        "CREATE TABLE IF NOT EXISTS " +
        q +
        ".\"account_balances\" (stream_id TEXT PRIMARY KEY, balance BIGINT NOT NULL, metadata JSONB NOT NULL DEFAULT '{}'::jsonb)",
      ),
    ),
  )
  ignore(
    pool.execute(
      @eventing_postgres.PgQuery::from_sql(
        "CREATE TABLE IF NOT EXISTS " +
        q +
        ".\"balance_audit\" (id BIGSERIAL PRIMARY KEY, stream_id TEXT NOT NULL, observed_balance BIGINT NOT NULL)",
      ),
    ),
  )
}

///|
/// Case 1: Single-transaction commit visibility + deferred pg_notify delivery.
async fn run_case_commit_visibility(
  pool : @eventing_postgres.PgPool,
  info : @pg_container.PostgresConnection,
) -> CommitVisibilityTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_1")
  let channel = @eventing_postgres.PgChannelName("acc_chan_commit")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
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
  setup_balance_tables(pool, schema)

  let listener = connect_listener(info, channel)
  defer (@async.protect_from_cancel(() => listener.close()) catch { _ => () })

  let balances_table = schema.quoted() + ".\"account_balances\""
  let balance_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("account-balances"),
    apply=(tx, events) => {
      for event in events {
        let amount = payload_amount(event.data())
        ignore(
          tx.execute_sql(
            @eventing_postgres.RawSql(
              "INSERT INTO " +
              balances_table +
              " (stream_id, balance) VALUES ($1, $2) ON CONFLICT (stream_id) DO UPDATE SET balance = " +
              balances_table +
              ".balance + EXCLUDED.balance",
            ),
            [
              @eventing_postgres.PgParam::Text(event.stream_id().as_string()),
              @eventing_postgres.PgParam::Int64(amount),
            ],
          ),
        )
      }
    },
  )
  let store = base_store.with_inline_projection(balance_hook)
  let stream_id = @eventing.StreamId("account-42")
  let append_res = store_append(
    store,
    stream_id,
    @eventing.ExpectedVersion::NoStream,
    [
      make_amount_event("c1-e1", "account.opened.v1", 500),
      make_amount_event("c1-e2", "account.deposited.v1", 250),
    ],
    Some(@eventing.StreamType("account")),
  )
  let ver = store_stream_version(store, stream_id)
  let rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("account-42")),
  )
  let committed_balance = if rows.is_empty() {
    None
  } else {
    Some(rows[0].int64(0))
  }
  let notif = poll_notification_opt(listener, 2_000)
  let (notif_ch, notif_sid, notif_st, notif_seq, notif_cnt) = match notif {
    Some((ch, payload)) => {
      let (sid, st, seq, cnt) = parse_notify_fields(payload)
      (Some(ch), sid, st, seq, cnt)
    }
    None => (None, None, None, None, None)
  }
  CommitVisibilityTrace::{
    stream_id: "account-42",
    stream_version: ver,
    committed_balance,
    notification_channel: notif_ch,
    notification_stream_id: notif_sid,
    notification_stream_type: notif_st,
    notification_event_count: notif_cnt,
    notification_last_seq_id: notif_seq,
    expected_last_seq_id: append_res
    .last_global_position()
    .map(p => p.to_int64()),
  }
}

///|
/// Case 2: Deterministic multi-projection ordering inside one transaction.
async fn run_case_ordering(pool : @eventing_postgres.PgPool) -> OrderingTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_2")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_010_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let base_store = @eventing_postgres.PgEventStore::open(pool~, config~)
  setup_balance_tables(pool, schema)

  let balances_table = schema.quoted() + ".\"account_balances\""
  let audit_table = schema.quoted() + ".\"balance_audit\""
  let order : Array[String] = []
  let a_vers : Array[Int64] = []
  let b_vers : Array[Int64] = []
  let a_pos : Array[Int64] = []
  let b_pos : Array[Int64] = []
  let b_observed : Ref[Int64?] = { val: None, }

  let proj_a = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("proj-a"),
    apply=(tx, events) => {
      order.push("proj-a")
      for event in events {
        a_vers.push(event.stream_version().to_int64())
        a_pos.push(event.global_position().to_int64())
        let amount = payload_amount(event.data())
        ignore(
          tx.execute(
            @eventing_postgres.PgQuery::from_sql(
              "INSERT INTO " + balances_table + " (stream_id, balance) VALUES (",
            )
            .param(
              @eventing_postgres.PgParam::Text(event.stream_id().as_string()),
            )
            .sql(", ")
            .param(@eventing_postgres.PgParam::Int64(amount))
            .sql(
              ") ON CONFLICT (stream_id) DO UPDATE SET balance = " +
              balances_table +
              ".balance + EXCLUDED.balance",
            ),
          ),
        )
      }
    },
  )
  let proj_b = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("proj-b"),
    apply=(tx, events) => {
      order.push("proj-b")
      for event in events {
        b_vers.push(event.stream_version().to_int64())
        b_pos.push(event.global_position().to_int64())
      }
      if !events.is_empty() {
        let sid = events[0].stream_id().as_string()
        let row = tx
          .query_one(
            @eventing_postgres.PgQuery::from_sql(
              "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
            ).param(@eventing_postgres.PgParam::Text(sid)),
          )
          .unwrap()
        let seen = row.int64(0) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        }
        b_observed.val = Some(seen)
        ignore(
          tx.execute_sql(
            @eventing_postgres.RawSql(
              "INSERT INTO " +
              audit_table +
              " (stream_id, observed_balance) VALUES ($1, $2)",
            ),
            [
              @eventing_postgres.PgParam::Text(sid),
              @eventing_postgres.PgParam::Int64(seen),
            ],
          ),
        )
      }
    },
  )
  let store = base_store
    .with_inline_projection(proj_a)
    .with_inline_projection(proj_b)
  ignore(
    store_append(
      store,
      @eventing.StreamId("account-order"),
      @eventing.ExpectedVersion::NoStream,
      [
        make_amount_event("c2-e1", "account.opened.v1", 200),
        make_amount_event("c2-e2", "account.deposited.v1", 400),
      ],
      Some(@eventing.StreamType("account")),
    ),
  )
  let audit_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT observed_balance FROM " + audit_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("account-order")),
  )
  let audit_balance = if audit_rows.is_empty() {
    None
  } else {
    Some(audit_rows[0].int64(0))
  }
  OrderingTrace::{
    execution_order: ReadOnlyArray::from_array(order),
    proj_a_versions: ReadOnlyArray::from_array(a_vers),
    proj_b_versions: ReadOnlyArray::from_array(b_vers),
    proj_a_positions: ReadOnlyArray::from_array(a_pos),
    proj_b_positions: ReadOnlyArray::from_array(b_pos),
    proj_b_observed_balance: b_observed.val,
    audit_balance,
  }
}

///|
/// Case 3: Failing second inline projection rolls back events, earlier writes, and deferred notify.
async fn run_case_rollback(
  pool : @eventing_postgres.PgPool,
  info : @pg_container.PostgresConnection,
) -> RollbackTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_3")
  let channel = @eventing_postgres.PgChannelName("acc_chan_rollback")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_020_000L),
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
  setup_balance_tables(pool, schema)

  let listener = connect_listener(info, channel)
  defer (@async.protect_from_cancel(() => listener.close()) catch { _ => () })

  let balances_table = schema.quoted() + ".\"account_balances\""
  let proj_a = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("proj-write"),
    apply=(tx, events) => {
      for event in events {
        ignore(
          tx.execute_sql(
            @eventing_postgres.RawSql(
              "INSERT INTO " +
              balances_table +
              " (stream_id, balance) VALUES ($1, $2)",
            ),
            [
              @eventing_postgres.PgParam::Text(event.stream_id().as_string()),
              @eventing_postgres.PgParam::Int64(payload_amount(event.data())),
            ],
          ),
        )
      }
    },
  )
  let proj_b = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("proj-fail"),
    apply=(_tx, _events) => {
      raise @eventing.EventStoreError::StorageError(
        reason="inline projection B forced rollback",
      )
    },
  )
  let store = base_store
    .with_inline_projection(proj_a)
    .with_inline_projection(proj_b)
  let stream_id = @eventing.StreamId("account-rollback")
  let error_was_storage = try {
    ignore(
      store_append(
        store,
        stream_id,
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("c3-e1", "account.opened.v1", 900)],
        Some(@eventing.StreamType("account")),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let ver = store_stream_version(store, stream_id)
  let evts = store_read_stream(store, stream_id, @eventing.ReadStreamOptions())
  let bal_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("account-rollback")),
  )
  let notif = poll_notification_opt(listener, 250)
  RollbackTrace::{
    error_was_storage,
    stream_version: ver,
    stream_event_count: evts.length(),
    balance_row_absent: bal_rows.is_empty(),
    notification_received: notif is Some(_),
  }
}

///|
/// Case 4: Concurrent NoStream and Any races with inline projections and inside with_transaction,
/// plus real SQLSTATE 23505 savepoint recovery inside with_transaction without SQLSTATE 25P02.
async fn run_case_concurrent_races(
  pool : @eventing_postgres.PgPool,
) -> ConcurrentRacesTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_4")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_030_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let base_store = @eventing_postgres.PgEventStore::open(pool~, config~)
  setup_balance_tables(pool, schema)

  let balances_table = schema.quoted() + ".\"account_balances\""
  let nostream_hook_runs : Ref[Int32] = { val: 0, }
  let balance_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("race-balances"),
    apply=(tx, events) => {
      if !events.is_empty() &&
        events[0].stream_id().as_string() == "race-inline-nostream" {
        nostream_hook_runs.val += 1
      }
      for event in events {
        let amount = payload_amount(event.data())
        ignore(
          tx.execute_sql(
            @eventing_postgres.RawSql(
              "INSERT INTO " +
              balances_table +
              " (stream_id, balance) VALUES ($1, $2) ON CONFLICT (stream_id) DO UPDATE SET balance = " +
              balances_table +
              ".balance + EXCLUDED.balance",
            ),
            [
              @eventing_postgres.PgParam::Text(event.stream_id().as_string()),
              @eventing_postgres.PgParam::Int64(amount),
            ],
          ),
        )
      }
    },
  )
  let inline_store = base_store.with_inline_projection(balance_hook)

  // 4a. Concurrent NoStream race with inline projections enabled (4 racing writers).
  let inline_ns_ok : Ref[Int32] = { val: 0, }
  let inline_ns_conflict : Ref[Int32] = { val: 0, }
  let inline_ns_25p02 : Ref[Int32] = { val: 0, }
  let inline_ns_other : Ref[Int32] = { val: 0, }
  let ns_stream = @eventing.StreamId("race-inline-nostream")
  @async.with_task_group(group => {
    for w in 1..<=4 {
      group.spawn_bg(() => {
        try {
          ignore(
            store_append(
              inline_store,
              ns_stream,
              @eventing.ExpectedVersion::NoStream,
              [make_amount_event("c4-ns-\{w}", "account.opened.v1", 100)],
              Some(@eventing.StreamType("account")),
            ),
          )
          inline_ns_ok.val += 1
        } catch {
          @eventing.EventStoreError::ConcurrencyConflict(_) =>
            inline_ns_conflict.val += 1
          err =>
            if is_aborted_tx_error_text(err) {
              inline_ns_25p02.val += 1
            } else {
              inline_ns_other.val += 1
            }
        }
      })
    }
  })
  let inline_ns_ver = store_stream_version(inline_store, ns_stream)

  // 4b. Concurrent Any race with inline projections enabled (2 writers: 100 + 250 = 350).
  let inline_any_ok : Ref[Int32] = { val: 0, }
  let inline_any_conflict : Ref[Int32] = { val: 0, }
  let inline_any_25p02 : Ref[Int32] = { val: 0, }
  let inline_any_other : Ref[Int32] = { val: 0, }
  let any_stream = @eventing.StreamId("race-inline-any")
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      try {
        ignore(
          store_append(
            inline_store,
            any_stream,
            @eventing.ExpectedVersion::Any,
            [
              make_amount_event("c4-any-a1", "account.opened.v1", 50),
              make_amount_event("c4-any-a2", "account.deposited.v1", 50),
            ],
            Some(@eventing.StreamType("account")),
          ),
        )
        inline_any_ok.val += 1
      } catch {
        @eventing.EventStoreError::ConcurrencyConflict(_) =>
          inline_any_conflict.val += 1
        err =>
          if is_aborted_tx_error_text(err) {
            inline_any_25p02.val += 1
          } else {
            inline_any_other.val += 1
          }
      }
    })
    group.spawn_bg(() => {
      try {
        ignore(
          store_append(
            inline_store,
            any_stream,
            @eventing.ExpectedVersion::Any,
            [make_amount_event("c4-any-b1", "account.deposited.v1", 250)],
            Some(@eventing.StreamType("account")),
          ),
        )
        inline_any_ok.val += 1
      } catch {
        @eventing.EventStoreError::ConcurrencyConflict(_) =>
          inline_any_conflict.val += 1
        err =>
          if is_aborted_tx_error_text(err) {
            inline_any_25p02.val += 1
          } else {
            inline_any_other.val += 1
          }
      }
    })
  })
  let any_events = store_read_stream(
    inline_store,
    any_stream,
    @eventing.ReadStreamOptions(),
  )
  let any_vers : Array[Int64] = []
  for ev in any_events {
    any_vers.push(ev.stream_version().to_int64())
  }
  let any_bal_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("race-inline-any")),
  )
  let inline_any_balance = if any_bal_rows.is_empty() {
    None
  } else {
    Some(any_bal_rows[0].int64(0))
  }

  // 4c. Concurrent NoStream race inside store.with_transaction + tx.append_in_tx.
  let tx_ns_ok : Ref[Int32] = { val: 0, }
  let tx_ns_conflict : Ref[Int32] = { val: 0, }
  let tx_ns_25p02 : Ref[Int32] = { val: 0, }
  let tx_ns_other : Ref[Int32] = { val: 0, }
  let tx_ns_outer_healthy : Ref[Bool] = { val: false, }
  let tx_ns_stream = @eventing.StreamId("race-tx-nostream")
  let account_st = @eventing.StreamType("account")
  @async.with_task_group(group => {
    for w in 1..<=4 {
      let evt = make_amount_event("c4-txns-\{w}", "account.opened.v1", 100)
      group.spawn_bg(() => {
        inline_store.with_transaction(tx => {
          try {
            ignore(
              tx.append_in_tx(
                tx_ns_stream,
                @eventing.ExpectedVersion::NoStream,
                [evt],
                stream_type=Some(account_st),
              ),
            )
            tx_ns_ok.val += 1
          } catch {
            @eventing.EventStoreError::ConcurrencyConflict(_) => {
              // Verify the caller's outer transaction is STILL healthy (zero SQLSTATE 25P02).
              let probe = tx.query_one_sql(
                @eventing_postgres.RawSql("SELECT 1"),
                [],
              )
              if probe is Some(_) {
                tx_ns_outer_healthy.val = true
              }
              tx_ns_conflict.val += 1
            }
            err => raise err
          }
        }) catch {
          err =>
            if is_aborted_tx_error_text(err) {
              tx_ns_25p02.val += 1
            } else {
              tx_ns_other.val += 1
            }
        }
      })
    }
  })

  // 4d. Concurrent Any race inside store.with_transaction + tx.append_in_tx.
  let tx_any_ok : Ref[Int32] = { val: 0, }
  let tx_any_conflict : Ref[Int32] = { val: 0, }
  let tx_any_25p02 : Ref[Int32] = { val: 0, }
  let tx_any_other : Ref[Int32] = { val: 0, }
  let tx_any_stream = @eventing.StreamId("race-tx-any")
  @async.with_task_group(group => {
    for w in 1..<=3 {
      let evt = make_amount_event("c4-txany-\{w}", "account.deposited.v1", 75)
      group.spawn_bg(() => {
        inline_store.with_transaction(tx => {
          ignore(
            tx.append_in_tx(
              tx_any_stream,
              @eventing.ExpectedVersion::Any,
              [evt],
              stream_type=Some(account_st),
            ),
          )
          tx_any_ok.val += 1
        }) catch {
          @eventing.EventStoreError::ConcurrencyConflict(_) =>
            tx_any_conflict.val += 1
          err =>
            if is_aborted_tx_error_text(err) {
              tx_any_25p02.val += 1
            } else {
              tx_any_other.val += 1
            }
        }
      })
    }
  })
  let tx_any_events = store_read_stream(
    inline_store,
    tx_any_stream,
    @eventing.ReadStreamOptions(),
  )
  let tx_any_vers : Array[Int64] = []
  for ev in tx_any_events {
    tx_any_vers.push(ev.stream_version().to_int64())
  }

  // 4e. Real SQLSTATE 23505 (concurrent cross-stream duplicate EventId) inside with_transaction:
  // Writer 1 holds an open transaction after inserting dup-evt-23505 on stream A, then waits
  // deterministically on pg_stat_activity until Writer 2 is actively blocked on PostgreSQL's
  // transactionid Lock for uq_eventing_events_event_id before committing. PostgreSQL wakes
  // Writer 2 with a real SQLSTATE 23505; SAVEPOINT recovery clears the aborted subtransaction
  // so Writer 2 maps it to DuplicateEventId and continues querying on the SAME outer PgTx
  // without SQLSTATE 25P02.
  let dup_mapped : Ref[Bool] = { val: false, }
  let dup_outer_healthy : Ref[Bool] = { val: false, }
  let writer1_inserted : Ref[Bool] = { val: false, }
  let writer2_entered : Ref[Bool] = { val: false, }
  let shared_eid_str = "c4-cross-stream-dup-23505"
  let shared_eid = @eventing.EventId(shared_eid_str)
  let stream_dup_a = @eventing.StreamId("race-dup-a")
  let stream_dup_b = @eventing.StreamId("race-dup-b")
  let dup_evt_a = make_amount_event(shared_eid_str, "account.opened.v1", 10)
  let dup_evt_b = make_amount_event(shared_eid_str, "account.opened.v1", 20)
  let lock_probe_query = @eventing_postgres.PgQuery::from_sql(
    "SELECT count(*)::integer FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid() AND wait_event_type = 'Lock' AND wait_event = 'transactionid'",
  )
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      base_store.with_transaction(tx => {
        ignore(
          tx.append_in_tx(stream_dup_a, @eventing.ExpectedVersion::NoStream, [
            dup_evt_a,
          ]),
        )
        writer1_inserted.val = true
        let mut waited = 0
        while !writer2_entered.val {
          if waited >= 1_000 {
            raise @eventing.EventStoreError::StorageError(
              reason="timed out waiting for writer 2 to enter transaction",
            )
          }
          @async.sleep(5)
          waited += 1
        }
        // Deterministically wait until PostgreSQL reports Writer 2 blocked on transactionid Lock.
        let mut lock_waited = 0
        let mut blocked = false
        while !blocked {
          if lock_waited >= 1_000 {
            raise @eventing.EventStoreError::StorageError(
              reason="timed out waiting for writer 2 to block on uq_eventing_events_event_id",
            )
          }
          let rows = pool.query(lock_probe_query)
          if !rows.is_empty() {
            let count = rows[0].int(0) catch {
              err =>
                raise @eventing.EventStoreError::StorageError(
                  reason=err.to_string(),
                )
            }
            if count >= 1 {
              blocked = true
              break
            }
          }
          @async.sleep(5)
          lock_waited += 1
        }
      })
    })
    group.spawn_bg(() => {
      let mut waited = 0
      while !writer1_inserted.val {
        if waited >= 1_000 {
          fail("timed out waiting for writer 1 to insert uncommitted event")
        }
        @async.sleep(5)
        waited += 1
      }
      base_store.with_transaction(tx => {
        writer2_entered.val = true
        ignore(
          tx.append_in_tx(stream_dup_b, @eventing.ExpectedVersion::NoStream, [
            dup_evt_b,
          ]),
        ) catch {
          @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) => {
            dup_mapped.val = stream_id == stream_dup_b && event_id == shared_eid
            let check_row = tx.query_one_sql(
              @eventing_postgres.RawSql("SELECT 42::integer"),
              [],
            )
            dup_outer_healthy.val = match check_row {
              Some(row) =>
                (row.int(0) catch {
                  err =>
                    raise @eventing.EventStoreError::StorageError(
                      reason=err.to_string(),
                    )
                }) ==
                42
              None => false
            }
          }
          err => raise err
        }
      })
    })
  })

  ConcurrentRacesTrace::{
    inline_nostream_ok: inline_ns_ok.val,
    inline_nostream_conflict: inline_ns_conflict.val,
    inline_nostream_25p02: inline_ns_25p02.val,
    inline_nostream_other_err: inline_ns_other.val,
    inline_nostream_final_version: inline_ns_ver,
    inline_nostream_hook_runs: nostream_hook_runs.val,
    inline_any_ok: inline_any_ok.val,
    inline_any_conflict: inline_any_conflict.val,
    inline_any_25p02: inline_any_25p02.val,
    inline_any_other_err: inline_any_other.val,
    inline_any_versions: ReadOnlyArray::from_array(any_vers),
    inline_any_balance,
    tx_nostream_ok: tx_ns_ok.val,
    tx_nostream_conflict: tx_ns_conflict.val,
    tx_nostream_25p02: tx_ns_25p02.val,
    tx_nostream_other_err: tx_ns_other.val,
    tx_nostream_outer_query_ok_after_conflict: tx_ns_outer_healthy.val,
    tx_any_ok: tx_any_ok.val,
    tx_any_conflict: tx_any_conflict.val,
    tx_any_25p02: tx_any_25p02.val,
    tx_any_other_err: tx_any_other.val,
    tx_any_versions: ReadOnlyArray::from_array(tx_any_vers),
    tx_dup_23505_mapped_to_duplicate_event_id: dup_mapped.val,
    tx_dup_23505_outer_tx_remained_healthy: dup_outer_healthy.val,
  }
}

///|
/// Case 5: Skip inline projections and notifications on idempotent retry, empty batch, and conflict.
async fn run_case_idempotent_skip(
  pool : @eventing_postgres.PgPool,
  info : @pg_container.PostgresConnection,
) -> IdempotentSkipTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_5")
  let channel = @eventing_postgres.PgChannelName("acc_chan_idem")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_040_000L),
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
  setup_balance_tables(pool, schema)

  let listener = connect_listener(info, channel)
  defer (@async.protect_from_cancel(() => listener.close()) catch { _ => () })

  let balances_table = schema.quoted() + ".\"account_balances\""
  let invocations : Ref[Int32] = { val: 0, }
  let counted_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("counted-balances"),
    apply=(tx, events) => {
      invocations.val += 1
      for event in events {
        let amount = payload_amount(event.data())
        ignore(
          tx.execute_sql(
            @eventing_postgres.RawSql(
              "INSERT INTO " +
              balances_table +
              " (stream_id, balance) VALUES ($1, $2) ON CONFLICT (stream_id) DO UPDATE SET balance = " +
              balances_table +
              ".balance + EXCLUDED.balance",
            ),
            [
              @eventing_postgres.PgParam::Text(event.stream_id().as_string()),
              @eventing_postgres.PgParam::Int64(amount),
            ],
          ),
        )
      }
    },
  )
  let store = base_store.with_inline_projection(counted_hook)
  let stream_id = @eventing.StreamId("account-idem")
  let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    make_amount_event("c5-idem-1", "account.opened.v1", 200),
    make_amount_event("c5-idem-2", "account.deposited.v1", 300),
  ]

  // 1. Initial append: invokes hook once and emits 1 notification.
  let initial_result = store_append(
    store,
    stream_id,
    @eventing.ExpectedVersion::NoStream,
    batch,
    Some(@eventing.StreamType("account")),
  )

  // 2. Idempotent retry after advancing clock: returns identical AppendResult, skips hook & notify.
  clock.advance(5_000L)
  let retry_result = store_append(
    store,
    stream_id,
    @eventing.ExpectedVersion::NoStream,
    batch,
    Some(@eventing.StreamType("account")),
  )

  // 3. Empty batch at matching Exact(2): succeeds, skips hook & notify.
  ignore(
    store_append(
      store,
      stream_id,
      @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
      [],
      None,
    ),
  )

  // 4. Conflicting NoStream append with distinct EventId: fails, skips hook & notify.
  let conflict_was_concurrency = try {
    ignore(
      store_append(
        store,
        stream_id,
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("c5-conflict-1", "account.opened.v1", 999)],
        None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::ConcurrencyConflict(_) => true
    _ => false
  }

  let mut notif_count = 0
  if poll_notification_opt(listener, 1_000) is Some(_) {
    notif_count += 1
  }
  if poll_notification_opt(listener, 250) is Some(_) {
    notif_count += 1
  }
  let rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("account-idem")),
  )
  let committed_balance = if rows.is_empty() {
    None
  } else {
    Some(rows[0].int64(0))
  }
  let events = store_read_stream(
    store,
    stream_id,
    @eventing.ReadStreamOptions(),
  )
  IdempotentSkipTrace::{
    initial_result,
    retry_result,
    hook_invocations: invocations.val,
    committed_balance,
    stream_event_count: events.length(),
    conflict_was_concurrency,
    notification_count: notif_count,
  }
}

///|
/// Case 6: Mixed $1/$2 bind parameters with JSONB ?, ?|, ?& operators executed through PgTx.
async fn run_case_jsonb_params(
  pool : @eventing_postgres.PgPool,
) -> JsonbParamsTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_6")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_050_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let base_store = @eventing_postgres.PgEventStore::open(pool~, config~)
  setup_balance_tables(pool, schema)

  let balances_table = schema.quoted() + ".\"account_balances\""
  // Seed two accounts with distinct JSONB metadata keys.
  ignore(
    pool.execute(
      @eventing_postgres.PgQuery::from_sql(
        "INSERT INTO " +
        balances_table +
        " (stream_id, balance, metadata) VALUES ('acc-vip', 100, '{\"vip\":true,\"tier\":\"gold\"}'::jsonb), ('acc-std', 100, '{\"tier\":\"silver\"}'::jsonb)",
      ),
    ),
  )

  let updated_rows_ref : Ref[Int64] = { val: -1L, }
  let any_matches : Array[String] = []
  let all_matches : Array[String] = []
  let prepared_any_stmt = @eventing_postgres.RawSql(
    "SELECT stream_id FROM " +
    balances_table +
    " WHERE metadata ?| $1::text[] ORDER BY stream_id ASC",
  ).prepare()
  let jsonb_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("jsonb-operator-hook"),
    apply=(tx, events) => {
      let bonus = payload_amount(events[0].data())
      // Exact spec scenario: UPDATE ... SET balance = $1 WHERE metadata ? $2 via RawSql
      let res = tx.execute_sql(
        @eventing_postgres.RawSql(
          "UPDATE " + balances_table + " SET balance = $1 WHERE metadata ? $2",
        ),
        [
          @eventing_postgres.PgParam::Int64(100L + bonus),
          @eventing_postgres.PgParam::Text("vip"),
        ],
      )
      updated_rows_ref.val = res.rows_affected
      // Query with ?| via pre-prepared PgSql (verifying no double-escaping across RawSql -> PgSql)
      let rows_any = tx.query_prepared(prepared_any_stmt, [
        @eventing_postgres.PgParam::Array([
          @eventing_postgres.PgParam::Text("vip"),
          @eventing_postgres.PgParam::Text("tier"),
        ]),
      ])
      for r in rows_any {
        let sid = r.text(0) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        }
        any_matches.push(sid)
      }
      // Query with ?& via composable PgQuery
      let rows_all = tx.query(
        @eventing_postgres.PgQuery::from_sql(
          "SELECT stream_id FROM " + balances_table + " WHERE metadata ?& ",
        )
        .param(
          @eventing_postgres.PgParam::Array([
            @eventing_postgres.PgParam::Text("vip"),
            @eventing_postgres.PgParam::Text("tier"),
          ]),
        )
        .sql("::text[] ORDER BY stream_id ASC"),
      )
      for r in rows_all {
        let sid = r.text(0) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(
              reason=err.to_string(),
            )
        }
        all_matches.push(sid)
      }
    },
  )
  let store = base_store.with_inline_projection(jsonb_hook)
  ignore(
    store_append(
      store,
      @eventing.StreamId("acc-vip"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("c6-e1", "account.bonus.v1", 250)],
      Some(@eventing.StreamType("account")),
    ),
  )
  let vip_row = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("acc-vip")),
  )
  let std_row = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("acc-std")),
  )
  JsonbParamsTrace::{
    vip_updated_rows: updated_rows_ref.val,
    vip_balance_after_update: if vip_row.is_empty() {
      None
    } else {
      Some(vip_row[0].int64(0))
    },
    non_vip_balance_unchanged: if std_row.is_empty() {
      None
    } else {
      Some(std_row[0].int64(0))
    },
    any_key_match_ids: ReadOnlyArray::from_array(any_matches),
    all_keys_match_ids: ReadOnlyArray::from_array(all_matches),
  }
}

///|
/// Case 7: Durable catch-up handler commits and rolls back read-model + checkpoint atomically via PgTx.
async fn run_case_catchup_atomic(
  pool : @eventing_postgres.PgPool,
) -> CatchUpAtomicTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_7")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_060_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let checkpoints = @eventing_postgres.PgCheckpointStore(pool~, config~)
  setup_balance_tables(pool, schema)

  let balances_table = schema.quoted() + ".\"account_balances\""
  let proj = @eventing.ProjectionName("durable-catchup-balances")
  let pos_10 = @eventing.GlobalPosition(10L)
  let pos_25 = @eventing.GlobalPosition(25L)

  // Batch 1 commits read-model row + checkpoint atomically.
  store.with_transaction(tx => {
    ignore(
      tx.execute_sql(
        @eventing_postgres.RawSql(
          "INSERT INTO " +
          balances_table +
          " (stream_id, balance) VALUES ($1, $2)",
        ),
        [
          @eventing_postgres.PgParam::Text("catchup-acc"),
          @eventing_postgres.PgParam::Int64(400L),
        ],
      ),
    )
    tx.save_checkpoint(proj, pos_10)
    // Verify load_checkpoint sees the uncommitted checkpoint inside the same tx.
    let in_tx_cp = tx.load_checkpoint(proj)
    if in_tx_cp != Some(pos_10) {
      raise @eventing.EventStoreError::StorageError(
        reason="in-transaction load_checkpoint mismatch",
      )
    }
  })

  let rows_after_1 = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("catchup-acc")),
  )
  let after_commit_balance = if rows_after_1.is_empty() {
    None
  } else {
    Some(rows_after_1[0].int64(0))
  }
  let after_commit_checkpoint = cp_load(checkpoints, proj)

  // Batch 2 updates read model AND checkpoint, then raises an error -> both must roll back together.
  clock.advance(1_000L)
  let batch2_failed_with_storage_error = try {
    store.with_transaction(tx => {
      ignore(
        tx.execute_sql(
          @eventing_postgres.RawSql(
            "UPDATE " +
            balances_table +
            " SET balance = $1 WHERE stream_id = $2",
          ),
          [
            @eventing_postgres.PgParam::Int64(999L),
            @eventing_postgres.PgParam::Text("catchup-acc"),
          ],
        ),
      )
      tx.save_checkpoint(proj, pos_25)
      raise @eventing.EventStoreError::StorageError(
        reason="simulated catch-up failure before commit",
      )
    })
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }

  let rows_after_2 = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("catchup-acc")),
  )
  let after_rollback_balance = if rows_after_2.is_empty() {
    None
  } else {
    Some(rows_after_2[0].int64(0))
  }
  let after_rollback_checkpoint = cp_load(checkpoints, proj)

  CatchUpAtomicTrace::{
    after_commit_balance,
    after_commit_checkpoint,
    batch2_failed_with_storage_error,
    after_rollback_balance,
    after_rollback_checkpoint,
  }
}

///|
async fn all_escaped_pg_tx_ops_rejected(tx : @eventing_postgres.PgTx) -> Bool {
  let q = @eventing_postgres.PgQuery::from_sql("SELECT 1")
  let raw = @eventing_postgres.RawSql("SELECT 1")
  let prepared = raw.prepare()
  let proj = @eventing.ProjectionName("escaped-proj")
  let sid = @eventing.StreamId("escaped-stream")
  let exec_q = try {
    ignore(tx.execute(q))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_q = try {
    ignore(tx.query(q))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_one_q = try {
    ignore(tx.query_one(q))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let exec_sql = try {
    ignore(tx.execute_sql(raw, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_sql = try {
    ignore(tx.query_sql(raw, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_one_sql = try {
    ignore(tx.query_one_sql(raw, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let exec_prep = try {
    ignore(tx.execute_prepared(prepared, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_prep = try {
    ignore(tx.query_prepared(prepared, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let query_one_prep = try {
    ignore(tx.query_one_prepared(prepared, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let save_cp = try {
    tx.save_checkpoint(proj, @eventing.GlobalPosition::first())
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let load_cp = try {
    ignore(tx.load_checkpoint(proj))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let app_tx = try {
    ignore(tx.append_in_tx(sid, @eventing.ExpectedVersion::NoStream, []))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  exec_q &&
  query_q &&
  query_one_q &&
  exec_sql &&
  query_sql &&
  query_one_sql &&
  exec_prep &&
  query_prep &&
  query_one_prep &&
  save_cp &&
  load_cp &&
  app_tx
}

///|
/// Case 8: Escaped PgTx handles are invalidated after apply, with_transaction, and mid-query
/// cancellation, and append_in_tx is rejected inside inline projection hooks.
async fn run_case_escaped_handles(
  pool : @eventing_postgres.PgPool,
) -> EscapedHandleTrace {
  let schema = @eventing_postgres.PgSchemaName("acc_case_8")
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_070_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(clock=clock.clock(), schema~)
  defer (@async.protect_from_cancel(() => drop_case_schema(pool, schema)) catch {
    _ => ()
  })
  let base_store = @eventing_postgres.PgEventStore::open(pool~, config~)
  setup_balance_tables(pool, schema)

  let escaped_inline_tx : Ref[@eventing_postgres.PgTx?] = { val: None, }
  let capture_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("capture-tx"),
    apply=(tx, _events) => escaped_inline_tx.val = Some(tx),
  )
  let store = base_store.with_inline_projection(capture_hook)
  ignore(
    store_append(
      store,
      @eventing.StreamId("acc-escape-1"),
      @eventing.ExpectedVersion::NoStream,
      [make_amount_event("c8-e1", "account.opened.v1", 100)],
      None,
    ),
  )
  let inline_tx_all_ops_rejected = all_escaped_pg_tx_ops_rejected(
    escaped_inline_tx.val.unwrap(),
  )

  let escaped_with_tx : Ref[@eventing_postgres.PgTx?] = { val: None, }
  base_store.with_transaction(tx => {
    ignore(tx.query_one_sql(@eventing_postgres.RawSql("SELECT 1"), []))
    escaped_with_tx.val = Some(tx)
  })
  let with_tx_all_ops_rejected = all_escaped_pg_tx_ops_rejected(
    escaped_with_tx.val.unwrap(),
  )

  // Calling append_in_tx inside an inline projection hook must raise StorageError and roll back.
  let nested_stream = @eventing.StreamId("nested-stream")
  let nested_event = make_amount_event("c8-nested", "account.opened.v1", 50)
  let reentrant_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("reentrant-append"),
    apply=(tx, _events) => {
      ignore(
        tx.append_in_tx(nested_stream, @eventing.ExpectedVersion::NoStream, [
          nested_event,
        ]),
      )
    },
  )
  let reentrant_store = base_store.with_inline_projection(reentrant_hook)
  let reentrant_stream = @eventing.StreamId("acc-reentrant")
  let append_in_tx_inside_inline_rejected = try {
    ignore(
      store_append(
        reentrant_store,
        reentrant_stream,
        @eventing.ExpectedVersion::NoStream,
        [make_amount_event("c8-outer", "account.opened.v1", 100)],
        None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  let rolled_back_ver = store_stream_version(reentrant_store, reentrant_stream)

  // Cancelling a slow with_transaction mid-query must NOT hang on ROLLBACK over the interrupted
  // socket: it must return promptly, roll back uncommitted writes via disconnect, invalidate PgTx,
  // and release the pooled connection permit cleanly (in_use_count == 0).
  let balances_table = schema.quoted() + ".\"account_balances\""
  let escaped_cancelled_tx : Ref[@eventing_postgres.PgTx?] = { val: None, }
  let cancel_result = @async.with_timeout_opt(200, () => {
    base_store.with_transaction(tx => {
      escaped_cancelled_tx.val = Some(tx)
      ignore(
        tx.execute_sql(
          @eventing_postgres.RawSql(
            "INSERT INTO " +
            balances_table +
            " (stream_id, balance) VALUES ($1, $2)",
          ),
          [
            @eventing_postgres.PgParam::Text("cancelled-acc"),
            @eventing_postgres.PgParam::Int64(777L),
          ],
        ),
      )
      ignore(tx.query_sql(@eventing_postgres.RawSql("SELECT pg_sleep(5)"), []))
    })
  })
  let cancelled_tx_timed_out_promptly = cancel_result is None
  let cancelled_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT balance FROM " + balances_table + " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text("cancelled-acc")),
  )
  let cancelled_tx_uncommitted_rolled_back = cancelled_rows.is_empty()
  let cancelled_tx_handle_invalidated = match escaped_cancelled_tx.val {
    Some(tx) => all_escaped_pg_tx_ops_rejected(tx)
    None => false
  }
  let cancelled_tx_pool_in_use_zero = pool.in_use_count() == 0

  EscapedHandleTrace::{
    inline_tx_all_ops_rejected,
    with_tx_all_ops_rejected,
    append_in_tx_inside_inline_rejected,
    append_in_tx_inside_inline_rolled_back: rolled_back_ver is None,
    cancelled_tx_timed_out_promptly,
    cancelled_tx_uncommitted_rolled_back,
    cancelled_tx_handle_invalidated,
    cancelled_tx_pool_in_use_zero,
  }
}

///|
priv struct PgInlineWorld {
  traces : PgInlineSuiteTraces
  mut active_case : String
}

///|
impl @moonspec.World for PgInlineWorld with fn configure(self, setup) {
  // Scenario 1
  setup.given0(
    "a PostgreSQL test case with inline projection tables and notification listener",
    () => self.active_case = "commit_visibility",
  )
  setup.when1(
    "I append a deposit batch to stream {string} with an inline balance projection",
    fn(stream : String) raise {
      @expect.expect(self.traces.commit_visibility.stream_id).to_equal(stream)
    },
  )
  setup.then3("stream {string} has version {int} and committed balance {int}", fn(
    stream : String,
    ver : Int32,
    bal : Int32,
  ) raise {
    let t = self.traces.commit_visibility
    @expect.expect_all(s => {
      s.expect(t.stream_id).to_equal(stream)
      s
      .expect(t.stream_version)
      .to_equal(Some(@eventing.StreamVersion(ver.to_int64())))
      s.expect(t.committed_balance).to_equal(Some(bal.to_int64()))
    })
  })
  setup.then2(
    "the deferred PostgreSQL notification was delivered with stream {string} and event count {int}",
    fn(stream : String, count : Int32) raise {
      let t = self.traces.commit_visibility
      @expect.expect_all(s => {
        s.expect(t.notification_channel).to_equal(Some("acc_chan_commit"))
        s.expect(t.notification_stream_id).to_equal(Some(stream))
        s.expect(t.notification_stream_type).to_equal(Some("account"))
        s.expect(t.notification_event_count).to_equal(Some(count.to_int64()))
        s.expect(t.notification_last_seq_id).to_equal(t.expected_last_seq_id)
      })
    },
  )

  // Scenario 2
  setup.given0(
    "a PostgreSQL test case with ordered inline projections A and B",
    () => self.active_case = "ordering",
  )
  setup.when1("I append two opening and deposit events to stream {string}", fn(
    _stream : String,
  ) raise {
    @expect.expect(self.active_case).to_equal("ordering")
  })
  setup.then0(
    "projection A ran before projection B with exact StreamVersion and GlobalPosition values",
    () => {
      let t = self.traces.ordering
      @expect.expect_all(s => {
        s.expect(t.execution_order).to_equal(["proj-a", "proj-b"])
        s.expect(t.proj_a_versions).to_equal([1L, 2L])
        s.expect(t.proj_b_versions).to_equal([1L, 2L])
        s.expect(t.proj_a_positions).to_equal(t.proj_b_positions)
        s.expect(t.proj_a_positions.length()).to_equal(2)
        s.expect(t.proj_a_positions[0] < t.proj_a_positions[1]).to_be_true()
      })
    },
  )
  setup.then1(
    "projection B observed projection A's balance write of {int} inside the same transaction",
    fn(expected : Int32) raise {
      let t = self.traces.ordering
      @expect.expect_all(s => {
        s.expect(t.proj_b_observed_balance).to_equal(Some(expected.to_int64()))
        s.expect(t.audit_balance).to_equal(Some(expected.to_int64()))
      })
    },
  )

  // Scenario 3
  setup.given0(
    "a PostgreSQL test case where inline projection A writes and inline projection B fails",
    () => self.active_case = "rollback",
  )
  setup.when2(
    "I attempt to append an opening event of {int} to stream {string}",
    fn(_amount : Int32, _stream : String) raise {
      @expect.expect(self.active_case).to_equal("rollback")
    },
  )
  setup.then0("the failing inline append raised StorageError", () => {
    @expect.expect(self.traces.rollback.error_was_storage).to_be_true()
  })
  setup.then1(
    "stream {string} has no recorded events and no persisted balance row",
    fn(_stream : String) raise {
      let t = self.traces.rollback
      @expect.expect_all(s => {
        s.expect(t.stream_version).to_equal(None)
        s.expect(t.stream_event_count).to_equal(0)
        s.expect(t.balance_row_absent).to_be_true()
      })
    },
  )
  setup.then0(
    "no PostgreSQL notification was emitted for the rolled-back append",
    () => {
      @expect.expect(self.traces.rollback.notification_received).to_be_false()
    },
  )

  // Scenario 4
  setup.given0(
    "a PostgreSQL test case exercising concurrent NoStream and Any first-append races",
    () => self.active_case = "concurrent_races",
  )
  setup.when0(
    "concurrent writers race with inline projections enabled and inside with_transaction",
    () => @expect.expect(self.active_case).to_equal("concurrent_races"),
  )
  setup.then0(
    "the NoStream race with inline projections commits exactly one writer and returns ConcurrencyConflict without SQLSTATE 25P02",
    () => {
      let t = self.traces.concurrent_races
      @expect.expect_all(s => {
        s.expect(t.inline_nostream_ok).to_equal(1)
        s.expect(t.inline_nostream_conflict).to_equal(3)
        s.expect(t.inline_nostream_25p02).to_equal(0)
        s.expect(t.inline_nostream_other_err).to_equal(0)
        s
        .expect(t.inline_nostream_final_version)
        .to_equal(Some(@eventing.StreamVersion::first()))
        s.expect(t.inline_nostream_hook_runs).to_equal(1)
      })
    },
  )
  setup.then1(
    "the Any race with inline projections commits both batches consecutively with combined balance {int} and zero conflicts",
    fn(expected_balance : Int32) raise {
      let t = self.traces.concurrent_races
      @expect.expect_all(s => {
        s.expect(t.inline_any_ok).to_equal(2)
        s.expect(t.inline_any_conflict).to_equal(0)
        s.expect(t.inline_any_25p02).to_equal(0)
        s.expect(t.inline_any_other_err).to_equal(0)
        s.expect(t.inline_any_versions).to_equal([1L, 2L, 3L])
        s
        .expect(t.inline_any_balance)
        .to_equal(Some(expected_balance.to_int64()))
      })
    },
  )
  setup.then0(
    "the with_transaction NoStream and Any races plus caught duplicate EventId savepoint recovery keep outer transactions healthy without SQLSTATE 25P02",
    () => {
      let t = self.traces.concurrent_races
      @expect.expect_all(s => {
        s.expect(t.tx_nostream_ok).to_equal(1)
        s.expect(t.tx_nostream_conflict).to_equal(3)
        s.expect(t.tx_nostream_25p02).to_equal(0)
        s.expect(t.tx_nostream_other_err).to_equal(0)
        s.expect(t.tx_nostream_outer_query_ok_after_conflict).to_be_true()
        s.expect(t.tx_any_ok).to_equal(3)
        s.expect(t.tx_any_conflict).to_equal(0)
        s.expect(t.tx_any_25p02).to_equal(0)
        s.expect(t.tx_any_other_err).to_equal(0)
        s.expect(t.tx_any_versions).to_equal([1L, 2L, 3L])
        s.expect(t.tx_dup_23505_mapped_to_duplicate_event_id).to_be_true()
        s.expect(t.tx_dup_23505_outer_tx_remained_healthy).to_be_true()
      })
    },
  )

  // Scenario 5
  setup.given0(
    "a PostgreSQL test case with a counted inline projection and notification listener",
    () => self.active_case = "idempotent_skip",
  )
  setup.when0(
    "I append an initial batch, retry it idempotently, append an empty batch, and attempt a conflicting append",
    () => @expect.expect(self.active_case).to_equal("idempotent_skip"),
  )
  setup.then0(
    "the idempotent retry returned the identical AppendResult without invoking the hook again",
    () => {
      let t = self.traces.idempotent_skip
      @expect.expect_all(s => {
        s.expect(t.retry_result).to_equal(t.initial_result)
        s.expect(t.stream_event_count).to_equal(2)
        s.expect(t.conflict_was_concurrency).to_be_true()
      })
    },
  )
  setup.then2(
    "the inline projection invocation count is {int} with committed balance {int}",
    fn(expected_runs : Int32, expected_bal : Int32) raise {
      let t = self.traces.idempotent_skip
      @expect.expect_all(s => {
        s.expect(t.hook_invocations).to_equal(expected_runs)
        s.expect(t.committed_balance).to_equal(Some(expected_bal.to_int64()))
      })
    },
  )
  setup.then1(
    "only {int} PostgreSQL notification was emitted across all four calls",
    fn(expected_notifs : Int32) raise {
      @expect.expect(self.traces.idempotent_skip.notification_count).to_equal(
        expected_notifs,
      )
    },
  )

  // Scenario 6
  setup.given0(
    "a PostgreSQL test case with a JSONB metadata column on the read-model table",
    () => self.active_case = "jsonb_params",
  )
  setup.when0(
    "an inline projection updates and queries rows using mixed positional parameters and JSONB operators through PgTx",
    () => @expect.expect(self.active_case).to_equal("jsonb_params"),
  )
  setup.then0(
    "PostgreSQL bound positional parameters and evaluated JSONB existence operators without placeholder corruption",
    () => {
      let t = self.traces.jsonb_params
      @expect.expect_all(s => {
        s.expect(t.vip_updated_rows).to_equal(1L)
        s.expect(t.vip_balance_after_update).to_equal(Some(350L))
        s.expect(t.non_vip_balance_unchanged).to_equal(Some(100L))
        s.expect(t.any_key_match_ids).to_equal(["acc-std", "acc-vip"])
        s.expect(t.all_keys_match_ids).to_equal(["acc-vip"])
      })
    },
  )

  // Scenario 7
  setup.given0(
    "a PostgreSQL test case for transactional catch-up read-model and checkpoint writes",
    () => self.active_case = "catchup_atomic",
  )
  setup.when0(
    "a catch-up handler commits batch 1 and then rolls back batch 2 inside with_transaction",
    () => @expect.expect(self.active_case).to_equal("catchup_atomic"),
  )
  setup.then2(
    "the committed read-model balance is {int} and checkpoint is at GlobalPosition {int}",
    fn(bal : Int32, pos : Int32) raise {
      let t = self.traces.catchup_atomic
      @expect.expect_all(s => {
        s.expect(t.after_commit_balance).to_equal(Some(bal.to_int64()))
        s
        .expect(t.after_commit_checkpoint)
        .to_equal(Some(@eventing.GlobalPosition(pos.to_int64())))
      })
    },
  )
  setup.then0(
    "the rolled-back batch left both the read-model balance and checkpoint unchanged",
    () => {
      let t = self.traces.catchup_atomic
      @expect.expect_all(s => {
        s.expect(t.batch2_failed_with_storage_error).to_be_true()
        s.expect(t.after_rollback_balance).to_equal(t.after_commit_balance)
        s
        .expect(t.after_rollback_checkpoint)
        .to_equal(t.after_commit_checkpoint)
      })
    },
  )

  // Scenario 8
  setup.given0(
    "a PostgreSQL test case that captures PgTx handles from inline apply, with_transaction, and a cancelled transaction",
    () => self.active_case = "escaped_handles",
  )
  setup.when0(
    "the escaped PgTx handles are invoked after transaction completion and append_in_tx is attempted inside inline apply",
    () => @expect.expect(self.active_case).to_equal("escaped_handles"),
  )
  setup.then0("every operation on an escaped PgTx handle raises StorageError", () => {
    let t = self.traces.escaped_handles
    @expect.expect_all(s => {
      s.expect(t.inline_tx_all_ops_rejected).to_be_true()
      s.expect(t.with_tx_all_ops_rejected).to_be_true()
    })
  })
  setup.then0(
    "calling append_in_tx inside an inline projection hook raises StorageError and rolls back atomically",
    () => {
      let t = self.traces.escaped_handles
      @expect.expect_all(s => {
        s.expect(t.append_in_tx_inside_inline_rejected).to_be_true()
        s.expect(t.append_in_tx_inside_inline_rolled_back).to_be_true()
      })
    },
  )
  setup.then0(
    "cancelling a slow with_transaction rolls back uncommitted writes, invalidates its PgTx, and leaks zero pooled connections",
    () => {
      let t = self.traces.escaped_handles
      @expect.expect_all(s => {
        s.expect(t.cancelled_tx_timed_out_promptly).to_be_true()
        s.expect(t.cancelled_tx_uncommitted_rolled_back).to_be_true()
        s.expect(t.cancelled_tx_handle_invalidated).to_be_true()
        s.expect(t.cancelled_tx_pool_in_use_zero).to_be_true()
      })
    },
  )
}

///|
let postgres_inline_projections_feature : String =
  #|Feature: PostgreSQL transactional inline projection hooks and typed PgTx handle
  #|
  #|  Scenario: Single-transaction commit visibility for inline balance projection and deferred notification
  #|    Given a PostgreSQL test case with inline projection tables and notification listener
  #|    When I append a deposit batch to stream "account-42" with an inline balance projection
  #|    Then stream "account-42" has version 2 and committed balance 750
  #|    And the deferred PostgreSQL notification was delivered with stream "account-42" and event count 2
  #|
  #|  Scenario: Multiple inline projections execute in deterministic registration order inside one transaction
  #|    Given a PostgreSQL test case with ordered inline projections A and B
  #|    When I append two opening and deposit events to stream "account-order"
  #|    Then projection A ran before projection B with exact StreamVersion and GlobalPosition values
  #|    And projection B observed projection A's balance write of 600 inside the same transaction
  #|
  #|  Scenario: Failed second inline projection rolls back events, earlier writes, and deferred notification atomically
  #|    Given a PostgreSQL test case where inline projection A writes and inline projection B fails
  #|    When I attempt to append an opening event of 900 to stream "account-rollback"
  #|    Then the failing inline append raised StorageError
  #|    And stream "account-rollback" has no recorded events and no persisted balance row
  #|    And no PostgreSQL notification was emitted for the rolled-back append
  #|
  #|  Scenario: Concurrent first-append races with inline projections and with_transaction avoid SQLSTATE 25P02 errors
  #|    Given a PostgreSQL test case exercising concurrent NoStream and Any first-append races
  #|    When concurrent writers race with inline projections enabled and inside with_transaction
  #|    Then the NoStream race with inline projections commits exactly one writer and returns ConcurrencyConflict without SQLSTATE 25P02
  #|    And the Any race with inline projections commits both batches consecutively with combined balance 350 and zero conflicts
  #|    And the with_transaction NoStream and Any races plus caught duplicate EventId savepoint recovery keep outer transactions healthy without SQLSTATE 25P02
  #|
  #|  Scenario: Idempotent append retry, empty batch, and conflict skip inline projections and notifications
  #|    Given a PostgreSQL test case with a counted inline projection and notification listener
  #|    When I append an initial batch, retry it idempotently, append an empty batch, and attempt a conflicting append
  #|    Then the idempotent retry returned the identical AppendResult without invoking the hook again
  #|    And the inline projection invocation count is 1 with committed balance 500
  #|    And only 1 PostgreSQL notification was emitted across all four calls
  #|
  #|  Scenario: PgTx executes mixed positional bind parameters with JSONB existence operators safely
  #|    Given a PostgreSQL test case with a JSONB metadata column on the read-model table
  #|    When an inline projection updates and queries rows using mixed positional parameters and JSONB operators through PgTx
  #|    Then PostgreSQL bound positional parameters and evaluated JSONB existence operators without placeholder corruption
  #|
  #|  Scenario: Durable catch-up handler commits and rolls back read model and checkpoint atomically via PgTx
  #|    Given a PostgreSQL test case for transactional catch-up read-model and checkpoint writes
  #|    When a catch-up handler commits batch 1 and then rolls back batch 2 inside with_transaction
  #|    Then the committed read-model balance is 400 and checkpoint is at GlobalPosition 10
  #|    And the rolled-back batch left both the read-model balance and checkpoint unchanged
  #|
  #|  Scenario: Escaped PgTx handles are invalidated after apply, with_transaction, and mid-query cancellation
  #|    Given a PostgreSQL test case that captures PgTx handles from inline apply, with_transaction, and a cancelled transaction
  #|    When the escaped PgTx handles are invoked after transaction completion and append_in_tx is attempted inside inline apply
  #|    Then every operation on an escaped PgTx handle raises StorageError
  #|    And calling append_in_tx inside an inline projection hook raises StorageError and rolls back atomically
  #|    And cancelling a slow with_transaction rolls back uncommitted writes, invalidates its PgTx, and leaks zero pooled connections
  #|

///|
/// Real-PostgreSQL Gherkin acceptance suite verifying `PgInlineProjection` and `PgTx` end to end
/// against `moonrockz/testcontainers-postgres` with per-case non-`pg_` schema isolation.
async test "acceptance: PostgreSQL inline projections and typed PgTx handle" {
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

      let traces = PgInlineSuiteTraces::{
        commit_visibility: run_case_commit_visibility(pool, info) catch {
          err =>
            fail("run_case_commit_visibility failed: \{@debug.to_string(err)}")
        },
        ordering: run_case_ordering(pool) catch {
          err => fail("run_case_ordering failed: \{@debug.to_string(err)}")
        },
        rollback: run_case_rollback(pool, info) catch {
          err => fail("run_case_rollback failed: \{@debug.to_string(err)}")
        },
        concurrent_races: run_case_concurrent_races(pool) catch {
          err =>
            fail("run_case_concurrent_races failed: \{@debug.to_string(err)}")
        },
        idempotent_skip: run_case_idempotent_skip(pool, info) catch {
          err =>
            fail("run_case_idempotent_skip failed: \{@debug.to_string(err)}")
        },
        jsonb_params: run_case_jsonb_params(pool) catch {
          err => fail("run_case_jsonb_params failed: \{@debug.to_string(err)}")
        },
        catchup_atomic: run_case_catchup_atomic(pool) catch {
          err =>
            fail("run_case_catchup_atomic failed: \{@debug.to_string(err)}")
        },
        escaped_handles: run_case_escaped_handles(pool) catch {
          err =>
            fail("run_case_escaped_handles failed: \{@debug.to_string(err)}")
        },
      }
      run_gherkin_feature(
        "features/postgres_inline_projections.feature",
        postgres_inline_projections_feature,
        () => PgInlineWorld::{ traces, active_case: "", },
      )
    })
  })
}
