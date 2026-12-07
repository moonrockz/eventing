# moonrockz/eventing-postgres

Marten-inspired PostgreSQL storage and async coordination adapter for `moonrockz/eventing`.

## Package layout and target boundaries

- `moonrockz/eventing-postgres/sql` — pure four-target (`wasm`, `wasm-gc`, `js`, and `native`)
  configuration smart constructors, Marten-inspired DDL generation, JSONB `?` operator escaping,
  structured `SQLSTATE` classification, notification parsing, and `SequenceGapTracker`.
- `moonrockz/eventing-postgres` — asynchronous PostgreSQL driver package gated to
  `supported_targets = "+native+wasm"` so `wasm-gc` and `js` stay isolated from
  `moonbitlang/async` and `moonbitstack/moondb/apool`.

Provides:

- `PgPool` and `PgSchemaBootstrap` (idempotent DDL guarded by `pg_advisory_xact_lock`).
- `PgEventStore`, `PgCheckpointStore`, and `PgSnapshotStore` implementing the Phase 1
  `moonrockz/eventing` `EventStore`, `CheckpointStore`, and `SnapshotStore` traits.
- `PgTx` and `PgInlineProjection` for transactional read-model updates inside the `append` commit.
- `PgNotificationListener` over a dedicated standalone `PgConn` (never multiplexed with `PgPool`).
- `GapAwareCatchUp` combining `read_all`, `pg_current_snapshot()`, `SequenceGapTracker`, and
  `CheckpointStore`.
- `PgLeaderCoordinator` and typestate `PgLeaderLease` over a dedicated session `PgConn` using
  `pg_try_advisory_lock`, `verify_held`, and `pg_advisory_unlock`.

## Store, inline projection, catch-up, and leader configuration

```mbt check
///|
async test "configure PgPool, PgEventStore with inline projection, GapAwareCatchUp, and PgLeaderCoordinator" {
  let conn_cfg = @eventing_postgres.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    password="",
    database="banking",
  )
  let fixed_time = @eventing.Timestamp(1_700_000_000_000L)
  let clock = @eventing.Clock(() => fixed_time)
  let schema = @eventing_postgres.PgSchemaName("banking")
  let channel = @eventing_postgres.PgChannelName("banking_events")
  let config = @eventing_postgres.PgStoreConfig(
    clock~,
    schema~,
    notify_channel=Some(channel),
    pool=@eventing_postgres.PoolConfig(
      min_connections=0,
      max_connections=4,
      acquire_timeout=@eventing_postgres.DurationMillis(5_000L),
    ),
  )

  let pool = @eventing_postgres.PgPool(connection=conn_cfg, pool=config.pool())
  defer @async.protect_from_cancel(() => pool.close())

  // Register an inline transactional projection hook on PgEventStore.
  let balance_hook = @eventing_postgres.inline_projection(
    name=@eventing.ProjectionName("account-balances"),
    apply=(tx, events) => {
      for raw in events {
        ignore(
          tx.execute(
            @eventing_postgres.PgQuery()
            .sql(
              "INSERT INTO \"banking\".\"account_balances\" (stream_id, last_version) VALUES (",
            )
            .param(
              @eventing_postgres.PgParam::Text(raw.stream_id().as_string()),
            )
            .sql(", ")
            .param(
              @eventing_postgres.PgParam::Int64(raw.stream_version().to_int64()),
            )
            .sql(
              ") ON CONFLICT (stream_id) DO UPDATE SET last_version = EXCLUDED.last_version",
            ),
          ),
        )
      }
    },
  )

  let store = @eventing_postgres.PgEventStore(pool~, config~).with_inline_projection(
    balance_hook,
  )
  let checkpoints = @eventing_postgres.PgCheckpointStore(pool~, config~)
  let snapshots = @eventing_postgres.PgSnapshotStore(pool~, config~)
  assert_eq(store.inline_projection_names().length(), 1)
  assert_eq(checkpoints.layout().schema(), schema)
  assert_eq(snapshots.layout().schema(), schema)

  // Configure sequence-gap-aware catch-up and dedicated-session leader coordination.
  let passthrough_codec : @eventing.EventCodec[@eventing.Payload] = @eventing.EventCodec(
    encode=payload => {
      @eventing.EncodedEvent(
        event_type=try! @eventing.EventType("account.event.v1"),
        payload~,
      )
    },
    decode=(_event_type, payload) => payload,
  )
  let catch_up = @eventing_postgres.GapAwareCatchUp(
    store~,
    checkpoints~,
    projection_name=@eventing.ProjectionName("audit-summary"),
    batch_size=@eventing.BatchSize(50),
    codec=passthrough_codec,
    handler=@eventing.ProjectionHandler(_batch => ()),
    stream_type=@eventing.StreamType("account"),
  )
  assert_eq(
    catch_up.projection_name(),
    @eventing.ProjectionName("audit-summary"),
  )

  let coordinator = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  assert_true(coordinator.connection() == conn_cfg)
}
```

## Live PostgreSQL coordination workflow

The helper below compiles against the full `moonrockz/eventing-postgres` public API and illustrates
how an application bootstraps the schema, acquires dedicated-session advisory-lock leadership,
listens for `LISTEN`/`NOTIFY` wake-ups, runs `GapAwareCatchUp`, and releases leadership cleanly.

```mbt check
///|
async fn run_coordinated_projection_once(
  conn_cfg : @eventing_postgres.PgConnectionConfig,
  config : @eventing_postgres.PgStoreConfig,
  channel : @eventing_postgres.PgChannelName,
  projection : @eventing.ProjectionName,
  codec : @eventing.EventCodec[@eventing.Payload],
  handler : @eventing.ProjectionHandler[@eventing.Payload],
) -> Bool {
  let pool = @eventing_postgres.PgPool(connection=conn_cfg, pool=config.pool())
  defer @async.protect_from_cancel(() => pool.close())

  let store = @eventing_postgres.PgEventStore::open(pool~, config~)
  let checkpoints = @eventing_postgres.PgCheckpointStore::open(pool~, config~)
  let coordinator = @eventing_postgres.PgLeaderCoordinator(connection=conn_cfg)
  let lock_key = @eventing_postgres.AdvisoryLockKey::for_projection(
    config.schema(),
    projection,
  )

  match coordinator.try_acquire(lock_key) {
    @eventing_postgres.LeaseAcquisition::AlreadyHeld => false
    @eventing_postgres.LeaseAcquisition::Acquired(lease) => {
      defer @async.protect_from_cancel(() => lease.close())
      let listener = @eventing_postgres.PgNotificationListener::connect(
        connection=conn_cfg,
        channel~,
      )
      defer @async.protect_from_cancel(() => listener.close())
      let catch_up = @eventing_postgres.GapAwareCatchUp(
        store~,
        checkpoints~,
        projection_name=projection,
        batch_size=@eventing.BatchSize(100),
        codec~,
        handler~,
      )
      if lease.verify_held() {
        ignore(catch_up.catch_up_all())
        ignore(
          listener.next_notification(
            timeout=Some(@eventing_postgres.DurationMillis(250L)),
          ),
        )
        ignore(catch_up.catch_up_all())
        lease.release()
        true
      } else {
        false
      }
    }
  }
}

///|
test "compiled coordination workflow signature and structured error bridge" {
  let _ = run_coordinated_projection_once
  let err = @moondb.DbError::Server(@moondb.ServerDetail::{
    kind: @moondb.ErrorKind::Integrity,
    message: "duplicate key value violates unique constraint",
    sqlstate: Some("23505"),
    code: None,
    detail: None,
    hint: None,
    severity: None,
  })
  assert_eq(
    @eventing_postgres.classify_db_error(err),
    Some(@eventing_postgres.PgErrorClass::UniqueViolation),
  )
}
```
