///|
/// Canonical column list for reading `eventing_snapshots` rows into `SnapshotRow`.
let select_snapshot_columns_sql : String = "stream_id, stream_version, schema_version, payload_kind, content_type, payload_json, payload_blob, recorded_at"

///|
/// Durable SQLite implementation of `@eventing.SnapshotStore` backed by a `SqliteDatabase`.
///
/// Persists the latest stream snapshot in the `STRICT` `eventing_snapshots` table using atomic
/// `BEGIN IMMEDIATE` upserts, preserving both `Payload::Json` and `Payload::Binary` payloads.
pub struct SqliteSnapshotStore {
  priv db : SqliteDatabase
}

///|
async fn SqliteSnapshotStore::load_impl(
  self : SqliteSnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  self.db.with_connection_sync(driver => {
    let rows = driver.query(
      "SELECT \{select_snapshot_columns_sql} FROM eventing_snapshots WHERE stream_id = ? LIMIT 1",
      [@moondb.Value::Text(stream_id.as_string())],
    ) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    if rows.is_empty() {
      return None
    }
    Some(decode_snapshot_row(extract_snapshot_row(rows[0])))
  })
}

///|
async fn SqliteSnapshotStore::save_impl(
  self : SqliteSnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  let row_dto = encode_snapshot_row(snapshot)
  self.db.with_immediate_transaction(driver => {
    ignore(
      driver.execute(
        "INSERT INTO eventing_snapshots (stream_id, stream_version, schema_version, payload_kind, content_type, payload_json, payload_blob, recorded_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(stream_id) DO UPDATE SET stream_version = excluded.stream_version, schema_version = excluded.schema_version, payload_kind = excluded.payload_kind, content_type = excluded.content_type, payload_json = excluded.payload_json, payload_blob = excluded.payload_blob, recorded_at = excluded.recorded_at",
        row_dto.to_upsert_params(),
      ) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.to_string())
      },
    )
    ImmediateTxOutcome::Commit(())
  })
}

///|
pub impl @eventing.SnapshotStore for SqliteSnapshotStore with fn load(
  self,
  stream_id,
) {
  self.load_impl(stream_id)
}

///|
pub impl @eventing.SnapshotStore for SqliteSnapshotStore with fn save(
  self,
  snapshot,
) {
  self.save_impl(snapshot)
}
