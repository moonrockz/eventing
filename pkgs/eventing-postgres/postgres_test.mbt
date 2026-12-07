///|
test "eventing-postgres links sql subpackage and moondb dialect on native and wasm" {
  assert_eq(@eventing_postgres.core_version(), @sql.core_version())
  assert_eq(@moondb.Dialect::Postgres.name(), "postgres")
}

///|
async test "eventing-postgres wires moonpostgres, moondb/apool, and async cleanly" {
  let driver = @moonpostgres.PgDriver::new(
    host="127.0.0.1",
    port=5432,
    user="postgres",
    password="",
    database="postgres",
  )
  let pool = @apool.AsyncPool::new(
    () => driver.connect(),
    max_size=1,
    acquire_timeout_ms=100L,
  )
  @async.sleep(0)
  assert_eq(pool.max_size(), 1)
  assert_eq(@moonpostgres.translate_placeholders("SELECT $1"), "SELECT $1")
  assert_eq(
    @moonpostgres.translate_placeholders(
      "SELECT ('{\"tenant\":\"acme\"}'::jsonb ?? $1)",
    ),
    "SELECT ('{\"tenant\":\"acme\"}'::jsonb ? $1)",
  )
  pool.close_all()
}
