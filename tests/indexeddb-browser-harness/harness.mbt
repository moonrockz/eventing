///|
extern "js" fn js_now_ms() -> Double =
  #|() => Date.now()

///|
fn browser_clock() -> @eventing.Clock raise @eventing.TimestampError {
  let fallback = @eventing.Timestamp(0L)
  @eventing.Clock(() => {
    let ms = js_now_ms().to_int64()
    @eventing.Timestamp(ms) catch {
      _ => fallback
    }
  })
}

///|
fn ok_json(fields : Array[(String, Json)]) -> String {
  let obj : Map[String, Json] = Map([("ok", Json::boolean(true))])
  for pair in fields {
    obj[pair.0] = pair.1
  }
  Json::object(obj).stringify()
}

///|
fn err_json(reason : String) -> String {
  Json::object(
    Map([("ok", Json::boolean(false)), ("error", Json::string(reason))]),
  ).stringify()
}

///|
priv struct PhaseBState {
  mut store : @indexeddb.IndexedDbStore?
  mut sub : @indexeddb.IdbSubscription?
  notifications : Array[Json]
}

///|
let phase_b_state : PhaseBState = { store: None, sub: None, notifications: [], }

///|
fn build_harness_config(
  db_name : String,
  channel_name : String,
) -> @indexeddb.IndexedDbConfig raise {
  let balances = @indexeddb.ObjectStoreName("balances")
  let summaries = @indexeddb.ObjectStoreName("summaries")
  @indexeddb.IndexedDbConfig(
    database=@indexeddb.IndexedDbName(db_name),
    clock=browser_clock(),
    projection_stores=[
      @indexeddb.ProjectionStoreSpec(balances),
      @indexeddb.ProjectionStoreSpec(summaries),
    ],
    broadcast_channel=Some(@indexeddb.BroadcastChannelName(channel_name)),
  )
}

///|
/// Phase A (Tab A): writes JSON + Binary events with sequential inline projections,
/// verifies atomic rollback on projection B error, saves checkpoint + snapshot, and closes.
pub fn run_phase_a_write(
  db_name : String,
  channel_name : String,
) -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      let config = build_harness_config(db_name, channel_name)
      let balances = @indexeddb.ObjectStoreName("balances")
      let summaries = @indexeddb.ObjectStoreName("summaries")
      let store = @indexeddb.IndexedDbStore::open(config)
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
            Some(@indexeddb.IdbProjectionValue::Json(Number(n, ..))) =>
              n.to_int()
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
            Some(@indexeddb.IdbProjectionValue::Json(Number(n, ..))) =>
              n.to_int()
            _ => -1
          }
          if bal >= 300 {
            raise @eventing.EventStoreError::StorageError(
              reason="browser-cap-300",
            )
          }
          [
            @indexeddb.IdbProjectionOp::Put(
              store=summaries,
              key=sid,
              value=@indexeddb.IdbProjectionValue::Json(
                Json::string("seen=\{bal}"),
              ),
            ),
          ]
        },
      )
      let store = store
        .with_inline_projection(proj_a)
        .with_inline_projection(proj_b)
      let same_tab_notifs : Array[String] = []
      let sub = store.subscribe(n => {
        same_tab_notifs.push(n.stream_id().as_string())
      })
      let es = store.event_store()
      let sid = @eventing.StreamId("acct-e2e")
      let bin_bytes : Bytes = b"\x00\x01\x7f\x80\xff"
      let meta = @eventing.EventMetadata(
        correlation_id=@eventing.CorrelationId("corr-browser"),
        custom=Map([("tab", "A")]),
      )
      let e1 = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-1"),
        event_type=@eventing.EventType("Opened"),
        payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
        metadata=meta,
      )
      let e2 = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-2"),
        event_type=@eventing.EventType("BlobSaved"),
        payload=@eventing.Payload::Binary(
          bin_bytes,
          content_type=@eventing.ContentType("application/octet-stream"),
        ),
        metadata=meta,
      )
      let r1 = es.append(
        sid,
        @eventing.ExpectedVersion::NoStream,
        [e1, e2],
        stream_type=Some(@eventing.StreamType("account")),
      )
      // Attempt batch that fails projection B (bal would be 400 >= 300) -> must roll back!
      let e3 = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-rollback-1"),
        event_type=@eventing.EventType("Deposited"),
        payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
      )
      let e4 = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-rollback-2"),
        event_type=@eventing.EventType("Deposited"),
        payload=@eventing.Payload::Json(@json.parse("{\"amount\":100}")),
      )
      let mut rollback_caught = false
      ignore(
        es.append(
          sid,
          @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
          [e3, e4],
        ),
      ) catch {
        @eventing.EventStoreError::StorageError(reason="browser-cap-300") =>
          rollback_caught = true
        _ => ()
      }
      let ver_after_rollback = es.stream_version(sid)
      let bal_val = store.read_projection(balances, "acct-e2e")
      let sum_val = store.read_projection(summaries, "acct-e2e")
      let cp_pos = r1.last_global_position().unwrap()
      store
      .checkpoint_store()
      .save(@eventing.ProjectionName("browser-cp"), cp_pos)
      store
      .snapshot_store()
      .save(
        @eventing.Snapshot(
          stream_id=sid,
          stream_version=@eventing.StreamVersion(2L),
          schema_version=@eventing.SchemaVersion::first(),
          payload=@eventing.Payload::Binary(
            bin_bytes,
            content_type=@eventing.ContentType("application/octet-stream"),
          ),
          recorded_at=browser_clock().now(),
        ),
      )
      let bc_avail = store.is_broadcast_available()
      sub.unsubscribe()
      store.close()
      ok_json([
        ("broadcast_available", Json::boolean(bc_avail)),
        ("same_tab_count", Json::number(same_tab_notifs.length().to_double())),
        ("rollback_caught", Json::boolean(rollback_caught)),
        (
          "version_after_rollback",
          Json::number(
            match ver_after_rollback {
              Some(v) => v.to_int64().to_double()
              None => 0.0
            },
          ),
        ),
        (
          "balance_ok",
          Json::boolean(
            bal_val ==
            Some(@indexeddb.IdbProjectionValue::Json(Json::number(200.0))),
          ),
        ),
        (
          "summary_ok",
          Json::boolean(
            sum_val ==
            Some(@indexeddb.IdbProjectionValue::Json(Json::string("seen=200"))),
          ),
        ),
      ])
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Phase B (Tab B): opens store and subscribes to BroadcastChannel before Tab A commits.
pub fn start_phase_b_subscriber(
  db_name : String,
  channel_name : String,
) -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      let config = build_harness_config(db_name, channel_name)
      let store = @indexeddb.IndexedDbStore::open(config)
      phase_b_state.notifications.clear()
      let sub = store.subscribe(n => {
        phase_b_state.notifications.push(
          Json::object(
            Map([
              ("database", Json::string(n.database().as_string())),
              ("stream_id", Json::string(n.stream_id().as_string())),
              (
                "first_position",
                Json::string(n.first_position().to_int64().to_string()),
              ),
              (
                "last_position",
                Json::string(n.last_position().to_int64().to_string()),
              ),
              (
                "stream_version",
                Json::string(n.stream_version().to_int64().to_string()),
              ),
            ]),
          ),
        )
      })
      phase_b_state.store = Some(store)
      phase_b_state.sub = Some(sub)
      ok_json([
        ("broadcast_available", Json::boolean(store.is_broadcast_available())),
      ])
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Phase B (Tab B): returns notifications received so far as JSON.
pub fn read_phase_b_notifications() -> String {
  ok_json([("notifications", Json::array(phase_b_state.notifications))])
}

///|
/// Phase B (Tab B): attempts a conflicting append at NoStream (expecting ConcurrencyConflict)
/// then appends a valid event at Exact(2) to verify cross-tab serialized writes.
pub fn run_phase_b_conflict_and_append() -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      guard phase_b_state.store is Some(store) else {
        return err_json("phase B store not open")
      }
      let es = store.event_store()
      let sid = @eventing.StreamId("acct-e2e")
      let mut conflict_caught = false
      let bad_ev = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-tab-b-stale"),
        event_type=@eventing.EventType("StaleWrite"),
        payload=@eventing.Payload::Json(@json.parse("{\"stale\":true}")),
      )
      ignore(es.append(sid, @eventing.ExpectedVersion::NoStream, [bad_ev])) catch {
        @eventing.EventStoreError::ConcurrencyConflict(..) =>
          conflict_caught = true
        _ => ()
      }
      let ok_ev = @eventing.ProposedEvent(
        event_id=@eventing.EventId("br-tab-b-3"),
        event_type=@eventing.EventType("TabBAppended"),
        payload=@eventing.Payload::Json(@json.parse("{\"from\":\"B\"}")),
      )
      let res = es.append(
        sid,
        @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
        [ok_ev],
      )
      ok_json([
        ("conflict_caught", Json::boolean(conflict_caught)),
        (
          "new_version",
          Json::number(
            match res.next_expected_version() {
              Some(v) => v.to_int64().to_double()
              None => 0.0
            },
          ),
        ),
      ])
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Phase B (Tab B): closes subscriber and store cleanly.
pub fn close_phase_b_subscriber() -> String {
  match phase_b_state.sub {
    Some(s) => s.unsubscribe()
    None => ()
  }
  phase_b_state.sub = None
  match phase_b_state.store {
    Some(st) => st.close()
    None => ()
  }
  phase_b_state.store = None
  ok_json([])
}

///|
/// Phase A after full page reload: re-opens IndexedDB from native browser storage and verifies
/// all 3 events (including binary bytes and Tab B's event), metadata, checkpoint, snapshot,
/// and inline projections survived reload intact.
pub fn run_phase_a_verify_after_reload(
  db_name : String,
  channel_name : String,
) -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      let config = build_harness_config(db_name, channel_name)
      let balances = @indexeddb.ObjectStoreName("balances")
      let summaries = @indexeddb.ObjectStoreName("summaries")
      let store = @indexeddb.IndexedDbStore::open(config)
      let es = store.event_store()
      let sid = @eventing.StreamId("acct-e2e")
      let events = es.read_stream(sid)
      let expected_bin : Bytes = b"\x00\x01\x7f\x80\xff"
      let binary_ok = events.length() == 3 &&
        events[1].data() ==
        @eventing.Payload::Binary(
          expected_bin,
          content_type=@eventing.ContentType("application/octet-stream"),
        )
      let meta_ok = events.length() == 3 &&
        events[0].metadata().correlation_id() ==
        Some(@eventing.CorrelationId("corr-browser")) &&
        events[0].metadata().get("tab") == Some("A")
      let race_event_ok = events.length() == 3 &&
        (
          events[2].event_id() == @eventing.EventId("br-race-A") ||
          events[2].event_id() == @eventing.EventId("br-race-B")
        )
      let cp = store
        .checkpoint_store()
        .load(@eventing.ProjectionName("browser-cp"))
      let snap = store.snapshot_store().load(sid)
      let bal = store.read_projection(balances, "acct-e2e")
      let sum = store.read_projection(summaries, "acct-e2e")
      store.close()
      ok_json([
        ("event_count", Json::number(events.length().to_double())),
        ("binary_ok", Json::boolean(binary_ok)),
        ("meta_ok", Json::boolean(meta_ok)),
        ("tab_b_event_ok", Json::boolean(race_event_ok)),
        (
          "checkpoint_ok",
          Json::boolean(cp == Some(@eventing.GlobalPosition(2L))),
        ),
        (
          "snapshot_ok",
          Json::boolean(
            match snap {
              Some(s) =>
                s.payload() ==
                @eventing.Payload::Binary(
                  expected_bin,
                  content_type=@eventing.ContentType("application/octet-stream"),
                )
              None => false
            },
          ),
        ),
        (
          "balance_ok",
          Json::boolean(
            bal ==
            Some(@indexeddb.IdbProjectionValue::Json(Json::number(200.0))),
          ),
        ),
        (
          "summary_ok",
          Json::boolean(
            sum ==
            Some(@indexeddb.IdbProjectionValue::Json(Json::string("seen=200"))),
          ),
        ),
      ])
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Races an append at Exact(2) against another tab simultaneously attempting Exact(2).
pub fn run_concurrent_race_append(
  db_name : String,
  channel_name : String,
  event_id : String,
  tag : String,
) -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      let config = build_harness_config(db_name, channel_name)
      let store = @indexeddb.IndexedDbStore::open(config)
      defer store.close()
      let sid = @eventing.StreamId("acct-e2e")
      let ev = @eventing.ProposedEvent(
        event_id=@eventing.EventId(event_id),
        event_type=@eventing.EventType("RaceWinner"),
        payload=@eventing.Payload::Json(
          Json::object(Map([("winner", Json::string(tag))])),
        ),
      )
      try {
        let res = store
          .event_store()
          .append(
            sid,
            @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
            [ev],
          )
        ok_json([
          ("outcome", Json::string("won")),
          (
            "new_version",
            Json::number(
              match res.next_expected_version() {
                Some(v) => v.to_int64().to_double()
                None => 0.0
              },
            ),
          ),
        ])
      } catch {
        @eventing.EventStoreError::ConcurrencyConflict(..) =>
          ok_json([
            ("outcome", Json::string("conflict")),
            ("new_version", Json::number(0.0)),
          ])
        other => err_json(@debug.to_string(other))
      }
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Opens a v2 schema upgrade on `db_name` (triggering `onversionchange` on any open v1 handle).
pub fn run_versionchange_upgrade(db_name : String) -> @js_async.Promise[String] {
  @js_async.Promise::from_async(async fn() {
    try {
      let config = @indexeddb.IndexedDbConfig(
        database=@indexeddb.IndexedDbName(db_name),
        clock=browser_clock(),
        schema_version=@indexeddb.IndexedDbSchemaVersion(2L),
        projection_stores=[
          @indexeddb.ProjectionStoreSpec(@indexeddb.ObjectStoreName("balances")),
          @indexeddb.ProjectionStoreSpec(
            @indexeddb.ObjectStoreName("summaries"),
          ),
          @indexeddb.ProjectionStoreSpec(@indexeddb.ObjectStoreName("v2_audit")),
        ],
      )
      let store = @indexeddb.IndexedDbStore::open(config)
      defer store.close()
      ok_json([("upgraded", Json::boolean(true))])
    } catch {
      err => err_json(@debug.to_string(err))
    }
  })
}

///|
/// Reads whether Phase B's subscriber handle transitioned to closed with `VersionChange`.
pub fn read_phase_b_close_status() -> String {
  match phase_b_state.store {
    None => err_json("phase B store not open")
    Some(st) => {
      let reason_str = match st.close_reason() {
        Some(@indexeddb.IndexedDbCloseReason::Explicit) => "Explicit"
        Some(@indexeddb.IndexedDbCloseReason::VersionChange) => "VersionChange"
        Some(@indexeddb.IndexedDbCloseReason::Abnormal) => "Abnormal"
        None => "Open"
      }
      ok_json([
        ("is_closed", Json::boolean(st.is_closed())),
        ("reason", Json::string(reason_str)),
        ("broadcast_available", Json::boolean(st.is_broadcast_available())),
      ])
    }
  }
}

///|
extern "js" fn js_register_harness(
  run_phase_a_write : (String, String) -> @js_async.Promise[String],
  run_phase_a_verify_after_reload : (String, String) -> @js_async.Promise[
    String,
  ],
  start_phase_b_subscriber : (String, String) -> @js_async.Promise[String],
  read_phase_b_notifications : () -> String,
  run_phase_b_conflict_and_append : () -> @js_async.Promise[String],
  close_phase_b_subscriber : () -> String,
  run_concurrent_race_append : (String, String, String, String) -> @js_async.Promise[
    String,
  ],
  run_versionchange_upgrade : (String) -> @js_async.Promise[String],
  read_phase_b_close_status : () -> String,
) -> Unit =
  #|(aWrite, aVerify, bStart, bRead, bConflict, bClose, raceAppend, vcUpgrade, bCloseStatus) => {
  #|  globalThis.__eventingHarness = {
  #|    runPhaseAWrite: aWrite,
  #|    runPhaseAVerifyAfterReload: aVerify,
  #|    startPhaseBSubscriber: bStart,
  #|    readPhaseBNotifications: bRead,
  #|    runPhaseBConflictAndAppend: bConflict,
  #|    closePhaseBSubscriber: bClose,
  #|    runConcurrentRaceAppend: raceAppend,
  #|    runVersionChangeUpgrade: vcUpgrade,
  #|    readPhaseBCloseStatus: bCloseStatus,
  #|  };
  #|  globalThis.__harnessReady = true;
  #|}

///|
fn main {
  js_register_harness(
    run_phase_a_write, run_phase_a_verify_after_reload, start_phase_b_subscriber,
    read_phase_b_notifications, run_phase_b_conflict_and_append, close_phase_b_subscriber,
    run_concurrent_race_append, run_versionchange_upgrade, read_phase_b_close_status,
  )
}
