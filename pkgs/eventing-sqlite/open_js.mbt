///|
/// Open a SQLite database on the `js` target using `@sqlite.org/sqlite-wasm` (`MOONSQLITE_ENGINE`).
///
/// Supports `SqliteStorage::Memory` and rejects `SqliteStorage::File` with
/// `SqliteOpenError::UnsupportedTargetStorage`. Applies `PRAGMA foreign_keys = ON`,
/// `PRAGMA busy_timeout`, validates `PRAGMA user_version`, and initializes the `STRICT` schema
/// inside an explicit `BEGIN IMMEDIATE` transaction.
pub async fn SqliteDatabase::open(
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  let dsn = validate_storage_for_target(config.storage(), "js", false)
  let driver = @moonsqlite.SqliteDriver::open(dsn) catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  initialize_connection(driver, config)
}
