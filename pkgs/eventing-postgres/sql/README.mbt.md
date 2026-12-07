# moonrockz/eventing-postgres/sql

Pure four-target PostgreSQL configuration, DDL generation, JSONB operator escaping, structured
`SQLSTATE` classification, notification parsing, and sequence-gap watermark primitives for
`moonrockz/eventing-postgres`.

This subpackage imports only `moonrockz/eventing` and MoonBit core. It compiles and tests on all
four targets (`wasm`, `wasm-gc`, `js`, and `native`) with no network or database driver
dependencies.

## Validated configuration and Marten-inspired DDL layout

```mbt check
///|
test "build validated PostgreSQL configuration and schema layout" {
  let schema = @sql.PgSchemaName("banking")
  let prefix = @sql.TablePrefix("eventing_")
  let channel = @sql.PgChannelName("banking_events")
  let fixed_time = @eventing.Timestamp(1_700_000_000_000L)
  let clock = @eventing.Clock(() => fixed_time)
  let pool = @sql.PoolConfig(
    min_connections=1,
    max_connections=8,
    acquire_timeout=@sql.DurationMillis(5_000L),
  )
  let config = @sql.PgStoreConfig(
    clock~,
    schema~,
    table_prefix=prefix,
    notify_channel=Some(channel),
    pool~,
  )
  let layout = @sql.PgSchemaLayout::from_config(config)
  assert_eq(layout.streams_table(), "\"banking\".\"eventing_streams\"")
  assert_eq(layout.events_table(), "\"banking\".\"eventing_events\"")
  assert_eq(
    layout.event_progression_table(),
    "\"banking\".\"eventing_event_progression\"",
  )
  assert_eq(layout.snapshots_table(), "\"banking\".\"eventing_snapshots\"")
  assert_true(layout.bootstrap_statements().length() >= 6)

  let lock_key = @sql.AdvisoryLockKey::for_projection(
    schema,
    @eventing.ProjectionName("audit-summary"),
  )
  assert_eq(
    lock_key,
    @sql.AdvisoryLockKey::for_projection(
      schema,
      @eventing.ProjectionName("audit-summary"),
    ),
  )
}
```

## JSONB `?` operator escaping and typed `PgQuery` composition

`moonpostgres` rewrites unquoted `?` placeholders into `$1`, `$2`, and so on. `escape_jsonb_operators`
and `PgQuery` escape unquoted JSONB existence operators (`?`, `?|`, `?&`) into `??`, `??|`, and
`??&` while preserving `$n` positional bind parameters, quoted literals, dollar-quoted blocks, and
SQL comments.

```mbt check
///|
test "escape JSONB existence operators and compose PgQuery safely" {
  let raw = @sql.RawSql(
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ? $2",
  )
  assert_eq(
    raw.prepare().as_string(),
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ?? $2",
  )

  let query = @sql.PgQuery()
    .sql("SELECT stream_id FROM \"banking\".\"eventing_events\" WHERE data ?| ")
    .param(
      @sql.PgParam::Array([
        @sql.PgParam::Text("amount"),
        @sql.PgParam::Text("currency"),
      ]),
    )
    .sql(" AND metadata ? ")
    .param(@sql.PgParam::Text("tenant"))
  assert_eq(
    query.to_pg_sql().as_string(),
    "SELECT stream_id FROM \"banking\".\"eventing_events\" WHERE data ??| $1 AND metadata ?? $2",
  )
  assert_eq(query.param_count(), 2)
}
```

## Structured `SQLSTATE` classification and `SequenceGapTracker`

```mbt check
///|
test "classify SQLSTATE 23505 and advance SequenceGapTracker over BIGSERIAL gaps" {
  let err_info = @sql.PgServerErrorInfo::from_raw(
    kind=@sql.PgErrorKind::Integrity,
    sqlstate=Some("23505"),
    vendor_code=None,
  )
  assert_eq(
    @sql.classify_server_error(err_info),
    @sql.PgErrorClass::UniqueViolation,
  )

  let t0 = @eventing.Timestamp(10_000L)
  let clock = @eventing.Clock(() => t0)
  let policy = @sql.GapPolicy(
    stall_warning_threshold=@sql.DurationMillis(500L),
    max_gap_span=@eventing.BatchSize(100),
  )
  let tracker0 = @sql.SequenceGapTracker(
    clock~,
    policy~,
    last_checkpoint=Some(@eventing.GlobalPosition(1L)),
  )

  // Observe seq_id 3 while seq_id 2 is still uncommitted (xmin 100 < xmax 105).
  let evt3 : @eventing.StoredEvent[Int32] = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-3"),
    stream_id=@eventing.StreamId("account-2"),
    stream_version=@eventing.StreamVersion(1L),
    global_position=@eventing.GlobalPosition(3L),
    event_type=@eventing.EventType("account.opened.v1"),
    data=250,
    recorded_at=t0,
  )
  let snap1 = @sql.PgTxSnapshot::parse(xmin_text="100", xmax_text="105")
  let (tracker1, step1) = tracker0.advance([evt3], snap1)
  assert_eq(step1.deliverable().length(), 0)
  assert_eq(step1.next_checkpoint(), Some(@eventing.GlobalPosition(1L)))
  assert_true(step1.status() is @sql.CatchUpStatus::HoldingGap(..))

  // Once xmin reaches observed_xmax (105), PostgreSQL proves the missing seq_id 2 rolled back.
  let snap2 = @sql.PgTxSnapshot::parse(xmin_text="105", xmax_text="106")
  let (_tracker2, step2) = tracker1.advance([evt3], snap2)
  assert_eq(step2.deliverable().length(), 1)
  assert_eq(step2.next_checkpoint(), Some(@eventing.GlobalPosition(3L)))
  assert_true(
    step2.status() is @sql.CatchUpStatus::AdvancedPastPermanentGap(..),
  )
}
```
