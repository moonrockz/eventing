///|
async test "SqliteCheckpointStore stamps updated_at from injected Clock and rejects corrupt rows" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let checkpoints : &@eventing.CheckpointStore = db.checkpoint_store()
  let proj = @eventing.ProjectionName("clocked-proj")

  checkpoints.save(proj, @eventing.GlobalPosition(3L))
  let row1 = db.driver.query(
    "SELECT global_position, updated_at FROM eventing_checkpoints WHERE projection_name = ?",
    [@moondb.Value::Text("clocked-proj")],
  )
  assert_eq(row1.length(), 1)
  assert_eq(row1[0].int64(0), 3L)
  assert_eq(row1[0].int64(1), 10_000L)

  clock.advance(4_500L)
  checkpoints.save(proj, @eventing.GlobalPosition(9L))
  let row2 = db.driver.query(
    "SELECT global_position, updated_at FROM eventing_checkpoints WHERE projection_name = ?",
    [@moondb.Value::Text("clocked-proj")],
  )
  assert_eq(row2.length(), 1)
  assert_eq(row2[0].int64(0), 9L)
  assert_eq(row2[0].int64(1), 14_500L)

  // Corrupt non-positive checkpoint global_position values normalize to StorageError.
  for raw in [0L, -1L] {
    let err : @eventing.EventStoreError? = try {
      ignore(decode_checkpoint_position(raw))
      None
    } catch {
      e => Some(e)
    }
    assert_true(err is Some(@eventing.EventStoreError::StorageError(_)))
  }
}

///|
fn valid_sample_snapshot_row() -> SnapshotRow {
  SnapshotRow::{
    stream_id: "account-42",
    stream_version: 5L,
    schema_version: 1,
    payload_kind: "json",
    content_type: None,
    payload_json: Some("{\"balance\":500}"),
    payload_blob: None,
    recorded_at: 1_700_000_000_000L,
  }
}

///|
fn assert_decode_snapshot_storage_error(
  row : SnapshotRow,
  label : String,
) -> Unit raise {
  let err : @eventing.EventStoreError? = try {
    ignore(decode_snapshot_row(row))
    None
  } catch {
    e => Some(e)
  }
  match err {
    Some(@eventing.EventStoreError::StorageError(reason~)) =>
      assert_true(!reason.is_empty())
    _ => fail("expected StorageError for corrupt snapshot row case: \{label}")
  }
}

///|
test "SnapshotRow DTO codec round-trips JSON, Binary, and empty Binary losslessly" {
  let stream_id = @eventing.StreamId("account-snap-codec")
  let recorded_at = @eventing.Timestamp(1_700_000_123_456L)

  let json_snap = @eventing.Snapshot(
    stream_id~,
    stream_version=@eventing.StreamVersion(10L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Json({ "balance": 123, "active": true }),
    recorded_at~,
  )
  let encoded_json = encode_snapshot_row(json_snap)
  assert_eq(encoded_json.payload_kind, "json")
  assert_eq(encoded_json.content_type, None)
  assert_eq(encoded_json.payload_blob, None)
  assert_eq(encoded_json.to_upsert_params().length(), 8)
  assert_eq(decode_snapshot_row(encoded_json), json_snap)

  let bin_ct = @eventing.ContentType("application/octet-stream")
  for
    bytes in [
      Bytes::from_array([b'\x00', b'\x10', b'\x7F', b'\xFF']),
      Bytes::from_array([]),
    ] {
    let bin_snap = @eventing.Snapshot(
      stream_id~,
      stream_version=@eventing.StreamVersion(12L),
      schema_version=@eventing.SchemaVersion(3),
      payload=@eventing.Payload::Binary(bytes, content_type=bin_ct),
      recorded_at~,
    )
    let encoded_bin = encode_snapshot_row(bin_snap)
    assert_eq(encoded_bin.payload_kind, "binary")
    assert_eq(encoded_bin.payload_json, None)
    assert_eq(encoded_bin.to_upsert_params().length(), 8)
    assert_eq(decode_snapshot_row(encoded_bin), bin_snap)
  }
}

///|
test "decode_snapshot_row raises StorageError for every corrupt column invariant" {
  let base = valid_sample_snapshot_row()
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, stream_id: "", },
    "empty stream_id",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, stream_id: " bad ", },
    "whitespace stream_id",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, stream_version: 0L, },
    "stream_version=0",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, schema_version: 0, },
    "schema_version=0",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, recorded_at: -1L, },
    "negative recorded_at",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, payload_kind: "xml", },
    "unknown payload_kind",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, payload_json: None, },
    "json missing payload_json",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, payload_json: Some("{bad"), },
    "json malformed payload_json",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, content_type: Some("application/json"), },
    "json unexpected content_type",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{ ..base, payload_blob: Some(b"\x01"), },
    "json unexpected payload_blob",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{
      ..base,
      payload_kind: "binary",
      content_type: None,
      payload_json: None,
      payload_blob: Some(b"\x01"),
    },
    "binary missing content_type",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some(""),
      payload_json: None,
      payload_blob: Some(b"\x01"),
    },
    "binary empty content_type",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some("application/octet-stream"),
      payload_json: None,
      payload_blob: None,
    },
    "binary missing payload_blob",
  )
  assert_decode_snapshot_storage_error(
    SnapshotRow::{
      ..base,
      payload_kind: "binary",
      content_type: Some("application/octet-stream"),
      payload_json: Some("{}"),
      payload_blob: Some(b"\x01"),
    },
    "binary unexpected payload_json",
  )
}

///|
async test "live SQLite corrupt snapshot row raises StorageError instead of panicking" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(15_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let snapshots : &@eventing.SnapshotStore = db.snapshot_store()

  db.driver.execute(
    "INSERT INTO eventing_snapshots (stream_id, stream_version, schema_version, payload_kind, payload_json, recorded_at) VALUES ('corrupt-snap', 1, 1, 'json', '{not-json', 15000)",
    [],
  )
  |> ignore

  let load_err = try {
    ignore(snapshots.load(@eventing.StreamId("corrupt-snap")))
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(load_err)
}

///|
async test "inline projection issuing raw ROLLBACK surfaces StorageError without deadlocking the connection gate" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(25_000L))
  let db = SqliteDatabase::open(SqliteConfig::in_memory(clock=clock.clock()))
  defer db.close()
  let bad_store : &@eventing.EventStore = db.event_store(inline_projections=[
    inline_projection((tx, _events) => ignore(tx.execute("ROLLBACK", []))),
  ])
  let stream = @eventing.StreamId("account-raw-rb")

  let commit_err = try {
    ignore(
      bad_store.append(
        stream,
        NoStream,
        [
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("raw-rb-1"),
            event_type=@eventing.EventType("account.opened.v1"),
            payload=@eventing.Payload::Json({ "balance": 10 }),
          ),
        ],
        stream_type=None,
      ),
    )
    false
  } catch {
    @eventing.EventStoreError::StorageError(_) => true
    _ => false
  }
  assert_true(commit_err)

  // Gate must be released cleanly so subsequent operations succeed.
  let clean_store : &@eventing.EventStore = db.event_store()
  assert_eq(clean_store.stream_version(stream), None)
}
