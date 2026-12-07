///|
/// Open a SQLite database on the `js` target using `@sqlite.org/sqlite-wasm` (`MOONSQLITE_ENGINE`).
///
/// Applies `PRAGMA foreign_keys = ON`, `PRAGMA busy_timeout`, and initializes the `STRICT`
/// schema inside an explicit `BEGIN IMMEDIATE` transaction.
pub async fn SqliteDatabase::open(
  config : SqliteConfig,
) -> SqliteDatabase raise SqliteOpenError {
  let driver = @moonsqlite.SqliteDriver::open(":memory:") catch {
    err => raise SqliteOpenError::DriverError(reason=err.to_string())
  }
  initialize_connection(driver, config)
}
