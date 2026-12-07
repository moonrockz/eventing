///|
async test "GapAwareCatchUp exposes accessors and surfaces StorageError on closed pool without corrupting tracker state" {
  let conn_cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    database="postgres",
  )
  let pool = PgPool(
    connection=conn_cfg,
    pool=@sql.PoolConfig(
      min_connections=0,
      max_connections=2,
      acquire_timeout=@sql.DurationMillis(250L),
    ),
  )
  let clock = @eventing.Clock::fixed(@eventing.Timestamp(5_000L))
  let store_cfg = @sql.PgStoreConfig(
    clock~,
    schema=@sql.PgSchemaName("banking"),
  )
  let store = PgEventStore(pool~, config=store_cfg)
  let checkpoints = PgCheckpointStore(pool~, config=store_cfg)
  let proj = @eventing.ProjectionName("audit-summary")
  let batch_size = @eventing.BatchSize(64)
  let policy = @sql.GapPolicy(
    stall_warning_threshold=@sql.DurationMillis(2_500L),
    max_gap_span=@eventing.BatchSize(128),
  )
  let stream_type = @eventing.StreamType("account")
  let codec : @eventing.EventCodec[@eventing.Payload] = @eventing.EventCodec(
    encode=payload => {
      @eventing.EncodedEvent(
        event_type=try! @eventing.EventType("account.event.v1"),
        payload~,
      )
    },
    decode=(_event_type, payload) => payload,
  )
  let handler : @eventing.ProjectionHandler[@eventing.Payload] = @eventing.ProjectionHandler(_batch => {
      ()
    },
  )
  let catch_up = GapAwareCatchUp(
    store~,
    checkpoints~,
    projection_name=proj,
    batch_size~,
    codec~,
    handler~,
    policy~,
    stream_type~,
  )

  assert_eq(catch_up.projection_name(), proj)
  assert_eq(catch_up.batch_size(), batch_size)
  assert_eq(catch_up.policy(), policy)
  assert_eq(catch_up.stream_type(), Some(stream_type))
  assert_eq(catch_up.pending_gap(), None)
  assert_eq(catch_up.last_checkpoint(), None)

  pool.close()
  let got_storage_err = try {
    ignore(catch_up.catch_up_once())
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(got_storage_err)
  assert_eq(catch_up.last_checkpoint(), None)
  assert_eq(catch_up.pending_gap(), None)
}
