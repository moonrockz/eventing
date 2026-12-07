///|
/// Durable PostgreSQL implementation of `@eventing.SnapshotStore` backed by a `PgPool`.
///
/// Persists the latest snapshot per stream atomically in `<schema>.<prefix>snapshots` using
/// `INSERT ... ON CONFLICT (stream_id) DO UPDATE`, enforcing the 3-way `payload_kind`
/// (`'jsonb'`, `'json_raw'`, `'binary'`) CHECK invariant and preserving explicit `recorded_at`
/// timestamps losslessly.
pub struct PgSnapshotStore {
  priv pool : PgPool
  priv config : @sql.PgStoreConfig
  priv layout : @sql.PgSchemaLayout
}

///|
/// Construct a `PgSnapshotStore` over an already-initialized `PgPool` and `@sql.PgStoreConfig`.
pub fn PgSnapshotStore::PgSnapshotStore(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
) -> PgSnapshotStore {
  PgSnapshotStore::{
    pool,
    config,
    layout: @sql.PgSchemaLayout::from_config(config),
  }
}

///|
/// Idempotently bootstrap the configured PostgreSQL schema via `PgSchemaBootstrap::ensure_schema`
/// and return a ready `PgSnapshotStore`.
pub async fn PgSnapshotStore::open(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
) -> PgSnapshotStore raise @eventing.EventStoreError {
  PgSchemaBootstrap::ensure_schema(pool, config)
  PgSnapshotStore::PgSnapshotStore(pool~, config~)
}

///|
/// Return the immutable `@sql.PgStoreConfig` of this snapshot store.
pub fn PgSnapshotStore::config(self : PgSnapshotStore) -> @sql.PgStoreConfig {
  self.config
}

///|
/// Return the derived `@sql.PgSchemaLayout` of this snapshot store.
pub fn PgSnapshotStore::layout(self : PgSnapshotStore) -> @sql.PgSchemaLayout {
  self.layout
}

///|
/// Return the underlying `PgPool` backing this snapshot store.
pub fn PgSnapshotStore::pool(self : PgSnapshotStore) -> PgPool {
  self.pool
}

///|
/// Build the ordered bind parameters for a `snapshots` atomic upsert enforcing the 3-way
/// `payload_kind` (`'jsonb'`, `'json_raw'`, `'binary'`) invariant.
fn build_snapshot_save_params(
  snapshot : @eventing.Snapshot,
) -> Array[@moondb.Value] {
  let encoded = @sql.PgEncodedPayload::from_payload(snapshot.payload())
  [
    @moondb.Value::Text(snapshot.stream_id().as_string()),
    @moondb.Value::Int64(snapshot.stream_version().to_int64()),
    @moondb.Value::Int(snapshot.schema_version().to_int()),
    @moondb.Value::Text(encoded.kind().as_string()),
    optional_json_db_value(encoded.data_json()),
    optional_blob_db_value(encoded.data_binary()),
    optional_text_db_value(encoded.content_type()),
    @moondb.Value::Int64(snapshot.recorded_at().epoch_millis()),
  ]
}

///|
/// Build the atomic upsert SQL statement for `<schema>.<prefix>snapshots`.
fn snapshot_upsert_sql(layout : @sql.PgSchemaLayout) -> String {
  "INSERT INTO " +
  layout.snapshots_table() +
  " (stream_id, stream_version, schema_version, payload_kind, data, data_binary, content_type, recorded_at) " +
  "VALUES ($1::text, $2::bigint, $3::integer, $4::text, $5::jsonb, $6::bytea, $7::text, " +
  "to_timestamp(($8::bigint / 1000)::double precision) + (($8::bigint % 1000) * INTERVAL '1 millisecond')) " +
  "ON CONFLICT (stream_id) DO UPDATE " +
  "SET stream_version = EXCLUDED.stream_version, " +
  "schema_version = EXCLUDED.schema_version, " +
  "payload_kind = EXCLUDED.payload_kind, " +
  "data = EXCLUDED.data, " +
  "data_binary = EXCLUDED.data_binary, " +
  "content_type = EXCLUDED.content_type, " +
  "recorded_at = EXCLUDED.recorded_at"
}

///|
/// Build the canonical 8-column `SELECT` SQL statement for `<schema>.<prefix>snapshots`.
fn snapshot_select_sql(layout : @sql.PgSchemaLayout) -> String {
  "SELECT stream_id, stream_version, schema_version, payload_kind, data, data_binary, " +
  "content_type, CAST(ROUND(EXTRACT(EPOCH FROM recorded_at) * 1000) AS BIGINT) AS recorded_at_ms " +
  "FROM " +
  layout.snapshots_table() +
  " WHERE stream_id = $1::text"
}

///|
/// Decode one 8-column row from `snapshots` into a validated `@eventing.Snapshot`.
fn decode_snapshot_row(
  row : @moondb.Row,
) -> @eventing.Snapshot raise @eventing.EventStoreError {
  let (
    raw_stream_id,
    raw_stream_version,
    raw_schema_version,
    raw_payload_kind,
    raw_data_json,
    raw_data_binary,
    raw_content_type,
    raw_recorded_at_ms,
  ) = (
    row.text(0),
    row.int64(1),
    row.int(2),
    row.text(3),
    read_optional_json_cell(row, 4),
    read_optional_blob_cell(row, 5),
    read_optional_text_cell(row, 6),
    row.int64(7),
  ) catch {
    err => raise db_error_to_storage_error(err)
  }
  let stream_id = @eventing.StreamId(raw_stream_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_id in PostgreSQL snapshot row: \{@debug.to_string(err)}",
      )
  }
  let stream_version = @eventing.StreamVersion(raw_stream_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt stream_version in PostgreSQL snapshot row: \{@debug.to_string(err)}",
      )
  }
  let schema_version = @eventing.SchemaVersion(raw_schema_version) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt schema_version in PostgreSQL snapshot row: \{@debug.to_string(err)}",
      )
  }
  let recorded_at = @eventing.Timestamp(raw_recorded_at_ms) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt recorded_at in PostgreSQL snapshot row: \{@debug.to_string(err)}",
      )
  }
  let payload = @sql.decode_pg_payload(
    payload_kind=raw_payload_kind,
    data_json=raw_data_json,
    data_binary=raw_data_binary,
    content_type=raw_content_type,
  )
  @eventing.Snapshot(
    stream_id~,
    stream_version~,
    schema_version~,
    payload~,
    recorded_at~,
  )
}

///|
/// Load the latest `Snapshot` for `stream_id`, or `None` if absent.
async fn PgSnapshotStore::load_impl(
  self : PgSnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? raise @eventing.EventStoreError {
  let sql = snapshot_select_sql(self.layout)
  self.pool.with_conn(conn => {
    let rows = conn.query(sql, [@moondb.Value::Text(stream_id.as_string())]) catch {
      err => raise db_error_to_storage_error(err)
    }
    if rows.is_empty() {
      None
    } else {
      Some(decode_snapshot_row(rows[0]))
    }
  })
}

///|
/// Persist or atomically overwrite the latest `Snapshot` keyed by `snapshot.stream_id()`.
async fn PgSnapshotStore::save_impl(
  self : PgSnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit raise @eventing.EventStoreError {
  let sql = snapshot_upsert_sql(self.layout)
  let params = build_snapshot_save_params(snapshot)
  self.pool.with_conn(conn => {
    ignore(
      conn.execute(sql, params) catch {
        err => raise db_error_to_storage_error(err)
      },
    )
  })
}

///|
pub impl @eventing.SnapshotStore for PgSnapshotStore with fn load(
  self,
  stream_id,
) {
  self.load_impl(stream_id)
}

///|
pub impl @eventing.SnapshotStore for PgSnapshotStore with fn save(
  self,
  snapshot,
) {
  self.save_impl(snapshot)
}
