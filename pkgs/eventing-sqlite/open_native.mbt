///|
/// Open a SQLite database on the `native` target using the vendored SQLite amalgamation.
///
/// Supports both `SqliteStorage::Memory` and `SqliteStorage::File`. Applies `PRAGMA foreign_keys = ON`,
/// `PRAGMA busy_timeout`, file `PRAGMA journal_mode`, validates `PRAGMA user_version`, and
/// initializes the `STRICT` schema inside an explicit `BEGIN IMMEDIATE` transaction.
pub fn SqliteDatabase::open(
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  let dsn = validate_storage_for_target(config.storage(), "native", true)
  let driver = @moonsqlite.SqliteDriver::open(dsn) catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  initialize_connection(driver, config)
}
