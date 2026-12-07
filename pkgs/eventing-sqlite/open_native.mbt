///|
/// Open a SQLite database on the `native` target using the vendored SQLite amalgamation.
///
/// Applies `PRAGMA foreign_keys = ON`, `PRAGMA busy_timeout`, and initializes the `STRICT`
/// schema inside an explicit `BEGIN IMMEDIATE` transaction.
pub fn SqliteDatabase::open(
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  let driver = @moonsqlite.SqliteDriver::open(":memory:") catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  initialize_connection(driver, config)
}
