///|
test "IndexedDbName rejects empty string and control characters" {
  let mut got_empty = false
  ignore(@core.IndexedDbName("")) catch {
    @core.IndexedDbConfigError::EmptyName(field="database") => got_empty = true
    _ => ()
  }
  assert_true(got_empty)
  let mut got_ctrl = false
  ignore(@core.IndexedDbName("app\nstore")) catch {
    @core.IndexedDbConfigError::ControlCharacter(field="database", ..) =>
      got_ctrl = true
    _ => ()
  }
  assert_true(got_ctrl)
  let mut got_del = false
  ignore(@core.IndexedDbName("app\u{007f}store")) catch {
    @core.IndexedDbConfigError::ControlCharacter(field="database", ..) =>
      got_del = true
    _ => ()
  }
  assert_true(got_del)
  let ok = @core.IndexedDbName("my-app-events")
  assert_eq(ok.as_string(), "my-app-events")
}

///|
test "ObjectStoreName rejects reserved internal names and control characters" {
  for
    reserved in [
      @core.meta_store_name, @core.events_store_name, @core.checkpoints_store_name,
      @core.snapshots_store_name,
    ] {
    let mut got_reserved = false
    ignore(@core.ObjectStoreName(reserved)) catch {
      @core.IndexedDbConfigError::ReservedStoreName(name~) =>
        got_reserved = name == reserved
      _ => ()
    }
    assert_true(got_reserved)
  }
  let mut got_empty = false
  ignore(@core.ObjectStoreName("")) catch {
    @core.IndexedDbConfigError::EmptyName(field="object_store") =>
      got_empty = true
    _ => ()
  }
  assert_true(got_empty)
  let ok = @core.ObjectStoreName("account_balances")
  assert_eq(ok.as_string(), "account_balances")
}

///|
test "IndexedDbSchemaVersion enforces 1..=2^53-1 bounds" {
  let mut got_zero = false
  ignore(@core.IndexedDbSchemaVersion(0L)) catch {
    @core.IndexedDbConfigError::InvalidSchemaVersion(value=0L) =>
      got_zero = true
    _ => ()
  }
  assert_true(got_zero)
  let mut got_neg = false
  ignore(@core.IndexedDbSchemaVersion(-5L)) catch {
    @core.IndexedDbConfigError::InvalidSchemaVersion(value=-5L) =>
      got_neg = true
    _ => ()
  }
  assert_true(got_neg)
  let too_high = @core.max_indexeddb_schema_version + 1L
  let mut got_too_high = false
  ignore(@core.IndexedDbSchemaVersion(too_high)) catch {
    @core.IndexedDbConfigError::InvalidSchemaVersion(value~) =>
      got_too_high = value == too_high
    _ => ()
  }
  assert_true(got_too_high)
  let max_ok = @core.IndexedDbSchemaVersion(@core.max_indexeddb_schema_version)
  assert_eq(max_ok.to_int64(), @core.max_indexeddb_schema_version)
  assert_eq(@core.IndexedDbSchemaVersion::first().to_int64(), 1L)
}

///|
test "IndexedDbConfig rejects duplicate projection store declarations and exposes defaults" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let db = @core.IndexedDbName("dup-test")
  let balances = @core.ObjectStoreName("balances")
  let mut got_dup = false
  ignore(
    @core.IndexedDbConfig(database=db, clock=clock.clock(), projection_stores=[
      @core.ProjectionStoreSpec(balances),
      @core.ProjectionStoreSpec(balances),
    ]),
  ) catch {
    @core.IndexedDbConfigError::DuplicateStoreName(name="balances") =>
      got_dup = true
    _ => ()
  }
  assert_true(got_dup)
  let cfg = @core.IndexedDbConfig(database=db, clock=clock.clock(), projection_stores=[
    @core.ProjectionStoreSpec(balances),
  ])
  assert_eq(cfg.durability(), @core.IdbDurability::Strict)
  assert_eq(cfg.durability().as_string(), "strict")
  assert_eq(cfg.schema_version(), @core.IndexedDbSchemaVersion::first())
  assert_true(cfg.has_projection_store(balances))
  assert_false(cfg.has_projection_store(@core.ObjectStoreName("other")))
}

///|
test "encode_int64_key and decode_int64_key preserve order across 64-bit boundaries" {
  let mut got_neg = false
  ignore(@core.encode_int64_key(-1L)) catch {
    @core.IndexedDbCodecError::NegativeKey(value=-1L) => got_neg = true
    _ => ()
  }
  assert_true(got_neg)
  let mut got_bad_len = false
  ignore(@core.decode_int64_key(b"\x00\x01")) catch {
    @core.IndexedDbCodecError::InvalidKeyLength(expected=8, actual=2) =>
      got_bad_len = true
    _ => ()
  }
  assert_true(got_bad_len)
  let samples : ReadOnlyArray[Int64] = [
    0L,
    1L,
    255L,
    256L,
    65535L,
    65536L,
    9_007_199_254_740_991L,
    9_007_199_254_740_992L,
    9_007_199_254_740_993L,
    @int64.MAX_VALUE - 1L,
    @int64.MAX_VALUE,
  ]
  for i in 0..<samples.length() {
    let encoded = @core.encode_int64_key(samples[i])
    assert_eq(encoded.length(), 8)
    assert_eq(@core.decode_int64_key(encoded), samples[i])
    if i > 0 {
      let prev = @core.encode_int64_key(samples[i - 1])
      assert_true(@core.compare_key_bytes(prev, encoded) < 0)
    }
  }
}

///|
test "CommitNotification round-trips and parse_untrusted drops malformed messages" {
  let notif = @core.CommitNotification(
    database=@core.IndexedDbName("ledger-db"),
    stream_id=@eventing.StreamId("account-1"),
    stream_type=Some(@eventing.StreamType("account")),
    first_position=@eventing.GlobalPosition(10L),
    last_position=@eventing.GlobalPosition(12L),
    stream_version=@eventing.StreamVersion(3L),
  )
  let wire = notif.to_json_string()
  assert_eq(@core.CommitNotification::parse_untrusted(wire), Some(notif))
  assert_eq(@core.CommitNotification::parse_untrusted("not-json"), None)
  assert_eq(@core.CommitNotification::parse_untrusted("{}"), None)
  let bad_range = "{\"database\":\"db\",\"stream_id\":\"s\",\"first_position\":\"5\",\"last_position\":\"3\",\"stream_version\":\"1\"}"
  assert_eq(@core.CommitNotification::parse_untrusted(bad_range), None)
  let bad_pos = "{\"database\":\"db\",\"stream_id\":\"s\",\"first_position\":\"-1\",\"last_position\":\"3\",\"stream_version\":\"1\"}"
  assert_eq(@core.CommitNotification::parse_untrusted(bad_pos), None)
  let mut got_invalid_range = false
  ignore(
    @core.CommitNotification(
      database=@core.IndexedDbName("ledger-db"),
      stream_id=@eventing.StreamId("account-1"),
      first_position=@eventing.GlobalPosition(5L),
      last_position=@eventing.GlobalPosition(3L),
      stream_version=@eventing.StreamVersion(1L),
    ),
  ) catch {
    @core.IndexedDbCodecError::InvalidCommitRange(..) =>
      got_invalid_range = true
    _ => ()
  }
  assert_true(got_invalid_range)
}

///|
test "Sequential inline projections observe prior writes and roll back atomically on error" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let balances = @core.ObjectStoreName("balances")
  let summaries = @core.ObjectStoreName("summaries")
  let config = @core.IndexedDbConfig(
    database=@core.IndexedDbName("proj-test"),
    clock=clock.clock(),
    projection_stores=[
      @core.ProjectionStoreSpec(balances),
      @core.ProjectionStoreSpec(summaries),
    ],
  )
  let backend = @core.InMemoryIdbBackend::open(config)
  let engine = @core.IndexedDbEngine(backend~, config~)

  let proj_a = @core.IndexedDbInlineProjectionFn(
    keys_to_read=events => {
      [
        @core.IdbProjectionKey(
          store=balances,
          key=events[0].stream_id().as_string(),
        ),
      ]
    },
    project=(events, snap) => {
      let sid = events[0].stream_id().as_string()
      let prev = match
        snap.get(@core.IdbProjectionKey(store=balances, key=sid)) {
        Some(@core.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
        _ => 0
      }
      let next = prev + events.length() * 10
      [
        @core.IdbProjectionOp::Put(
          store=balances,
          key=sid,
          value=@core.IdbProjectionValue::Json(Json::number(next.to_double())),
        ),
      ]
    },
  )

  let proj_b = @core.IndexedDbInlineProjectionFn(
    keys_to_read=events => {
      [
        @core.IdbProjectionKey(
          store=balances,
          key=events[0].stream_id().as_string(),
        ),
      ]
    },
    project=(events, snap) => {
      let sid = events[0].stream_id().as_string()
      let seen_balance = match
        snap.get(@core.IdbProjectionKey(store=balances, key=sid)) {
        Some(@core.IdbProjectionValue::Json(Number(n, ..))) => n.to_int()
        _ => -1
      }
      if seen_balance >= 30 {
        raise @eventing.EventStoreError::StorageError(
          reason="balance cap exceeded",
        )
      }
      [
        @core.IdbProjectionOp::Put(
          store=summaries,
          key=sid,
          value=@core.IdbProjectionValue::Json(
            Json::string("seen=\{seen_balance}"),
          ),
        ),
      ]
    },
  )

  let engine = engine
    .with_inline_projection(proj_a)
    .with_inline_projection(proj_b)
  let notifications : Array[@core.CommitNotification] = []
  let unsubscribe = engine.on_commit(n => notifications.push(n))
  let es = engine.event_store()

  @testing.run_async_now(() => {
    let sid = @eventing.StreamId("acct-1")
    let e1 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-1"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":10}")),
    )
    let r1 = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
    assert_eq(r1.recorded_events().length(), 1)
    assert_eq(
      engine.read_projection(balances, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::number(10.0))),
    )
    assert_eq(
      engine.read_projection(summaries, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::string("seen=10"))),
    )
    assert_eq(notifications.length(), 1)

    let r1_retry = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
    assert_eq(r1_retry, r1)
    assert_eq(
      engine.read_projection(balances, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::number(10.0))),
    )
    assert_eq(notifications.length(), 1)

    let _ = es.append(sid, @eventing.ExpectedVersion::Any, [])
    assert_eq(
      engine.read_projection(balances, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::number(10.0))),
    )
    assert_eq(notifications.length(), 1)

    let e2 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-2"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":10}")),
    )
    let e3 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-3"),
      event_type=@eventing.EventType("Deposited"),
      payload=@eventing.Payload::Json(@json.parse("{\"amount\":10}")),
    )
    let mut got_cap = false
    ignore(
      es.append(
        sid,
        @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
        [e2, e3],
      ),
    ) catch {
      @eventing.EventStoreError::StorageError(reason="balance cap exceeded") =>
        got_cap = true
      _ => ()
    }
    assert_true(got_cap)
    assert_eq(es.stream_version(sid), Some(@eventing.StreamVersion(1L)))
    assert_eq(
      engine.read_projection(balances, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::number(10.0))),
    )
    assert_eq(
      engine.read_projection(summaries, "acct-1"),
      Some(@core.IdbProjectionValue::Json(Json::string("seen=10"))),
    )
    assert_eq(notifications.length(), 1)

    assert_false(engine.is_closed())
    assert_eq(engine.close_reason(), None)
    unsubscribe()
    engine.close()
    assert_true(engine.is_closed())
    assert_eq(engine.close_reason(), Some(@core.IndexedDbCloseReason::Explicit))
    let mut got_closed = false
    ignore(es.stream_version(sid)) catch {
      @eventing.EventStoreError::StorageError(..) => got_closed = true
      _ => ()
    }
    assert_true(got_closed)
  })
}

///|
test "Inline projection targeting undeclared store fails with StorageError and rolls back" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let config = @core.IndexedDbConfig(
    database=@core.IndexedDbName("undeclared-test"),
    clock=clock.clock(),
    projection_stores=[],
  )
  let backend = @core.InMemoryIdbBackend::open(config)
  let engine = @core.IndexedDbEngine(backend~, config~)
  let ghost = @core.ObjectStoreName("ghost_store")
  let engine = engine.with_inline_projection(
    @core.IndexedDbInlineProjectionFn(project=(_, _) => {
      [
        @core.IdbProjectionOp::Put(
          store=ghost,
          key="k",
          value=@core.IdbProjectionValue::Binary(b"\x01\x02"),
        ),
      ]
    }),
  )
  let es = engine.event_store()
  @testing.run_async_now(() => {
    let sid = @eventing.StreamId("s-1")
    let ev = @eventing.ProposedEvent(
      event_id=@eventing.EventId("ev-ghost"),
      event_type=@eventing.EventType("Ping"),
      payload=@eventing.Payload::Binary(
        b"\xaa",
        content_type=@eventing.ContentType("application/octet-stream"),
      ),
    )
    let mut got_err = false
    ignore(es.append(sid, @eventing.ExpectedVersion::NoStream, [ev])) catch {
      @eventing.EventStoreError::StorageError(..) => got_err = true
      _ => ()
    }
    assert_true(got_err)
    assert_eq(es.stream_version(sid), None)
  })
}

///|
test "IdbProjectionValue::clone deep-copies JSON objects and arrays across read_projection and rollback" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let docs = @core.ObjectStoreName("docs")
  let config = @core.IndexedDbConfig(
    database=@core.IndexedDbName("deep-clone-json"),
    clock=clock.clock(),
    projection_stores=[@core.ProjectionStoreSpec(docs)],
  )
  let backend = @core.InMemoryIdbBackend::open(config)
  let engine = @core.IndexedDbEngine(backend~, config~)
  let writer = @core.IndexedDbInlineProjectionFn(
    keys_to_read=_ => [@core.IdbProjectionKey(store=docs, key="doc-1")],
    project=(events, snap) => {
      match snap.get(@core.IdbProjectionKey(store=docs, key="doc-1")) {
        Some(@core.IdbProjectionValue::Json(Object(obj))) => {
          obj["mutated"] = Json::boolean(true)
          raise @eventing.EventStoreError::StorageError(reason="force rollback")
        }
        _ =>
          [
            @core.IdbProjectionOp::Put(
              store=docs,
              key="doc-1",
              value=@core.IdbProjectionValue::Json(
                Json::object(
                  Map([
                    ("count", Json::number(events.length().to_double())),
                    ("items", Json::array([Json::string("a")])),
                  ]),
                ),
              ),
            ),
          ]
      }
    },
  )
  let engine = engine.with_inline_projection(writer)
  let es = engine.event_store()
  @testing.run_async_now(() => {
    let sid = @eventing.StreamId("doc-stream")
    let e1 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("dc-1"),
      event_type=@eventing.EventType("Created"),
      payload=@eventing.Payload::Json(@json.parse("{}")),
    )
    let _ = es.append(sid, @eventing.ExpectedVersion::NoStream, [e1])
    // Mutating returned read_projection JSON object must not alter stored state
    match engine.read_projection(docs, "doc-1") {
      Some(@core.IdbProjectionValue::Json(Object(obj))) =>
        obj["tampered"] = Json::boolean(true)
      _ => fail("expected JSON object")
    }
    // Second append mutates fetched snapshot object then raises -> must roll back cleanly
    let e2 = @eventing.ProposedEvent(
      event_id=@eventing.EventId("dc-2"),
      event_type=@eventing.EventType("Updated"),
      payload=@eventing.Payload::Json(@json.parse("{}")),
    )
    let mut rolled_back = false
    ignore(
      es.append(
        sid,
        @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
        [e2],
      ),
    ) catch {
      @eventing.EventStoreError::StorageError(reason="force rollback") =>
        rolled_back = true
      _ => ()
    }
    assert_true(rolled_back)
    let stored = engine.read_projection(docs, "doc-1")
    assert_eq(
      stored,
      Some(
        @core.IdbProjectionValue::Json(
          Json::object(
            Map([
              ("count", Json::number(1.0)),
              ("items", Json::array([Json::string("a")])),
            ]),
          ),
        ),
      ),
    )
  })
}
