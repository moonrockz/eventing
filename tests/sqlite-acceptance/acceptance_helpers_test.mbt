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
async fn store_read_all(
  store : &@eventing.EventStore,
  options : @eventing.ReadAllOptions,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_all(options~)
}

///|
async fn store_stream_version(
  store : &@eventing.EventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? raise @eventing.EventStoreError {
  store.stream_version(stream_id)
}

///|
async fn cp_save(
  store : &@eventing.CheckpointStore,
  name : @eventing.ProjectionName,
  pos : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  store.save(name, pos)
}

///|
async fn cp_load(
  store : &@eventing.CheckpointStore,
  name : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  store.load(name)
}

///|
async fn snap_save(
  store : &@eventing.SnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  store.save(snapshot)
}

///|
async fn snap_load(
  store : &@eventing.SnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  store.load(stream_id)
}

///|
priv struct OpenedMemoryDb {
  db : @sqlite.SqliteDatabase
  clock : @testing.FakeClock
}

///|
async fn close_memory_pool(
  pool : Array[OpenedMemoryDb],
) -> Unit noraise + nocancel {
  for entry in pool {
    entry.db.close()
  }
}
