///|
/// Durable SQLite implementation of `@eventing.CheckpointStore` backed by a `SqliteDatabase`.
///
/// Persists projection checkpoints in the `STRICT` `eventing_checkpoints` table using atomic
/// `BEGIN IMMEDIATE` upserts and timestamps each update with the database's injected
/// `@eventing.Clock`.
pub struct SqliteCheckpointStore {
  priv db : SqliteDatabase
}

///|
/// Parse a persisted SQLite checkpoint position into a validated `@eventing.GlobalPosition`.
fn decode_checkpoint_position(
  raw_pos : Int64,
) -> @eventing.GlobalPosition raise @eventing.EventStoreError {
  @eventing.GlobalPosition(raw_pos) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt global_position in SQLite checkpoint row: \{@debug.to_string(err)}",
      )
  }
}

///|
async fn SqliteCheckpointStore::load_impl(
  self : SqliteCheckpointStore,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? raise @eventing.EventStoreError {
  self.db.with_connection_sync(driver => {
    let rows = driver.query(
      "SELECT global_position FROM eventing_checkpoints WHERE projection_name = ? LIMIT 1",
      [@moondb.Value::Text(projection.as_string())],
    ) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(reason=err.to_string())
    }
    if rows.is_empty() {
      return None
    }
    let raw_pos = rows[0].int64(0) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="failed to read SQLite checkpoint global_position: \{err}",
        )
    }
    Some(decode_checkpoint_position(raw_pos))
  })
}

///|
async fn SqliteCheckpointStore::save_impl(
  self : SqliteCheckpointStore,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit raise @eventing.EventStoreError {
  self.db.with_immediate_transaction(driver => {
    let updated_at = self.db.clock.now().epoch_millis()
    ignore(
      driver.execute(
        "INSERT INTO eventing_checkpoints (projection_name, global_position, updated_at) VALUES (?, ?, ?) ON CONFLICT(projection_name) DO UPDATE SET global_position = excluded.global_position, updated_at = excluded.updated_at",
        [
          @moondb.Value::Text(projection.as_string()),
          @moondb.Value::Int64(position.to_int64()),
          @moondb.Value::Int64(updated_at),
        ],
      ) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.to_string())
      },
    )
    ImmediateTxOutcome::Commit(())
  })
}

///|
pub impl @eventing.CheckpointStore for SqliteCheckpointStore with fn load(
  self,
  projection,
) {
  self.load_impl(projection)
}

///|
pub impl @eventing.CheckpointStore for SqliteCheckpointStore with fn save(
  self,
  projection,
  position,
) {
  self.save_impl(projection, position)
}
