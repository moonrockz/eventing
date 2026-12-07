///|
fn pg_proposed_json(
  event_id : String,
  event_type : String,
  amount : Int32,
  metadata~ : @eventing.EventMetadata = @eventing.EventMetadata::empty(),
) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(event_id),
    event_type=@eventing.EventType(event_type),
    payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
    metadata~,
  )
}

///|
fn make_pg_connection(
  info : @pg_container.PostgresConnection,
) -> @eventing_postgres.PgConnectionConfig raise {
  @eventing_postgres.PgConnectionConfig(
    host=info.host,
    port=info.port,
    user=info.user,
    password=info.password,
    database=info.database,
  )
}

///|
/// Scenario 1: Idempotent repeated and concurrent schema bootstrap preserves existing data and
/// enforces the 3-way `payload_kind` CHECK constraint at the database layer.
async fn verify_idempotent_bootstrap(pool : @eventing_postgres.PgPool) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_bootstrap"),
    table_prefix=@eventing_postgres.TablePrefix("evt_"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let stream = @eventing.StreamId("boot-1")
  let st = @eventing.StreamType("account")
  ignore(
    @eventing.EventStore::append(
      store,
      stream,
      @eventing.ExpectedVersion::NoStream,
      [pg_proposed_json("boot-e1", "account.opened.v1", 100)],
      stream_type=Some(st),
    ),
  )
  // Repeated sequential bootstrap succeeds without losing rows.
  @eventing_postgres.PgSchemaBootstrap::ensure_schema(pool, config)
  // Concurrent bootstrap across 4 tasks serialized by pg_advisory_xact_lock succeeds cleanly.
  @async.with_task_group(group => {
    for _ in 0..<4 {
      group.spawn_bg(() => {
        @eventing_postgres.PgSchemaBootstrap::ensure_schema(pool, config)
      })
    }
  })
  let after = @eventing.EventStore::read_stream(
    store,
    stream,
    options=@eventing.ReadStreamOptions(),
  )
  @expect.expect_all(s => {
    s.expect(after.length()).to_equal(1)
    s.expect(after[0].event_id().as_string()).to_equal("boot-e1")
    s.expect(after[0].stream_type()).to_equal(Some(st))
  })
  // Database CHECK constraint rejects inconsistent payload_kind combinations.
  let layout = store.layout()
  let bad_insert = @eventing_postgres.PgQuery::from_sql(
    "INSERT INTO " +
    layout.events_table() +
    " (event_id, stream_id, stream_version, event_type, schema_version, payload_kind, data, data_binary, content_type, metadata, timestamp) " +
    "VALUES ('bad-check', 'boot-1', 2, 'bad.v1', 1, 'jsonb', NULL, decode('00', 'hex'), NULL, '{}'::jsonb, now())",
  )
  let rejected = try {
    ignore(pool.execute(bad_insert))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  @expect.expect(rejected).to_be_true()

  // Simulate a schema previously initialized with the legacy 6-column append_events signature
  // (missing out_stream_type) and verify ensure_schema migrates cleanly while preserving data.
  ignore(
    pool.execute(
      @eventing_postgres.PgQuery::from_sql(
        layout.drop_append_events_function_sql(),
      ),
    ),
  )
  let legacy_fn_sql = "CREATE FUNCTION " +
    layout.append_events_function() +
    "(TEXT, TEXT, TEXT, BIGINT, BIGINT, TEXT[], TEXT[], INTEGER[], TEXT[], JSONB[], BYTEA[], TEXT[], TEXT[], TEXT[], JSONB[], BYTEA[], TEXT) " +
    "RETURNS TABLE (status TEXT, actual_version BIGINT, colliding_event_id TEXT, out_seq_id BIGINT, out_stream_version BIGINT, out_recorded_at_ms BIGINT) " +
    "LANGUAGE plpgsql AS $legacy$ BEGIN RETURN QUERY SELECT 'ok'::TEXT, NULL::BIGINT, NULL::TEXT, NULL::BIGINT, NULL::BIGINT, NULL::BIGINT; END; $legacy$"
  ignore(pool.execute(@eventing_postgres.PgQuery::from_sql(legacy_fn_sql)))
  @eventing_postgres.PgSchemaBootstrap::ensure_schema(pool, config)
  let post_upgrade = @eventing.EventStore::append(
    store,
    stream,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
    [pg_proposed_json("boot-e2", "account.deposited.v1", 25)],
    stream_type=None,
  )
  @expect.expect_all(s => {
    s
    .expect(post_upgrade.next_expected_version())
    .to_equal(Some(@eventing.StreamVersion(2L)))
    s.expect(post_upgrade.recorded_events()[0].stream_type()).to_equal(Some(st))
  })
}

///|
/// Scenario 2: Optimistic concurrency plus real concurrent `NoStream`, `Exact(v)`, and
/// `ExpectedVersion::Any` first-append races.
async fn verify_occ_and_concurrent_races(
  pool : @eventing_postgres.PgPool,
) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_010_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_occ_races"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")

  // Empty batch on absent stream does not create stream or consume BIGSERIAL seq_id.
  let s_empty = @eventing.StreamId("occ-empty")
  let empty_absent = @eventing.EventStore::append(
    store,
    s_empty,
    @eventing.ExpectedVersion::NoStream,
    [],
    stream_type=Some(account_type),
  )
  @expect.expect_all(s => {
    s.expect(empty_absent.next_expected_version()).to_equal(None)
    s.expect(empty_absent.last_global_position()).to_equal(None)
    s.expect(empty_absent.recorded_events().length()).to_equal(0)
  })
  @expect.expect(@eventing.EventStore::stream_version(store, s_empty)).to_equal(
    None,
  )

  // First real event gets seq_id = 1 (proving empty batch did not consume BIGSERIAL).
  let r1 = @eventing.EventStore::append(
    store,
    s_empty,
    @eventing.ExpectedVersion::NoStream,
    [pg_proposed_json("occ-seq-1", "account.opened.v1", 50)],
    stream_type=Some(account_type),
  )
  @expect.expect(r1.last_global_position()).to_equal(
    Some(@eventing.GlobalPosition(1L)),
  )

  // Empty batch on existing stream preserves version and last_global_position without advancing seq_id.
  let empty_existing = @eventing.EventStore::append(
    store,
    s_empty,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
    [],
    stream_type=None,
  )
  @expect.expect_all(s => {
    s
    .expect(empty_existing.next_expected_version())
    .to_equal(Some(@eventing.StreamVersion(1L)))
    s
    .expect(empty_existing.last_global_position())
    .to_equal(Some(@eventing.GlobalPosition(1L)))
    s.expect(empty_existing.recorded_events().length()).to_equal(0)
  })

  // Omitting stream_type on existing stream inherits StreamType; conflicting StreamType raises InvalidStream.
  let r2 = @eventing.EventStore::append(
    store,
    s_empty,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
    [pg_proposed_json("occ-seq-2", "account.deposited.v1", 25)],
    stream_type=None,
  )
  @expect.expect_all(s => {
    s.expect(r2.recorded_events()[0].stream_type()).to_equal(Some(account_type))
    s
    .expect(r2.last_global_position())
    .to_equal(Some(@eventing.GlobalPosition(2L)))
  })
  let bad_type = try {
    ignore(
      @eventing.EventStore::append(
        store,
        s_empty,
        @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
        [pg_proposed_json("occ-bad-type", "account.deposited.v1", 1)],
        stream_type=Some(order_type),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::InvalidStream(stream_id~, ..) =>
      stream_id == s_empty
    _ => false
  }
  @expect.expect(bad_type).to_be_true()

  // Concurrent NoStream first-append race: 6 workers compete; exactly 1 wins and 5 get ConcurrencyConflict.
  let ns_stream = @eventing.StreamId("race-nostream")
  let ns_wins : Ref[Int32] = { val: 0, }
  let ns_conflicts : Ref[Int32] = { val: 0, }
  let ns_other_errs : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for worker in 0..<6 {
      group.spawn_bg(() => {
        try {
          ignore(
            @eventing.EventStore::append(
              store,
              ns_stream,
              @eventing.ExpectedVersion::NoStream,
              [pg_proposed_json("ns-w-\{worker}", "account.opened.v1", worker)],
              stream_type=Some(account_type),
            ),
          )
          ns_wins.val += 1
        } catch {
          @eventing.EventStoreError::ConcurrencyConflict(
            stream_id~,
            expected=NoStream,
            actual=Some(_),
          ) => if stream_id == ns_stream { ns_conflicts.val += 1 }
          _ => ns_other_errs.val += 1
        }
      })
    }
  })
  @expect.expect_all(s => {
    s.expect(ns_wins.val).to_equal(1)
    s.expect(ns_conflicts.val).to_equal(5)
    s.expect(ns_other_errs.val).to_equal(0)
  })
  @expect.expect(@eventing.EventStore::stream_version(store, ns_stream)).to_equal(
    Some(@eventing.StreamVersion(1L)),
  )

  // Concurrent Exact(1) race: 6 workers compete with 2-event batches; exactly 1 commits versions 2..3.
  let ex_wins : Ref[Int32] = { val: 0, }
  let ex_conflicts : Ref[Int32] = { val: 0, }
  let ex_other_errs : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for worker in 0..<6 {
      group.spawn_bg(() => {
        try {
          let res = @eventing.EventStore::append(
            store,
            ns_stream,
            @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(1L)),
            [
              pg_proposed_json(
                "ex-w-\{worker}-a",
                "account.deposited.v1",
                worker,
              ),
              pg_proposed_json(
                "ex-w-\{worker}-b",
                "account.deposited.v1",
                worker + 10,
              ),
            ],
            stream_type=Some(account_type),
          )
          if res.recorded_events().length() == 2 &&
            res.recorded_events()[0].stream_version() ==
            @eventing.StreamVersion(2L) &&
            res.recorded_events()[1].stream_version() ==
            @eventing.StreamVersion(3L) {
            ex_wins.val += 1
          } else {
            ex_other_errs.val += 1
          }
        } catch {
          @eventing.EventStoreError::ConcurrencyConflict(stream_id~, ..) =>
            if stream_id == ns_stream {
              ex_conflicts.val += 1
            } else {
              ex_other_errs.val += 1
            }
          _ => ex_other_errs.val += 1
        }
      })
    }
  })
  @expect.expect_all(s => {
    s.expect(ex_wins.val).to_equal(1)
    s.expect(ex_conflicts.val).to_equal(5)
    s.expect(ex_other_errs.val).to_equal(0)
  })
  @expect.expect(@eventing.EventStore::stream_version(store, ns_stream)).to_equal(
    Some(@eventing.StreamVersion(3L)),
  )

  // Concurrent ExpectedVersion::Any first-append race on an absent stream:
  // 6 workers each append a 2-event batch; ALL 6 succeed atomically with consecutive versions and
  // zero ConcurrencyConflict errors!
  let any_stream = @eventing.StreamId("race-any-first")
  let any_wins : Ref[Int32] = { val: 0, }
  let any_conflicts : Ref[Int32] = { val: 0, }
  let any_other_errs : Ref[Int32] = { val: 0, }
  let batch_pairs : Array[(Int64, Int64)] = []
  @async.with_task_group(group => {
    for worker in 0..<6 {
      group.spawn_bg(() => {
        try {
          let res = @eventing.EventStore::append(
            store,
            any_stream,
            @eventing.ExpectedVersion::Any,
            [
              pg_proposed_json("any-w-\{worker}-1", "account.deposited.v1", 1),
              pg_proposed_json("any-w-\{worker}-2", "account.deposited.v1", 2),
            ],
            stream_type=Some(account_type),
          )
          let rec = res.recorded_events()
          if rec.length() == 2 {
            batch_pairs.push(
              (
                rec[0].stream_version().to_int64(),
                rec[1].stream_version().to_int64(),
              ),
            )
            any_wins.val += 1
          } else {
            any_other_errs.val += 1
          }
        } catch {
          @eventing.EventStoreError::ConcurrencyConflict(_) =>
            any_conflicts.val += 1
          _ => any_other_errs.val += 1
        }
      })
    }
  })
  @expect.expect_all(s => {
    s.expect(any_wins.val).to_equal(6)
    s.expect(any_conflicts.val).to_equal(0)
    s.expect(any_other_errs.val).to_equal(0)
    s.expect(batch_pairs.length()).to_equal(6)
  })
  // Every 2-event batch received consecutive stream versions (v, v + 1).
  for pair in batch_pairs {
    let (first_v, second_v) = pair
    @expect.expect(second_v).to_equal(first_v + 1L)
  }
  let any_events = @eventing.EventStore::read_stream(
    store,
    any_stream,
    options=@eventing.ReadStreamOptions(),
  )
  @expect.expect(any_events.length()).to_equal(12)
  for i in 0..<12 {
    @expect.expect(any_events[i].stream_version()).to_equal(
      @eventing.StreamVersion((i + 1).to_int64()),
    )
  }
}

///|
/// Scenario 3: `EventId` idempotent retries (at `NoStream` and `Exact(v)` after later commits),
/// intra-batch duplicate rejection, cross-stream duplicate rejection, and concurrent same-EventId
/// race normalization.
async fn verify_idempotency_and_duplicates(
  pool : @eventing_postgres.PgPool,
) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_020_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_idempotency"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let stream_a = @eventing.StreamId("idem-a")
  let stream_b = @eventing.StreamId("idem-b")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")

  // Intra-batch duplicate rejects before persisting anything.
  let intra_dup = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream_a,
        @eventing.ExpectedVersion::NoStream,
        [
          pg_proposed_json("dup-batch", "account.opened.v1", 10),
          pg_proposed_json("dup-batch", "account.deposited.v1", 20),
        ],
        stream_type=Some(account_type),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) =>
      stream_id == stream_a && event_id == @eventing.EventId("dup-batch")
    _ => false
  }
  @expect.expect(intra_dup).to_be_true()
  @expect.expect(@eventing.EventStore::stream_version(store, stream_a)).to_equal(
    None,
  )

  // Initial NoStream commit + idempotent retry after clock advances.
  let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
    pg_proposed_json("idem-1", "account.opened.v1", 100),
    pg_proposed_json("idem-2", "account.deposited.v1", 50),
  ]
  let first = @eventing.EventStore::append(
    store,
    stream_a,
    @eventing.ExpectedVersion::NoStream,
    batch1,
    stream_type=Some(account_type),
  )
  clock.advance(5_000L)
  let retry1 = @eventing.EventStore::append(
    store,
    stream_a,
    @eventing.ExpectedVersion::NoStream,
    batch1,
    stream_type=Some(account_type),
  )
  @expect.expect(retry1).to_equal(first)

  // Commit batch2 at Exact(2) and batch3 at Exact(4); retry batch2 at Exact(2) with stream_type=None.
  let batch2 : ReadOnlyArray[@eventing.ProposedEvent] = [
    pg_proposed_json("idem-3", "account.deposited.v1", 20),
    pg_proposed_json("idem-4", "account.deposited.v1", 30),
  ]
  let second = @eventing.EventStore::append(
    store,
    stream_a,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
    batch2,
    stream_type=Some(account_type),
  )
  clock.advance(3_000L)
  ignore(
    @eventing.EventStore::append(
      store,
      stream_a,
      @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(4L)),
      [pg_proposed_json("idem-5", "account.deposited.v1", 10)],
      stream_type=Some(account_type),
    ),
  )
  let retry2 = @eventing.EventStore::append(
    store,
    stream_a,
    @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
    batch2,
    stream_type=None,
  )
  @expect.expect(retry2).to_equal(second)

  // Idempotent retry with conflicting StreamType raises InvalidStream.
  let retry_bad_type = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream_a,
        @eventing.ExpectedVersion::NoStream,
        batch1,
        stream_type=Some(order_type),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::InvalidStream(stream_id~, ..) =>
      stream_id == stream_a
    _ => false
  }
  @expect.expect(retry_bad_type).to_be_true()

  // Cross-stream reuse of committed EventId raises DuplicateEventId and keeps stream_b absent.
  let cross_dup = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream_b,
        @eventing.ExpectedVersion::NoStream,
        [pg_proposed_json("idem-1", "account.opened.v1", 999)],
        stream_type=Some(account_type),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) =>
      stream_id == stream_b && event_id == @eventing.EventId("idem-1")
    _ => false
  }
  @expect.expect(cross_dup).to_be_true()
  @expect.expect(@eventing.EventStore::stream_version(store, stream_b)).to_equal(
    None,
  )

  // Concurrent cross-stream race using the identical EventId: exactly 1 succeeds and 1 gets DuplicateEventId.
  let race_s1 = @eventing.StreamId("dup-race-1")
  let race_s2 = @eventing.StreamId("dup-race-2")
  let dup_wins : Ref[Int32] = { val: 0, }
  let dup_rejects : Ref[Int32] = { val: 0, }
  let dup_other : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for target in [race_s1, race_s2] {
      group.spawn_bg(() => {
        try {
          ignore(
            @eventing.EventStore::append(
              store,
              target,
              @eventing.ExpectedVersion::NoStream,
              [pg_proposed_json("shared-global-id", "account.opened.v1", 1)],
              stream_type=Some(account_type),
            ),
          )
          dup_wins.val += 1
        } catch {
          @eventing.EventStoreError::DuplicateEventId(event_id~, ..) =>
            if event_id == @eventing.EventId("shared-global-id") {
              dup_rejects.val += 1
            } else {
              dup_other.val += 1
            }
          _ => dup_other.val += 1
        }
      })
    }
  })
  @expect.expect_all(s => {
    s.expect(dup_wins.val).to_equal(1)
    s.expect(dup_rejects.val).to_equal(1)
    s.expect(dup_other.val).to_equal(0)
  })
}

///|
/// Scenario 4: Lossless `jsonb`, `'json_raw'` (`\u0000`), and `binary` payloads, `EventMetadata`
/// (including `\u0000` fallback), exact `Clock` timestamps, `Forward`/`Backward` stream reads, and
/// real PostgreSQL JSONB `?`, `?|`, and `?&` metadata queries.
async fn verify_payloads_reads_and_jsonb_queries(
  pool : @eventing_postgres.PgPool,
) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_030_456L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_payloads_jsonb"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let stream = @eventing.StreamId("account-42")
  let account_type = @eventing.StreamType("account")
  let t0 = clock.now()
  let corr = @eventing.CorrelationId("corr-42")
  let caus = @eventing.CausationId("caus-99")
  let meta_normal = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(corr))
    .with_causation_id(Some(caus))
    .with_custom("tenant", "acme")
    .with_custom("region", "us-central")
  let meta_nul = @eventing.EventMetadata::empty().with_custom(
    "raw\u{00}key", "val\u{00}zero",
  )
  let json_normal : @json.Json = {
    "owner": "Ada 🎉",
    "balance": 250,
    "literal_escape": "\\u0000",
  }
  let nul_key_map : Map[String, @json.Json] = Map([])
  nul_key_map["k\u{00}1"] = @json.Json::string("before\u{00}after")
  let json_with_nul = @json.Json::object(nul_key_map)
  let bin_bytes = Bytes::from_array([b'\x00', b'\x01', b'\x7F', b'\xFF'])
  let bin_ct = @eventing.ContentType("application/octet-stream")
  let schema_v2 = @eventing.SchemaVersion(2)
  ignore(
    @eventing.EventStore::append(
      store,
      stream,
      @eventing.ExpectedVersion::NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("pay-1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json(json_normal),
          metadata=meta_normal,
        ),
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("pay-2"),
          event_type=@eventing.EventType("account.note.v1"),
          payload=@eventing.Payload::Json(json_with_nul),
          metadata=meta_nul,
        ),
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("pay-3"),
          event_type=@eventing.EventType("account.blob.v2"),
          schema_version=schema_v2,
          payload=@eventing.Payload::Binary(bin_bytes, content_type=bin_ct),
          metadata=@eventing.EventMetadata::empty().with_custom("region", "eu"),
        ),
      ],
      stream_type=Some(account_type),
    ),
  )

  // Verify persisted payload_kind column values directly in PostgreSQL.
  let layout = store.layout()
  let kind_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT event_id, payload_kind FROM " +
      layout.events_table() +
      " WHERE stream_id = ",
    )
    .param(@eventing_postgres.PgParam::Text("account-42"))
    .sql(" ORDER BY stream_version ASC"),
  )
  @expect.expect(kind_rows.length()).to_equal(3)
  @expect.expect_all(s => {
    s.expect(kind_rows[0].text(1)).to_equal("jsonb")
    s.expect(kind_rows[1].text(1)).to_equal("json_raw")
    s.expect(kind_rows[2].text(1)).to_equal("binary")
  })

  // Forward and Backward reads return lossless payloads, metadata, schema_version, and timestamps.
  let fwd = @eventing.EventStore::read_stream(
    store,
    stream,
    options=@eventing.ReadStreamOptions(),
  )
  @expect.expect(fwd.length()).to_equal(3)
  @expect.expect_all(s => {
    s.expect(fwd[0].data()).to_equal(@eventing.Payload::Json(json_normal))
    s.expect(fwd[0].metadata()).to_equal(meta_normal)
    s.expect(fwd[0].recorded_at()).to_equal(t0)
    s.expect(fwd[1].data()).to_equal(@eventing.Payload::Json(json_with_nul))
    s.expect(fwd[1].metadata()).to_equal(meta_nul)
    s
    .expect(fwd[2].data())
    .to_equal(@eventing.Payload::Binary(bin_bytes, content_type=bin_ct))
    s.expect(fwd[2].schema_version()).to_equal(schema_v2)
  })
  let bwd = @eventing.EventStore::read_stream(
    store,
    stream,
    options=@eventing.ReadStreamOptions(
      from_version=@eventing.StreamVersion(2L),
      direction=Backward,
      batch_size=@eventing.BatchSize(2),
    ),
  )
  @expect.expect(bwd.map(e => e.event_id().as_string())).to_equal([
    "pay-2", "pay-1",
  ])

  // Real PostgreSQL JSONB ?, ?|, and ?& queries (both 0-param and parameterized $1) via PgQuery.
  let q_exists_param = @eventing_postgres.PgQuery::from_sql(
      "SELECT event_id FROM " + layout.events_table() + " WHERE metadata ? ",
    )
    .param(@eventing_postgres.PgParam::Text("tenant"))
    .sql(" ORDER BY seq_id ASC")
  let r_exists_param = pool.query(q_exists_param)
  @expect.expect(r_exists_param.length()).to_equal(1)
  @expect.expect(r_exists_param[0].text(0)).to_equal("pay-1")

  let q_exists_zero = @eventing_postgres.PgQuery::from_sql(
    "SELECT event_id FROM " +
    layout.events_table() +
    " WHERE metadata ? 'region' ORDER BY seq_id ASC",
  )
  let r_exists_zero = pool.query(q_exists_zero)
  @expect.expect(r_exists_zero.length()).to_equal(2)
  @expect.expect_all(s => {
    s.expect(r_exists_zero[0].text(0)).to_equal("pay-1")
    s.expect(r_exists_zero[1].text(0)).to_equal("pay-3")
  })

  let q_any_key = @eventing_postgres.PgQuery::from_sql(
      "SELECT event_id FROM " + layout.events_table() + " WHERE metadata ?| ",
    )
    .param(
      @eventing_postgres.PgParam::Array([
        @eventing_postgres.PgParam::Text("tenant"),
        @eventing_postgres.PgParam::Text("region"),
      ]),
    )
    .sql(" ORDER BY seq_id ASC")
  let r_any_key = pool.query(q_any_key)
  @expect.expect(r_any_key.length()).to_equal(2)

  let q_all_keys = @eventing_postgres.PgQuery::from_sql(
      "SELECT event_id FROM " + layout.events_table() + " WHERE metadata ?& ",
    )
    .param(
      @eventing_postgres.PgParam::Array([
        @eventing_postgres.PgParam::Text("tenant"),
        @eventing_postgres.PgParam::Text("region"),
      ]),
    )
    .sql(" ORDER BY seq_id ASC")
  let r_all_keys = pool.query(q_all_keys)
  @expect.expect(r_all_keys.length()).to_equal(1)
  @expect.expect(r_all_keys[0].text(0)).to_equal("pay-1")
}

///|
/// Scenario 5: Global log `read_all` ordering, `after_position` cursor pagination, and `StreamType`
/// filtering across interleaved typed and untyped streams.
async fn verify_read_all_and_stream_type_filtering(
  pool : @eventing_postgres.PgPool,
) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_040_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_read_all"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let account_type = @eventing.StreamType("account")
  let ledger_type = @eventing.StreamType("ledger")
  ignore(
    @eventing.EventStore::append(
      store,
      @eventing.StreamId("acc-1"),
      @eventing.ExpectedVersion::NoStream,
      [pg_proposed_json("ra-1", "account.opened.v1", 100)],
      stream_type=Some(account_type),
    ),
  )
  ignore(
    @eventing.EventStore::append(
      store,
      @eventing.StreamId("led-1"),
      @eventing.ExpectedVersion::NoStream,
      [pg_proposed_json("ra-2", "ledger.posted.v1", 100)],
      stream_type=Some(ledger_type),
    ),
  )
  ignore(
    @eventing.EventStore::append(
      store,
      @eventing.StreamId("audit-1"),
      @eventing.ExpectedVersion::NoStream,
      [pg_proposed_json("ra-3", "audit.logged.v1", 1)],
      stream_type=None,
    ),
  )
  ignore(
    @eventing.EventStore::append(
      store,
      @eventing.StreamId("acc-2"),
      @eventing.ExpectedVersion::NoStream,
      [
        pg_proposed_json("ra-4", "account.opened.v1", 200),
        pg_proposed_json("ra-5", "account.deposited.v1", 50),
      ],
      stream_type=Some(account_type),
    ),
  )
  let bs2 = @eventing.BatchSize(2)
  let p1 = @eventing.EventStore::read_all(
    store,
    options=@eventing.ReadAllOptions(stream_type=account_type, batch_size=bs2),
  )
  let p2 = @eventing.EventStore::read_all(
    store,
    options=@eventing.ReadAllOptions(
      after_position=p1[p1.length() - 1].global_position(),
      stream_type=account_type,
      batch_size=bs2,
    ),
  )
  let p3 = @eventing.EventStore::read_all(
    store,
    options=@eventing.ReadAllOptions(
      after_position=p2[p2.length() - 1].global_position(),
      stream_type=account_type,
      batch_size=bs2,
    ),
  )
  @expect.expect_all(s => {
    s.expect(p1.map(e => e.event_id().as_string())).to_equal(["ra-1", "ra-4"])
    s.expect(p2.map(e => e.event_id().as_string())).to_equal(["ra-5"])
    s.expect(p3.length()).to_equal(0)
    s.expect(p1[0].global_position() < p1[1].global_position()).to_be_true()
    s.expect(p1[1].global_position() < p2[0].global_position()).to_be_true()
  })
}

///|
/// Scenario 6: Stream archiving rejects subsequent appends with `InvalidStream` while keeping
/// history readable and rejecting archiving of absent streams.
async fn verify_stream_archiving(pool : @eventing_postgres.PgPool) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_050_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_archiving"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let absent = @eventing.StreamId("arch-absent")
  let absent_err = try {
    store.archive_stream(absent)
    false
  } catch {
    @eventing.EventStoreError::InvalidStream(stream_id~, ..) =>
      stream_id == absent
    _ => false
  }
  @expect.expect(absent_err).to_be_true()

  let stream = @eventing.StreamId("arch-1")
  let account_type = @eventing.StreamType("account")
  ignore(
    @eventing.EventStore::append(
      store,
      stream,
      @eventing.ExpectedVersion::NoStream,
      [
        pg_proposed_json("arch-e1", "account.opened.v1", 100),
        pg_proposed_json("arch-e2", "account.closed.v1", 0),
      ],
      stream_type=Some(account_type),
    ),
  )
  @expect.expect(store.is_stream_archived(stream)).to_be_false()
  store.archive_stream(stream)
  @expect.expect(store.is_stream_archived(stream)).to_be_true()
  // Archiving again is idempotent.
  store.archive_stream(stream)

  // Appending to an archived stream fails with InvalidStream without writing rows.
  let append_archived = try {
    ignore(
      @eventing.EventStore::append(
        store,
        stream,
        @eventing.ExpectedVersion::Any,
        [pg_proposed_json("arch-e3", "account.deposited.v1", 5)],
        stream_type=Some(account_type),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::InvalidStream(stream_id~, ..) =>
      stream_id == stream
    _ => false
  }
  @expect.expect(append_archived).to_be_true()

  // Historical events and stream_version remain readable.
  let history = @eventing.EventStore::read_stream(
    store,
    stream,
    options=@eventing.ReadStreamOptions(),
  )
  @expect.expect_all(s => {
    s.expect(history.length()).to_equal(2)
    s.expect(history[0].event_id().as_string()).to_equal("arch-e1")
    s.expect(history[1].event_id().as_string()).to_equal("arch-e2")
  })
  @expect.expect(@eventing.EventStore::stream_version(store, stream)).to_equal(
    Some(@eventing.StreamVersion(2L)),
  )
}

///|
/// Scenario 7: Real PostgreSQL `SQLSTATE 23505` shape and `PgTxContext::CallerOwnedTxSavepoint`
/// recovery inside a `BEGIN ... COMMIT` transaction without triggering `SQLSTATE 25P02`.
async fn verify_savepoint_23505_recovery(
  info : @pg_container.PostgresConnection,
  pool : @eventing_postgres.PgPool,
) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_060_000L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_savepoint_23505"),
  )
  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let stream = @eventing.StreamId("sp-1")
  ignore(
    @eventing.EventStore::append(
      store,
      stream,
      @eventing.ExpectedVersion::NoStream,
      [pg_proposed_json("sp-e1", "account.opened.v1", 10)],
      stream_type=None,
    ),
  )
  let conn = @moonpostgres.PgConn::connect(
    info.host,
    info.port,
    info.user,
    info.password,
    info.database,
  )
  defer @async.protect_from_cancel(() => conn.close())
  let layout = store.layout()
  let ctx = @eventing_postgres.PgTxContext::CallerOwnedTxSavepoint
  conn.begin()
  for stmt in ctx.before_attempt_sql() {
    ignore(conn.execute(stmt, []))
  }
  let dup_insert_sql = "INSERT INTO " +
    layout.events_table() +
    " (event_id, stream_id, stream_version, event_type, schema_version, payload_kind, data, metadata, timestamp) " +
    "VALUES ('sp-e1', 'sp-1', 2, 'account.opened.v1', 1, 'jsonb', '{}'::jsonb, '{}'::jsonb, now())"
  let mut saw_exact_23505 = false
  try ignore(conn.execute(dup_insert_sql, [])) catch {
    err =>
      match err {
        @moonpostgres.DbError::Server(detail) => {
          @expect.expect_all(s => {
            s.expect(detail.sqlstate).to_equal(Some("23505"))
            s.expect(detail.code).to_equal(None)
            s
            .expect(@eventing_postgres.classify_db_error(err))
            .to_equal(Some(@eventing_postgres.PgErrorClass::UniqueViolation))
          })
          saw_exact_23505 = true
        }
        other => fail("unexpected error on duplicate insert: \{other}")
      }
  } noraise {
    _ => fail("expected SQLSTATE 23505 on duplicate event_id insert")
  }
  @expect.expect(saw_exact_23505).to_be_true()
  // Recover via savepoint SQL plan; outer transaction must stay healthy (zero 25P02).
  for stmt in ctx.on_error_recovery_sql() {
    ignore(conn.execute(stmt, []))
  }
  let check_rows = conn.query(
    "SELECT version FROM " +
    layout.streams_table() +
    " WHERE stream_id = $1::text",
    [@moonpostgres.Value::Text("sp-1")],
  )
  @expect.expect(check_rows.length()).to_equal(1)
  @expect.expect(check_rows[0].int64(0)).to_equal(1L)
  conn.commit()
}

///|
/// Scenario 8: Cancelling a suspended query releases its pool permit and closes the interrupted
/// connection cleanly without leaking permits or corrupting subsequent queries on a size-1 pool.
async fn verify_pool_cancellation_no_leak(
  conn_cfg : @eventing_postgres.PgConnectionConfig,
) -> Unit {
  let tiny_pool_cfg = @eventing_postgres.PoolConfig(
    min_connections=0,
    max_connections=1,
    acquire_timeout=@eventing_postgres.DurationMillis(2_000L),
  )
  let tiny_pool = @eventing_postgres.PgPool(
    connection=conn_cfg,
    pool=tiny_pool_cfg,
  )
  defer @async.protect_from_cancel(() => tiny_pool.close())
  // Suspend on pg_sleep(5) and cancel after 100ms.
  let cancelled : Bool? = @async.with_timeout_opt(100, () => {
    ignore(
      tiny_pool.query(
        @eventing_postgres.PgQuery::from_sql("SELECT pg_sleep(5)"),
      ),
    )
    true
  })
  @expect.expect(cancelled).to_equal(None)
  @expect.expect(tiny_pool.in_use_count()).to_equal(0)
  // Immediate follow-up query on the same max_connections=1 pool succeeds cleanly.
  let rows = tiny_pool.query(
    @eventing_postgres.PgQuery::from_sql("SELECT 42 AS answer"),
  )
  @expect.expect(rows.length()).to_equal(1)
  @expect.expect(rows[0].int(0)).to_equal(42)
}

///|
async test "PgEventStore end-to-end integration against live PostgreSQL" {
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
      verify_idempotent_bootstrap(pool)
      verify_occ_and_concurrent_races(pool)
      verify_idempotency_and_duplicates(pool)
      verify_payloads_reads_and_jsonb_queries(pool)
      verify_read_all_and_stream_type_filtering(pool)
      verify_stream_archiving(pool)
      verify_savepoint_23505_recovery(info, pool)
      verify_pool_cancellation_no_leak(conn_cfg)
    })
  })
}
