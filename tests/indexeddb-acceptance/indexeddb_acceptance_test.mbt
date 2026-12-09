///|
let indexeddb_acceptance_feature : String =
  #|Feature: IndexedDB EventStore durability, open guards, sequential inline projections, BroadcastChannel sync, and close lifecycle
  #|
  #|  Scenario: Reopening preserves JSON and binary events, metadata, checkpoints, snapshots, and projections
  #|    Given a fresh fake-indexeddb environment
  #|    When I append JSON and binary events with full metadata, update inline projections, save checkpoint and snapshot, and reopen
  #|    Then the reopened store restores every event, metadata entry, checkpoint, snapshot, and projection record losslessly
  #|
  #|  Scenario: Open guards enforce schema format version, version bounds, drift checks, availability, and blocking
  #|    Given a fresh fake-indexeddb environment
  #|    When I test unavailable indexedDB, future schema format version upgrade, version too low, missing projection store, foreign database, and blocked upgrade
  #|    Then each invalid open raises its typed IndexedDbOpenError variant without corrupting existing stores
  #|
  #|  Scenario: Sequential inline projections observe earlier writes and roll back atomically on failure
  #|    Given a fresh fake-indexeddb environment
  #|    When projection A writes account balance and projection B derives summary or fails on cap or undeclared store
  #|    Then successful appends commit both read models atomically while failures roll back events and earlier projection writes
  #|
  #|  Scenario: Idempotent retries and empty batches skip inline projections and notifications
  #|    Given a fresh fake-indexeddb environment
  #|    When I commit a batch, retry the identical batch at its original ExpectedVersion, and append an empty batch
  #|    Then the inline projection runs once and only one CommitNotification is emitted
  #|
  #|  Scenario: BroadcastChannel delivers same-tab and cross-tab notifications while filtering untrusted payloads
  #|    Given a fresh fake-indexeddb environment
  #|    When tab A and tab B subscribe on the same database and channel while malformed and other-database messages are posted
  #|    Then both tabs receive valid notifications, ignore untrusted or other-database messages, stop after unsubscribe, and emit zero notifications on conflicts
  #|
  #|  Scenario: Explicit close and VersionChange transitions mark the store closed and reject subsequent operations
  #|    Given a fresh fake-indexeddb environment
  #|    When handle A is closed explicitly and handle B experiences a versionchange upgrade from handle C
  #|    Then handle A records Explicit close, handle B records VersionChange close, and both reject subsequent operations with StorageError

///|
priv struct ReopenTrace {
  reloaded_events : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]]
  expected_meta : @eventing.EventMetadata
  expected_binary : Bytes
  reloaded_cp : @eventing.GlobalPosition?
  expected_cp : @eventing.GlobalPosition
  reloaded_snap : @eventing.Snapshot?
  expected_snap : @eventing.Snapshot
  reloaded_proj_json : @indexeddb.IdbProjectionValue?
  reloaded_proj_bin : @indexeddb.IdbProjectionValue?
}

///|
priv struct OpenGuardsTrace {
  unavailable_ok : Bool
  unsupported_schema_ok : Bool
  unsupported_left_stores_untouched : Bool
  version_too_low_ok : Bool
  missing_proj_store_ok : Bool
  missing_eventing_stores_ok : Bool
  blocked_ok : Bool
}

///|
priv struct ProjectionsTrace {
  committed_balance : @indexeddb.IdbProjectionValue?
  committed_summary : @indexeddb.IdbProjectionValue?
  cap_error_exact : Bool
  after_cap_version : @eventing.StreamVersion?
  after_cap_balance : @indexeddb.IdbProjectionValue?
  after_cap_summary : @indexeddb.IdbProjectionValue?
  undeclared_failed : Bool
  after_undeclared_version : @eventing.StreamVersion?
}

///|
priv struct IdempotencyTrace {
  invocation_count : Int32
  notification_count : Int32
  final_balance : @indexeddb.IdbProjectionValue?
  retry_equal : Bool
}

///|
priv struct BroadcastTrace {
  broadcast_available : Bool
  tab_a_count : Int32
  tab_b_count : Int32
  tab_a_stream : String
  tab_b_stream : String
  after_unsub_a_count : Int32
  after_unsub_b_count : Int32
  conflict_delta : Int32
}

///|
priv struct LifecycleTrace {
  explicit_closed : Bool
  explicit_reason : @indexeddb.IndexedDbCloseReason?
  explicit_post_op_failed : Bool
  versionchange_closed : Bool
  versionchange_reason : @indexeddb.IndexedDbCloseReason?
  versionchange_post_op_failed : Bool
  versionchange_broadcast_off : Bool
}

///|
priv struct AcceptanceTraces {
  reopen : ReopenTrace
  guards : OpenGuardsTrace
  projections : ProjectionsTrace
  idempotency : IdempotencyTrace
  broadcast : BroadcastTrace
  lifecycle : LifecycleTrace
}

///|
async fn run_reopen_durability() -> ReopenTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let balances = @indexeddb.ObjectStoreName("balances")
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("acc-reopen"),
    clock=clock.clock(),
    projection_stores=[@indexeddb.ProjectionStoreSpec(balances)],
  )
  let sid = @eventing.StreamId("acct-42")
  let proj_name = @eventing.ProjectionName("acct-catchup")
  let expected_meta = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-42"),
    causation_id=@eventing.CausationId("caus-42"),
    custom=Map([
      ("tenant", "moonrockz"),
      ("region", "us"),
      ("__proto__", "safe"),
    ]),
  )
  let larger_buf : Bytes = b"\xaa\xbb\x00\x01\x7f\x80\xff\xcc\xdd"
  let expected_binary : Bytes = larger_buf[2:7].to_owned()
  let expected_snap = @eventing.Snapshot(
    stream_id=sid,
    stream_version=@eventing.StreamVersion(2L),
    schema_version=@eventing.SchemaVersion::first(),
    payload=@eventing.Payload::Binary(
      expected_binary,
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
    recorded_at=clock.clock().now(),
  )
  let ok_json = @json.parse("{\"ok\":1}")
  let store1 = @indexeddb.IndexedDbStore::open(config, env~)
  let store1 = store1.with_inline_projection(
    @indexeddb.IndexedDbInlineProjectionFn(project=(_, _) => {
      [
        @indexeddb.IdbProjectionOp::Put(
          store=balances,
          key="json-key",
          value=@indexeddb.IdbProjectionValue::Json(ok_json),
        ),
        @indexeddb.IdbProjectionOp::Put(
          store=balances,
          key="bin-key",
          value=@indexeddb.IdbProjectionValue::Binary(expected_binary),
        ),
      ]
    }),
  )
  let ev1 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("reopen-1"),
    event_type=@eventing.EventType("Opened"),
    payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
    metadata=expected_meta,
  )
  let ev2 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("reopen-2"),
    event_type=@eventing.EventType("BlobAttached"),
    payload=@eventing.Payload::Binary(
      expected_binary,
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
    metadata=expected_meta,
  )
  let appended = store1
    .event_store()
    .append(
      sid,
      @eventing.ExpectedVersion::NoStream,
      [ev1, ev2],
      stream_type=Some(@eventing.StreamType("account")),
    )
  let expected_cp = appended.last_global_position().unwrap()
  store1.checkpoint_store().save(proj_name, expected_cp)
  store1.snapshot_store().save(expected_snap)
  store1.close()

  let store2 = @indexeddb.IndexedDbStore::open(config, env~)
  let reloaded_events = store2.event_store().read_stream(sid)
  let reloaded_cp = store2.checkpoint_store().load(proj_name)
  let reloaded_snap = store2.snapshot_store().load(sid)
  let reloaded_proj_json = store2.read_projection(balances, "json-key")
  let reloaded_proj_bin = store2.read_projection(balances, "bin-key")
  store2.close()
  {
    reloaded_events,
    expected_meta,
    expected_binary,
    reloaded_cp,
    expected_cp,
    reloaded_snap,
    expected_snap,
    reloaded_proj_json,
    reloaded_proj_bin,
  }
}

///|
async fn run_open_guards() -> OpenGuardsTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )

  // 1. Unavailable
  let unavail_cfg = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("unavail-db"),
    clock=clock.clock(),
  )
  let mut unavailable_ok = false
  ignore(
    @indexeddb.IndexedDbStore::open(
      unavail_cfg,
      env=@indexeddb.IdbEnvironment::unavailable(),
    ),
  ) catch {
    @indexeddb.IndexedDbOpenError::Unavailable(..) => unavailable_ok = true
    _ => ()
  }

  // 2. UnsupportedSchemaVersion during upgrade (must abort BEFORE creating new projection store!)
  let future_db = @indexeddb.IndexedDbName("future-schema-db")
  let base_cfg = @indexeddb.IndexedDbConfig(
    database=future_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(1L),
  )
  let s0 = @indexeddb.IndexedDbStore::open(base_cfg, env~)
  s0.close()
  @indexeddb-test-support.set_schema_format_version(env, "future-schema-db", 2)
  let new_proj = @indexeddb.ObjectStoreName("should_not_be_created")
  let upgrade_cfg = @indexeddb.IndexedDbConfig(
    database=future_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
    projection_stores=[@indexeddb.ProjectionStoreSpec(new_proj)],
  )
  let mut unsupported_schema_ok = false
  ignore(@indexeddb.IndexedDbStore::open(upgrade_cfg, env~)) catch {
    @indexeddb.IndexedDbOpenError::UnsupportedSchemaVersion(
      found=2,
      max_supported=1,
    ) => unsupported_schema_ok = true
    _ => ()
  }
  let stores_after = @indexeddb-test-support.list_object_store_names(
    env, "future-schema-db",
  )
  let mut unsupported_left_stores_untouched = true
  for name in stores_after {
    if name == "should_not_be_created" {
      unsupported_left_stores_untouched = false
    }
  }

  // 2b. Malformed schema_format_version during upgrade must fail closed without creating stores
  let malformed_db = @indexeddb.IndexedDbName("malformed-meta-db")
  let mal_base = @indexeddb.IndexedDbConfig(
    database=malformed_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(1L),
  )
  let sm0 = @indexeddb.IndexedDbStore::open(mal_base, env~)
  sm0.close()
  @indexeddb-test-support.set_malformed_schema_meta(env, "malformed-meta-db")
  let mal_upgrade = @indexeddb.IndexedDbConfig(
    database=malformed_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
    projection_stores=[@indexeddb.ProjectionStoreSpec(new_proj)],
  )
  let mut malformed_rejected = false
  ignore(@indexeddb.IndexedDbStore::open(mal_upgrade, env~)) catch {
    @indexeddb.IndexedDbOpenError::MissingEventingStores(..) =>
      malformed_rejected = true
    _ => ()
  }
  let mal_stores = @indexeddb-test-support.list_object_store_names(
    env, "malformed-meta-db",
  )
  for name in mal_stores {
    if name == "should_not_be_created" {
      malformed_rejected = false
    }
  }
  unsupported_left_stores_untouched = unsupported_left_stores_untouched &&
    malformed_rejected

  // 3. VersionTooLow
  let ver_db = @indexeddb.IndexedDbName("versioned-db")
  let v2_cfg = @indexeddb.IndexedDbConfig(
    database=ver_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
  )
  let sv2 = @indexeddb.IndexedDbStore::open(v2_cfg, env~)
  sv2.close()
  let v1_cfg = @indexeddb.IndexedDbConfig(
    database=ver_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(1L),
  )
  let mut version_too_low_ok = false
  ignore(@indexeddb.IndexedDbStore::open(v1_cfg, env~)) catch {
    @indexeddb.IndexedDbOpenError::VersionTooLow(requested=1L, existing=2L) =>
      version_too_low_ok = true
    _ => ()
  }

  // 4. MissingProjectionStore (new projection declared without bumping version)
  let drift_store = @indexeddb.ObjectStoreName("missing_read_model")
  let drift_cfg = @indexeddb.IndexedDbConfig(
    database=ver_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
    projection_stores=[@indexeddb.ProjectionStoreSpec(drift_store)],
  )
  let mut missing_proj_store_ok = false
  ignore(@indexeddb.IndexedDbStore::open(drift_cfg, env~)) catch {
    @indexeddb.IndexedDbOpenError::MissingProjectionStore(name~) =>
      missing_proj_store_ok = name == drift_store
    _ => ()
  }

  // 5. MissingEventingStores (foreign DB with same name)
  @indexeddb-test-support.seed_foreign_db(env, "foreign-app-db", version=1)
  let foreign_cfg = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("foreign-app-db"),
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(1L),
  )
  let mut missing_eventing_stores_ok = false
  ignore(@indexeddb.IndexedDbStore::open(foreign_cfg, env~)) catch {
    @indexeddb.IndexedDbOpenError::MissingEventingStores(..) =>
      missing_eventing_stores_ok = true
    _ => ()
  }

  // 6. Blocked (external connection ignores versionchange)
  let block_handle = @indexeddb-test-support.open_blocking_handle(
    env, "versioned-db",
  )
  let v3_cfg = @indexeddb.IndexedDbConfig(
    database=ver_db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(3L),
  )
  let mut blocked_ok = false
  ignore(@indexeddb.IndexedDbStore::open(v3_cfg, env~)) catch {
    @indexeddb.IndexedDbOpenError::Blocked(..) => blocked_ok = true
    _ => ()
  }
  @indexeddb-test-support.close_blocking_handle(block_handle)

  {
    unavailable_ok,
    unsupported_schema_ok,
    unsupported_left_stores_untouched,
    version_too_low_ok,
    missing_proj_store_ok,
    missing_eventing_stores_ok,
    blocked_ok,
  }
}

///|
async fn run_sequential_projections() -> ProjectionsTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let balances = @indexeddb.ObjectStoreName("account_balances")
  let summaries = @indexeddb.ObjectStoreName("account_summaries")
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("acc-seq-proj"),
    clock=clock.clock(),
    projection_stores=[
      @indexeddb.ProjectionStoreSpec(balances),
      @indexeddb.ProjectionStoreSpec(summaries),
    ],
  )
  let store = @indexeddb.IndexedDbStore::open(config, env~)
  let proj_a = @indexeddb.IndexedDbInlineProjectionFn(
    keys_to_read=events => {
      [
        @indexeddb.IdbProjectionKey(
          store=balances,
          key=events[0].stream_id().as_string(),
        ),
      ]
    },
    project=(events, snap) => {
      let sid = events[0].stream_id().as_string()
      let prev = match
        snap.get(@indexeddb.IdbProjectionKey(store=balances, key=sid)) {
        Some(@indexeddb.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
        _ => 0
      }
      let next = prev + events.length() * 100
      [
        @indexeddb.IdbProjectionOp::Put(
          store=balances,
          key=sid,
          value=@indexeddb.IdbProjectionValue::Json(
            Json::number(next.to_double()),
          ),
        ),
      ]
    },
  )
  let proj_b = @indexeddb.IndexedDbInlineProjectionFn(
    keys_to_read=events => {
      [
        @indexeddb.IdbProjectionKey(
          store=balances,
          key=events[0].stream_id().as_string(),
        ),
      ]
    },
    project=(events, snap) => {
      let sid = events[0].stream_id().as_string()
      let bal = match
        snap.get(@indexeddb.IdbProjectionKey(store=balances, key=sid)) {
        Some(@indexeddb.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
        _ => -1
      }
      if bal >= 300 {
        raise @eventing.EventStoreError::StorageError(reason="cap-300")
      }
      [
        @indexeddb.IdbProjectionOp::Put(
          store=summaries,
          key=sid,
          value=@indexeddb.IdbProjectionValue::Json(
            Json::string("balance=\{bal}"),
          ),
        ),
      ]
    },
  )
  let store = store
    .with_inline_projection(proj_a)
    .with_inline_projection(proj_b)
  let es = store.event_store()
  let sid = @eventing.StreamId("account-42")
  let e1 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("sp-1"),
    event_type=@eventing.EventType("Deposited"),
    payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
  )
  let _ = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
  let committed_balance = store.read_projection(balances, "account-42")
  let committed_summary = store.read_projection(summaries, "account-42")

  // Trigger cap error on projection B -> must roll back BOTH events and projection A write
  let e2 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("sp-2"),
    event_type=@eventing.EventType("Deposited"),
    payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
  )
  let e3 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("sp-3"),
    event_type=@eventing.EventType("Deposited"),
    payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
  )
  let mut cap_error_exact = false
  ignore(
    es.append(
      sid,
      @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
      [e2, e3],
    ),
  ) catch {
    @eventing.EventStoreError::StorageError(reason="cap-300") =>
      cap_error_exact = true
    _ => ()
  }
  let after_cap_version = es.stream_version(sid)
  let after_cap_balance = store.read_projection(balances, "account-42")
  let after_cap_summary = store.read_projection(summaries, "account-42")
  store.close()

  // Separate store with undeclared projection op -> must fail with StorageError and roll back
  let cfg2 = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("acc-undeclared"),
    clock=clock.clock(),
  )
  let store2 = @indexeddb.IndexedDbStore::open(cfg2, env~)
  let undeclared = @indexeddb.ObjectStoreName("not_declared")
  let store2 = store2.with_inline_projection(
    @indexeddb.IndexedDbInlineProjectionFn(project=(_, _) => {
      [
        @indexeddb.IdbProjectionOp::Put(
          store=undeclared,
          key="k",
          value=@indexeddb.IdbProjectionValue::Json(Json::number(1.0)),
        ),
      ]
    }),
  )
  let sid2 = @eventing.StreamId("s-undecl")
  let mut undeclared_failed = false
  ignore(
    store2.event_store().append(sid2, @eventing.ExpectedVersion::NoStream, [e1]),
  ) catch {
    @eventing.EventStoreError::StorageError(..) => undeclared_failed = true
    _ => ()
  }
  let after_undeclared_version = store2.event_store().stream_version(sid2)
  store2.close()

  {
    committed_balance,
    committed_summary,
    cap_error_exact,
    after_cap_version,
    after_cap_balance,
    after_cap_summary,
    undeclared_failed,
    after_undeclared_version,
  }
}

///|
async fn run_idempotency() -> IdempotencyTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let balances = @indexeddb.ObjectStoreName("account_balances")
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("acc-idemp"),
    clock=clock.clock(),
    projection_stores=[@indexeddb.ProjectionStoreSpec(balances)],
    broadcast_channel=Some(@indexeddb.BroadcastChannelName("acc-idemp-channel")),
  )
  let store = @indexeddb.IndexedDbStore::open(config, env~)
  let calls = Ref(0)
  let store = store.with_inline_projection(
    @indexeddb.IndexedDbInlineProjectionFn(project=(_, _) => {
      calls.val += 1
      [
        @indexeddb.IdbProjectionOp::Put(
          store=balances,
          key="acct-1",
          value=@indexeddb.IdbProjectionValue::Json(Json::number(500.0)),
        ),
      ]
    }),
  )
  let notifs = Ref(0)
  let sub = store.subscribe(_ => notifs.val += 1)
  let es = store.event_store()
  let sid = @eventing.StreamId("acct-1")
  let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("idem-1"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":200}")),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("idem-2"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":300}")),
    ),
  ]
  let first = es.append(sid, @eventing.ExpectedVersion::NoStream, batch)
  let retry = es.append(sid, @eventing.ExpectedVersion::NoStream, batch)
  let _ = es.append(sid, @eventing.ExpectedVersion::Any, [])
  let final_balance = store.read_projection(balances, "acct-1")
  sub.unsubscribe()
  store.close()
  {
    invocation_count: calls.val,
    notification_count: notifs.val,
    final_balance,
    retry_equal: retry == first,
  }
}

///|
async fn run_broadcast() -> BroadcastTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let channel_name = "acc-bc-channel-unique"
  let config = @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName("app-ledger"),
    clock=clock.clock(),
    broadcast_channel=Some(@indexeddb.BroadcastChannelName(channel_name)),
  )
  let tab_a = @indexeddb.IndexedDbStore::open(config, env~)
  let tab_b = @indexeddb.IndexedDbStore::open(config, env~)
  let broadcast_available = tab_a.is_broadcast_available() &&
    tab_b.is_broadcast_available()
  let received_a : Array[@indexeddb.CommitNotification] = []
  let received_b : Array[@indexeddb.CommitNotification] = []
  let sub_a = tab_a.subscribe(n => received_a.push(n))
  let sub_b = tab_b.subscribe(n => received_b.push(n))

  // Post malformed and other-database noise on the same channel
  @indexeddb-test-support.post_raw_broadcast(channel_name, "not-valid-json")
  @indexeddb-test-support.post_raw_broadcast(
    channel_name, "{\"database\":\"other-db\",\"stream_id\":\"x\",\"first_position\":\"1\",\"last_position\":\"1\",\"stream_version\":\"1\"}",
  )

  let sid = @eventing.StreamId("ledger-1")
  let e1 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("bc-1"),
    event_type=@eventing.EventType("EntryPosted"),
    payload=@eventing.Payload::Json(@json.parse("{\"v\":1}")),
  )
  let _ = tab_a
    .event_store()
    .append(sid, @eventing.ExpectedVersion::NoStream, [e1])
  @indexeddb-test-support.yield_ms(30)

  let tab_a_count = received_a.length()
  let tab_b_count = received_b.length()
  let tab_a_stream = if tab_a_count > 0 {
    received_a[0].stream_id().as_string()
  } else {
    ""
  }
  let tab_b_stream = if tab_b_count > 0 {
    received_b[0].stream_id().as_string()
  } else {
    ""
  }

  // Conflicting append must emit zero notifications
  let before_conflict = received_a.length() + received_b.length()
  let e_conflict = @eventing.ProposedEvent(
    event_id=@eventing.EventId("bc-conflict"),
    event_type=@eventing.EventType("EntryPosted"),
    payload=@eventing.Payload::Json(@json.parse("{\"v\":2}")),
  )
  ignore(
    tab_a
    .event_store()
    .append(sid, @eventing.ExpectedVersion::NoStream, [e_conflict]),
  ) catch {
    @eventing.EventStoreError::ConcurrencyConflict(..) => ()
    _ => ()
  }
  @indexeddb-test-support.yield_ms(20)
  let conflict_delta = received_a.length() +
    received_b.length() -
    before_conflict

  // Unsubscribe both tabs, then append again -> zero further deliveries
  sub_a.unsubscribe()
  sub_b.unsubscribe()
  let e2 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("bc-2"),
    event_type=@eventing.EventType("EntryPosted"),
    payload=@eventing.Payload::Json(@json.parse("{\"v\":2}")),
  )
  let _ = tab_a
    .event_store()
    .append(
      sid,
      @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
      [e2],
    )
  @indexeddb-test-support.yield_ms(20)
  let after_unsub_a_count = received_a.length()
  let after_unsub_b_count = received_b.length()

  tab_a.close()
  tab_b.close()
  {
    broadcast_available,
    tab_a_count,
    tab_b_count,
    tab_a_stream,
    tab_b_stream,
    after_unsub_a_count,
    after_unsub_b_count,
    conflict_delta,
  }
}

///|
async fn run_lifecycle() -> LifecycleTrace {
  let env = @indexeddb-test-support.fresh_fake_idb_env()
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let db = @indexeddb.IndexedDbName("acc-lifecycle")
  let cfg_v1 = @indexeddb.IndexedDbConfig(
    database=db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(1L),
    broadcast_channel=Some(@indexeddb.BroadcastChannelName("acc-lifecycle-bc")),
  )
  let handle_a = @indexeddb.IndexedDbStore::open(cfg_v1, env~)
  handle_a.close()
  let explicit_closed = handle_a.is_closed()
  let explicit_reason = handle_a.close_reason()
  let mut explicit_post_op_failed = false
  ignore(handle_a.event_store().stream_version(@eventing.StreamId("x"))) catch {
    @eventing.EventStoreError::StorageError(..) =>
      explicit_post_op_failed = true
    _ => ()
  }

  let handle_b = @indexeddb.IndexedDbStore::open(cfg_v1, env~)
  let cfg_v2 = @indexeddb.IndexedDbConfig(
    database=db,
    clock=clock.clock(),
    schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
    projection_stores=[
      @indexeddb.ProjectionStoreSpec(@indexeddb.ObjectStoreName("v2_store")),
    ],
  )
  // Opening v2 triggers onversionchange on handle_b, which auto-closes handle_b and its channel
  let handle_c = @indexeddb.IndexedDbStore::open(cfg_v2, env~)
  let versionchange_closed = handle_b.is_closed()
  let versionchange_reason = handle_b.close_reason()
  let versionchange_broadcast_off = !handle_b.is_broadcast_available()
  let mut versionchange_post_op_failed = false
  ignore(handle_b.event_store().stream_version(@eventing.StreamId("x"))) catch {
    @eventing.EventStoreError::StorageError(..) =>
      versionchange_post_op_failed = true
    _ => ()
  }
  handle_c.close()

  {
    explicit_closed,
    explicit_reason,
    explicit_post_op_failed,
    versionchange_closed,
    versionchange_reason,
    versionchange_post_op_failed,
    versionchange_broadcast_off,
  }
}

///|
priv struct IdbAccWorld {
  traces : AcceptanceTraces
}

///|
impl @moonspec.World for IdbAccWorld with fn configure(self, d) {
  d.given0("a fresh fake-indexeddb environment", () => ())
  d.when0(
    "I append JSON and binary events with full metadata, update inline projections, save checkpoint and snapshot, and reopen",
    () => (),
  )
  d.then0(
    "the reopened store restores every event, metadata entry, checkpoint, snapshot, and projection record losslessly",
    () => {
      let t = self.traces.reopen
      @expect.expect_all(s => {
        s.expect(t.reloaded_events.length()).to_equal(2)
        s.expect(t.reloaded_events[0].metadata()).to_equal(t.expected_meta)
        s
        .expect(t.reloaded_events[1].data())
        .to_equal(
          @eventing.Payload::Binary(
            t.expected_binary,
            content_type=@eventing.ContentType("application/octet-stream"),
          ),
        )
        s.expect(t.reloaded_cp).to_equal(Some(t.expected_cp))
        s.expect(t.reloaded_snap).to_equal(Some(t.expected_snap))
        s
        .expect(t.reloaded_proj_json)
        .to_equal(
          Some(@indexeddb.IdbProjectionValue::Json(@json.parse("{\"ok\":1}"))),
        )
        s
        .expect(t.reloaded_proj_bin)
        .to_equal(
          Some(@indexeddb.IdbProjectionValue::Binary(t.expected_binary)),
        )
      })
    },
  )
  d.when0(
    "I test unavailable indexedDB, future schema format version upgrade, version too low, missing projection store, foreign database, and blocked upgrade",
    () => (),
  )
  d.then0(
    "each invalid open raises its typed IndexedDbOpenError variant without corrupting existing stores",
    () => {
      let t = self.traces.guards
      @expect.expect_all(s => {
        s.expect(t.unavailable_ok).to_be_true()
        s.expect(t.unsupported_schema_ok).to_be_true()
        s.expect(t.unsupported_left_stores_untouched).to_be_true()
        s.expect(t.version_too_low_ok).to_be_true()
        s.expect(t.missing_proj_store_ok).to_be_true()
        s.expect(t.missing_eventing_stores_ok).to_be_true()
        s.expect(t.blocked_ok).to_be_true()
      })
    },
  )
  d.when0(
    "projection A writes account balance and projection B derives summary or fails on cap or undeclared store",
    () => (),
  )
  d.then0(
    "successful appends commit both read models atomically while failures roll back events and earlier projection writes",
    () => {
      let t = self.traces.projections
      @expect.expect_all(s => {
        s
        .expect(t.committed_balance)
        .to_equal(
          Some(@indexeddb.IdbProjectionValue::Json(Json::number(100.0))),
        )
        s
        .expect(t.committed_summary)
        .to_equal(
          Some(@indexeddb.IdbProjectionValue::Json(Json::string("balance=100"))),
        )
        s.expect(t.cap_error_exact).to_be_true()
        s
        .expect(t.after_cap_version)
        .to_equal(Some(@eventing.StreamVersion(1L)))
        s.expect(t.after_cap_balance).to_equal(t.committed_balance)
        s.expect(t.after_cap_summary).to_equal(t.committed_summary)
        s.expect(t.undeclared_failed).to_be_true()
        s.expect(t.after_undeclared_version).to_equal(None)
      })
    },
  )
  d.when0(
    "I commit a batch, retry the identical batch at its original ExpectedVersion, and append an empty batch",
    () => (),
  )
  d.then0(
    "the inline projection runs once and only one CommitNotification is emitted",
    () => {
      let t = self.traces.idempotency
      @expect.expect_all(s => {
        s.expect(t.retry_equal).to_be_true()
        s.expect(t.invocation_count).to_equal(1)
        s.expect(t.notification_count).to_equal(1)
        s
        .expect(t.final_balance)
        .to_equal(
          Some(@indexeddb.IdbProjectionValue::Json(Json::number(500.0))),
        )
      })
    },
  )
  d.when0(
    "tab A and tab B subscribe on the same database and channel while malformed and other-database messages are posted",
    () => (),
  )
  d.then0(
    "both tabs receive valid notifications, ignore untrusted or other-database messages, stop after unsubscribe, and emit zero notifications on conflicts",
    () => {
      let t = self.traces.broadcast
      @expect.expect_all(s => {
        s.expect(t.broadcast_available).to_be_true()
        s.expect(t.tab_a_count).to_equal(1)
        s.expect(t.tab_b_count).to_equal(1)
        s.expect(t.tab_a_stream).to_equal("ledger-1")
        s.expect(t.tab_b_stream).to_equal("ledger-1")
        s.expect(t.conflict_delta).to_equal(0)
        s.expect(t.after_unsub_a_count).to_equal(1)
        s.expect(t.after_unsub_b_count).to_equal(1)
      })
    },
  )
  d.when0(
    "handle A is closed explicitly and handle B experiences a versionchange upgrade from handle C",
    () => (),
  )
  d.then0(
    "handle A records Explicit close, handle B records VersionChange close, and both reject subsequent operations with StorageError",
    () => {
      let t = self.traces.lifecycle
      @expect.expect_all(s => {
        s.expect(t.explicit_closed).to_be_true()
        s
        .expect(t.explicit_reason)
        .to_equal(Some(@indexeddb.IndexedDbCloseReason::Explicit))
        s.expect(t.explicit_post_op_failed).to_be_true()
        s.expect(t.versionchange_closed).to_be_true()
        s
        .expect(t.versionchange_reason)
        .to_equal(Some(@indexeddb.IndexedDbCloseReason::VersionChange))
        s.expect(t.versionchange_post_op_failed).to_be_true()
        s.expect(t.versionchange_broadcast_off).to_be_true()
      })
    },
  )
}

///|
async test "IndexedDB durability, open guards, inline projections, BroadcastChannel sync, and lifecycle acceptance scenarios" {
  let traces = AcceptanceTraces::{
    reopen: run_reopen_durability(),
    guards: run_open_guards(),
    projections: run_sequential_projections(),
    idempotency: run_idempotency(),
    broadcast: run_broadcast(),
    lifecycle: run_lifecycle(),
  }
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(
      "features/indexeddb_store_projections_and_sync.feature", indexeddb_acceptance_feature,
    ),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(() => IdbAccWorld::{ traces, }, options)
}
