///|
/// Integration checks for `PgCheckpointStore` against real PostgreSQL:
/// absent keys (`None`), explicit `Clock` timestamps on `updated_at`, overwrite upserts,
/// cross-key isolation, concurrent atomic upserts, and database CHECK constraint enforcement.
async fn verify_pg_checkpoint_store(pool : @eventing_postgres.PgPool) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_100_123L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_checkpoints"),
    table_prefix=@eventing_postgres.TablePrefix("cp_"),
  )
  let checkpoints = @eventing_postgres.PgCheckpointStore::open(pool~, config~)
  let proj_a = @eventing.ProjectionName("audit-summary")
  let proj_b = @eventing.ProjectionName("balance-ledger")

  // Absent keys return None.
  let absent_a = @eventing.CheckpointStore::load(checkpoints, proj_a)
  let absent_b = @eventing.CheckpointStore::load(checkpoints, proj_b)
  @expect.expect_all(s => {
    s.expect(absent_a).to_equal(None)
    s.expect(absent_b).to_equal(None)
  })

  // Initial save persists position and explicit Clock timestamp without affecting other keys.
  let t0 = clock.now().epoch_millis()
  @eventing.CheckpointStore::save(
    checkpoints,
    proj_a,
    @eventing.GlobalPosition(10L),
  )
  let after_a1 = @eventing.CheckpointStore::load(checkpoints, proj_a)
  let still_absent_b = @eventing.CheckpointStore::load(checkpoints, proj_b)
  @expect.expect_all(s => {
    s.expect(after_a1).to_equal(Some(@eventing.GlobalPosition(10L)))
    s.expect(still_absent_b).to_equal(None)
  })

  // Overwrite upsert updates both last_seq_id and updated_at from explicit Clock.
  clock.advance(4_567L)
  let t1 = clock.now().epoch_millis()
  @eventing.CheckpointStore::save(
    checkpoints,
    proj_a,
    @eventing.GlobalPosition(25L),
  )
  @eventing.CheckpointStore::save(
    checkpoints,
    proj_b,
    @eventing.GlobalPosition(7L),
  )
  let after_a2 = @eventing.CheckpointStore::load(checkpoints, proj_a)
  let after_b1 = @eventing.CheckpointStore::load(checkpoints, proj_b)
  @expect.expect_all(s => {
    s.expect(after_a2).to_equal(Some(@eventing.GlobalPosition(25L)))
    s.expect(after_b1).to_equal(Some(@eventing.GlobalPosition(7L)))
  })

  // Verify persisted updated_at timestamp matches explicit Clock t1 (not t0).
  let layout = checkpoints.layout()
  let ts_rows = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT last_seq_id, CAST(ROUND(EXTRACT(EPOCH FROM updated_at) * 1000) AS BIGINT) FROM " +
      layout.event_progression_table() +
      " WHERE projection_name = ",
    ).param(@eventing_postgres.PgParam::Text("audit-summary")),
  )
  @expect.expect(ts_rows.length()).to_equal(1)
  @expect.expect_all(s => {
    s.expect(ts_rows[0].int64(0)).to_equal(25L)
    s.expect(ts_rows[0].int64(1)).to_equal(t1)
    s.expect(ts_rows[0].int64(1) != t0).to_be_true()
  })

  // Concurrent atomic upserts on one ProjectionName all succeed without unique-violation errors.
  let race_proj = @eventing.ProjectionName("concurrent-checkpoint")
  let ok_count : Ref[Int32] = { val: 0, }
  let err_count : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for worker in 1..<=6 {
      group.spawn_bg(() => {
        try {
          @eventing.CheckpointStore::save(
            checkpoints,
            race_proj,
            @eventing.GlobalPosition(worker.to_int64() * 10L),
          )
          ok_count.val += 1
        } catch {
          _ => err_count.val += 1
        }
      })
    }
  })
  let final_race = @eventing.CheckpointStore::load(checkpoints, race_proj)
  @expect.expect_all(s => {
    s.expect(ok_count.val).to_equal(6)
    s.expect(err_count.val).to_equal(0)
    s.expect(final_race is Some(_)).to_be_true()
  })

  // Database CHECK constraint rejects non-positive last_seq_id values.
  let bad_cp_rejected = try {
    ignore(
      pool.execute(
        @eventing_postgres.PgQuery::from_sql(
          "INSERT INTO " +
          layout.event_progression_table() +
          " (projection_name, last_seq_id, updated_at) VALUES ('bad-cp', 0, now())",
        ),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  @expect.expect(bad_cp_rejected).to_be_true()
}

///|
/// Integration checks for `PgSnapshotStore` against real PostgreSQL:
/// absent keys (`None`), 3-way `payload_kind` (`'jsonb'`, `'json_raw'` for `\u0000`, `'binary'`),
/// overwrite upserts across payload-kind transitions, cross-stream isolation, and CHECK constraint
/// enforcement.
async fn verify_pg_snapshot_store(pool : @eventing_postgres.PgPool) -> Unit {
  let clock = @eventing_testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_200_456L),
  )
  let config = @eventing_postgres.PgStoreConfig(
    clock=clock.clock(),
    schema=@eventing_postgres.PgSchemaName("test_snapshots"),
    table_prefix=@eventing_postgres.TablePrefix("sn_"),
  )
  let snapshots = @eventing_postgres.PgSnapshotStore::open(pool~, config~)
  let stream_a = @eventing.StreamId("account-snap-pg-a")
  let stream_b = @eventing.StreamId("account-snap-pg-b")

  // Absent keys return None.
  let absent_a = @eventing.SnapshotStore::load(snapshots, stream_a)
  let absent_b = @eventing.SnapshotStore::load(snapshots, stream_b)
  @expect.expect_all(s => {
    s.expect(absent_a).to_equal(None)
    s.expect(absent_b).to_equal(None)
  })

  // 1. Standard JSON snapshot -> persisted as payload_kind = 'jsonb'.
  let snap_json = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(5L),
    schema_version=@eventing.SchemaVersion(1),
    payload=@eventing.Payload::Json({ "status": "open", "balance": 250 }),
    recorded_at=clock.now(),
  )
  @eventing.SnapshotStore::save(snapshots, snap_json)
  let loaded_json = @eventing.SnapshotStore::load(snapshots, stream_a)
  let still_absent_b = @eventing.SnapshotStore::load(snapshots, stream_b)
  @expect.expect_all(s => {
    s.expect(loaded_json).to_equal(Some(snap_json))
    s.expect(still_absent_b).to_equal(None)
  })

  let layout = snapshots.layout()
  let kind_rows_1 = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT payload_kind, data IS NOT NULL, data_binary IS NULL, content_type IS NULL FROM " +
      layout.snapshots_table() +
      " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text(stream_a.as_string())),
  )
  @expect.expect(kind_rows_1.length()).to_equal(1)
  @expect.expect_all(s => {
    s.expect(kind_rows_1[0].text(0)).to_equal("jsonb")
    s.expect(kind_rows_1[0].bool(1)).to_be_true()
    s.expect(kind_rows_1[0].bool(2)).to_be_true()
    s.expect(kind_rows_1[0].bool(3)).to_be_true()
  })

  // 2. Overwrite stream_a with Payload::Json containing \u0000 -> transitions cleanly to 'json_raw'.
  clock.advance(2_000L)
  let nul_map : Map[String, @json.Json] = Map([])
  nul_map["k\u{00}snap"] = @json.Json::string("before\u{00}after")
  let snap_nul = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(12L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Json(@json.Json::object(nul_map)),
    recorded_at=clock.now(),
  )
  @eventing.SnapshotStore::save(snapshots, snap_nul)
  let loaded_nul = @eventing.SnapshotStore::load(snapshots, stream_a)
  @expect.expect(loaded_nul).to_equal(Some(snap_nul))

  let kind_rows_2 = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT payload_kind, data IS NULL, data_binary IS NOT NULL, content_type IS NULL FROM " +
      layout.snapshots_table() +
      " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text(stream_a.as_string())),
  )
  @expect.expect(kind_rows_2.length()).to_equal(1)
  @expect.expect_all(s => {
    s.expect(kind_rows_2[0].text(0)).to_equal("json_raw")
    s.expect(kind_rows_2[0].bool(1)).to_be_true()
    s.expect(kind_rows_2[0].bool(2)).to_be_true()
    s.expect(kind_rows_2[0].bool(3)).to_be_true()
  })

  // 3. Overwrite stream_a with Payload::Binary and save independent stream_b -> cross-stream isolation.
  clock.advance(3_000L)
  let bin_bytes = Bytes::from_array([b'\x00', b'\x0A', b'\x7F', b'\xFF'])
  let snap_bin = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(18L),
    schema_version=@eventing.SchemaVersion(3),
    payload=@eventing.Payload::Binary(
      bin_bytes,
      content_type=@eventing.ContentType("application/octet-stream"),
    ),
    recorded_at=clock.now(),
  )
  let snap_b = @eventing.Snapshot(
    stream_id=stream_b,
    stream_version=@eventing.StreamVersion(4L),
    schema_version=@eventing.SchemaVersion(1),
    payload=@eventing.Payload::Json({ "status": "closed", "balance": 0 }),
    recorded_at=clock.now(),
  )
  @eventing.SnapshotStore::save(snapshots, snap_bin)
  @eventing.SnapshotStore::save(snapshots, snap_b)
  let loaded_bin = @eventing.SnapshotStore::load(snapshots, stream_a)
  let loaded_b = @eventing.SnapshotStore::load(snapshots, stream_b)
  @expect.expect_all(s => {
    s.expect(loaded_bin).to_equal(Some(snap_bin))
    s.expect(loaded_b).to_equal(Some(snap_b))
  })

  let kind_rows_3 = pool.query(
    @eventing_postgres.PgQuery::from_sql(
      "SELECT payload_kind, data IS NULL, data_binary IS NOT NULL, content_type FROM " +
      layout.snapshots_table() +
      " WHERE stream_id = ",
    ).param(@eventing_postgres.PgParam::Text(stream_a.as_string())),
  )
  @expect.expect(kind_rows_3.length()).to_equal(1)
  @expect.expect_all(s => {
    s.expect(kind_rows_3[0].text(0)).to_equal("binary")
    s.expect(kind_rows_3[0].bool(1)).to_be_true()
    s.expect(kind_rows_3[0].bool(2)).to_be_true()
    s.expect(kind_rows_3[0].text(3)).to_equal("application/octet-stream")
  })

  // 4. Transition back from 'binary' to 'jsonb' succeeds without violating the 3-way CHECK constraint.
  clock.advance(1_000L)
  let snap_back_json = @eventing.Snapshot(
    stream_id=stream_a,
    stream_version=@eventing.StreamVersion(20L),
    schema_version=@eventing.SchemaVersion(4),
    payload=@eventing.Payload::Json({ "status": "open", "balance": 900 }),
    recorded_at=clock.now(),
  )
  @eventing.SnapshotStore::save(snapshots, snap_back_json)
  let loaded_back = @eventing.SnapshotStore::load(snapshots, stream_a)
  let loaded_b_unchanged = @eventing.SnapshotStore::load(snapshots, stream_b)
  @expect.expect_all(s => {
    s.expect(loaded_back).to_equal(Some(snap_back_json))
    s.expect(loaded_b_unchanged).to_equal(Some(snap_b))
  })

  // 5. Database CHECK constraint rejects inconsistent payload_kind combinations on snapshots.
  let bad_snap_rejected = try {
    ignore(
      pool.execute(
        @eventing_postgres.PgQuery::from_sql(
          "INSERT INTO " +
          layout.snapshots_table() +
          " (stream_id, stream_version, schema_version, payload_kind, data, data_binary, content_type, recorded_at) " +
          "VALUES ('bad-snap', 1, 1, 'json_raw', '{}'::jsonb, decode('00', 'hex'), NULL, now())",
        ),
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  @expect.expect(bad_snap_rejected).to_be_true()
}

///|
/// Full shared Phase 1 `EventStore` Conformance Suite (`run_all_conformance_checks`) plus
/// real-PostgreSQL `PgCheckpointStore` and `PgSnapshotStore` integration tests backed by
/// `moonrockz/testcontainers-postgres` with per-case `PgSchemaName` isolation and Ryuk cleanup.
async test "PgEventStore, PgCheckpointStore, and PgSnapshotStore pass full Phase 1 conformance suite" {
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

      // Dedicated real-PostgreSQL CheckpointStore & SnapshotStore integration checks.
      verify_pg_checkpoint_store(pool) catch {
        err =>
          fail("verify_pg_checkpoint_store failed: \{@debug.to_string(err)}")
      }
      verify_pg_snapshot_store(pool) catch {
        err => fail("verify_pg_snapshot_store failed: \{@debug.to_string(err)}")
      }

      // Shared Phase 1 EventStore Conformance Suite across all 7 domains with per-case schema isolation.
      let created_count : Ref[Int32] = { val: 0, }
      let cleaned_count : Ref[Int32] = { val: 0, }
      let harness = @conformance.ConformanceHarness(create_fixture=() => {
        created_count.val += 1
        let schema = @eventing_postgres.PgSchemaName(
          "pg_conf_case_\{created_count.val}",
        )
        let clock = @eventing_testing.FakeClock(
          initial=@eventing.Timestamp(1_700_000_000_000L),
        )
        let config = @eventing_postgres.PgStoreConfig(
          clock=clock.clock(),
          schema~,
        )
        @eventing_postgres.PgSchemaBootstrap::ensure_schema(pool, config)
        @conformance.ConformanceFixture(
          event_store=@eventing_postgres.PgEventStore(pool~, config~),
          checkpoint_store=@eventing_postgres.PgCheckpointStore(pool~, config~),
          snapshot_store=@eventing_postgres.PgSnapshotStore(pool~, config~),
          clock~,
          cleanup=() => {
            ignore(
              pool.execute(
                @eventing_postgres.PgQuery::from_sql(
                  "DROP SCHEMA IF EXISTS " + schema.quoted() + " CASCADE",
                ),
              ),
            )
            cleaned_count.val += 1
          },
        )
      })
      @conformance.run_all_conformance_checks(harness) catch {
        err =>
          fail(
            "run_all_conformance_checks failed at case \{created_count.val}: \{@debug.to_string(err)}",
          )
      }
      @expect.expect_all(s => {
        s.expect(created_count.val).to_equal(7)
        s.expect(cleaned_count.val).to_equal(7)
      })
    })
  })
}
