///|
/// Durable PostgreSQL implementation of `@eventing.CheckpointStore` backed by a `PgPool`.
///
/// Persists projection watermarks atomically in `<schema>.<prefix>event_progression` using
/// `INSERT ... ON CONFLICT (projection_name) DO UPDATE` with explicit `@eventing.Clock` timestamps.
pub struct PgCheckpointStore {
  priv pool : PgPool
  priv config : @sql.PgStoreConfig
  priv layout : @sql.PgSchemaLayout
}

///|
/// Construct a `PgCheckpointStore` over an already-initialized `PgPool` and `@sql.PgStoreConfig`.
pub fn PgCheckpointStore::PgCheckpointStore(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
) -> PgCheckpointStore {
  PgCheckpointStore::{
    pool,
    config,
    layout: @sql.PgSchemaLayout::from_config(config),
  }
}

///|
/// Idempotently bootstrap the configured PostgreSQL schema via `PgSchemaBootstrap::ensure_schema`
/// and return a ready `PgCheckpointStore`.
pub async fn PgCheckpointStore::open(
  pool~ : PgPool,
  config~ : @sql.PgStoreConfig,
) -> PgCheckpointStore raise @eventing.EventStoreError {
  PgSchemaBootstrap::ensure_schema(pool, config)
  PgCheckpointStore::PgCheckpointStore(pool~, config~)
}

///|
/// Return the immutable `@sql.PgStoreConfig` of this checkpoint store.
pub fn PgCheckpointStore::config(
  self : PgCheckpointStore,
) -> @sql.PgStoreConfig {
  self.config
}

///|
/// Return the derived `@sql.PgSchemaLayout` of this checkpoint store.
pub fn PgCheckpointStore::layout(
  self : PgCheckpointStore,
) -> @sql.PgSchemaLayout {
  self.layout
}

///|
/// Return the underlying `PgPool` backing this checkpoint store.
pub fn PgCheckpointStore::pool(self : PgCheckpointStore) -> PgPool {
  self.pool
}

///|
/// Build the ordered bind parameters for an `event_progression` atomic upsert.
fn build_checkpoint_save_params(
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
  updated_at : @eventing.Timestamp,
) -> Array[@moondb.Value] {
  [
    @moondb.Value::Text(projection.as_string()),
    @moondb.Value::Int64(position.to_int64()),
    @moondb.Value::Int64(updated_at.epoch_millis()),
  ]
}

///|
/// Build the atomic upsert SQL statement for `<schema>.<prefix>event_progression`.
fn checkpoint_upsert_sql(layout : @sql.PgSchemaLayout) -> String {
  "INSERT INTO " +
  layout.event_progression_table() +
  " (projection_name, last_seq_id, updated_at) VALUES ($1::text, $2::bigint, " +
  "to_timestamp(($3::bigint / 1000)::double precision) + (($3::bigint % 1000) * INTERVAL '1 millisecond')) " +
  "ON CONFLICT (projection_name) DO UPDATE " +
  "SET last_seq_id = EXCLUDED.last_seq_id, updated_at = EXCLUDED.updated_at"
}

///|
/// Decode a single `last_seq_id` row from `event_progression` into a validated
/// `@eventing.GlobalPosition`.
fn decode_checkpoint_row(
  row : @moondb.Row,
) -> @eventing.GlobalPosition raise @eventing.EventStoreError {
  let raw_seq_id = row.int64(0) catch {
    err => raise db_error_to_storage_error(err)
  }
  @eventing.GlobalPosition(raw_seq_id) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt last_seq_id in PostgreSQL event_progression row: \{@debug.to_string(err)}",
      )
  }
}

///|
/// Atomically upsert a projection checkpoint on `conn` using the explicit `updated_at` timestamp.
async fn save_checkpoint_on_conn(
  conn : @moonpostgres.PgConn,
  layout : @sql.PgSchemaLayout,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
  updated_at : @eventing.Timestamp,
) -> Unit raise @eventing.EventStoreError {
  let sql = checkpoint_upsert_sql(layout)
  let params = build_checkpoint_save_params(projection, position, updated_at)
  ignore(
    conn.execute(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    },
  )
}

///|
/// Load the last committed `GlobalPosition` for `projection` on `conn`, or `None` if absent.
async fn load_checkpoint_on_conn(
  conn : @moonpostgres.PgConn,
  layout : @sql.PgSchemaLayout,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  let sql = "SELECT last_seq_id FROM " +
    layout.event_progression_table() +
    " WHERE projection_name = $1::text"
  let rows = conn.query(sql, [@moondb.Value::Text(projection.as_string())]) catch {
    err => raise db_error_to_storage_error(err)
  }
  if rows.is_empty() {
    None
  } else {
    Some(decode_checkpoint_row(rows[0]))
  }
}

///|
/// Load the last committed `GlobalPosition` for `projection`, or `None` if absent.
async fn PgCheckpointStore::load_impl(
  self : PgCheckpointStore,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  self.pool.with_conn(conn => {
    load_checkpoint_on_conn(conn, self.layout, projection)
  })
}

///|
/// Persist or atomically overwrite the committed `GlobalPosition` for `projection`.
async fn PgCheckpointStore::save_impl(
  self : PgCheckpointStore,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  let updated_at = self.config.clock().now()
  self.pool.with_conn(conn => {
    save_checkpoint_on_conn(conn, self.layout, projection, position, updated_at)
  })
}

///|
pub impl @eventing.CheckpointStore for PgCheckpointStore with fn load(
  self,
  projection,
) {
  self.load_impl(projection)
}

///|
pub impl @eventing.CheckpointStore for PgCheckpointStore with fn save(
  self,
  projection,
  position,
) {
  self.save_impl(projection, position)
}
