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

///|
test "escape_jsonb_operators round-trips cleanly through moonpostgres::translate_placeholders" {
  let samples : ReadOnlyArray[String] = [
    "SELECT * FROM events WHERE metadata ? 'tenant'", "SELECT * FROM events WHERE data ?| array['a','b']",
    "SELECT * FROM events WHERE data ?& array['a','b']", "UPDATE account_balances SET balance = $1 WHERE metadata ? $2",
    "SELECT $1 FROM t WHERE a ? $2 AND b ?| $3 AND c ?& $4", "SELECT 'is valid?', $$why?$$, $tag$what ?| ?& ?$tag$ WHERE metadata ? $1",
    "-- comment ?\n/* nested /* ? */ ? */ SELECT metadata ? $1",
  ]
  for raw in samples {
    let escaped = @eventing_postgres.escape_jsonb_operators(raw)
    assert_eq(@moonpostgres.translate_placeholders(escaped), raw)
  }
  let q = @eventing_postgres.PgQuery()
    .sql("UPDATE \"banking\".\"account_balances\" SET balance = ")
    .param(@eventing_postgres.PgParam::Int64(100L))
    .sql(" WHERE metadata ? ")
    .param(@eventing_postgres.PgParam::Text("tenant"))
  assert_eq(
    @moonpostgres.translate_placeholders(q.to_pg_sql().as_string()),
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ? $2",
  )
}
