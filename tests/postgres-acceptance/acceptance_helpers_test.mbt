///|
fn[W : @moonspec.World] run_gherkin_feature(
  uri : String,
  source : String,
  create_world : () -> W,
) -> Unit raise {
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(uri, source),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(create_world, options)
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
fn make_amount_event(
  id : String,
  event_type : String,
  amount : Int32,
) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType(event_type),
    payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
  )
}

///|
fn payload_amount(payload : @eventing.Payload) -> Int64 {
  match payload {
    @eventing.Payload::Json(Object(fields)) =>
      match fields.get("amount") {
        Some(Number(n, ..)) => n.to_int64()
        _ => 0L
      }
    _ => 0L
  }
}

///|
async fn connect_listener(
  info : @pg_container.PostgresConnection,
  channel : @eventing_postgres.PgChannelName,
) -> @moonpostgres.PgConn {
  let driver = @moonpostgres.PgDriver::new(
    host=info.host,
    port=info.port,
    user=info.user,
    password=info.password,
    database=info.database,
  )
  let conn = driver.connect()
  conn.listen(channel.as_string())
  conn
}

///|
async fn poll_notification_opt(
  conn : @moonpostgres.PgConn,
  timeout_ms : Int32,
) -> (String, String)? {
  @async.with_timeout_opt(timeout_ms, () => conn.next_notification())
}

///|
fn is_aborted_tx_error_text(err : Error) -> Bool {
  match err {
    @eventing.EventStoreError::StorageError(reason~) => reason.contains("25P02")
    _ => false
  }
}

///|
async fn store_append(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
  expected : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type : @eventing.StreamType?,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  store.append(stream_id, expected, events, stream_type~)
}

///|
async fn store_read_stream(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
  options : @eventing.ReadStreamOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_stream(stream_id, options~)
}

///|
async fn store_stream_version(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  store.stream_version(stream_id)
}

///|
async fn cp_load(
  store : &@eventing.CheckpointStore,
  name : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  store.load(name)
}

///|
async fn drop_case_schema(
  pool : @eventing_postgres.PgPool,
  schema : @eventing_postgres.PgSchemaName,
) -> Unit noraise {
  @async.protect_from_cancel(() => {
    ignore(
      pool.execute(
        @eventing_postgres.PgQuery::from_sql(
          "DROP SCHEMA IF EXISTS " + schema.quoted() + " CASCADE",
        ),
      ) catch {
        _ => return
      },
    )
  }) catch {
    _ => ()
  }
}
