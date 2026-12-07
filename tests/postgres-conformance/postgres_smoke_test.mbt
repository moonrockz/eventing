///|
async test "postgres tracer bullet connects to testcontainers postgres via moonpostgres" {
  @expect.expect(@eventing_postgres.core_version()).to_equal(
    @eventing.version(),
  )
  @tc_runtime.with_session(session => {
    @pg_runtime.with_postgres(session, @pg_container.PostgresRequest(), pg => {
      let info = pg.connection()
      let conn = @moonpostgres.PgConn::connect(
        info.host,
        info.port,
        info.user,
        info.password,
        info.database,
      )
      defer @async.protect_from_cancel(() => conn.close())
      let rows = conn.query(
        "SELECT 1 AS answer, current_database() AS db_name, ('{\"tenant\":\"acme\"}'::jsonb ?? $1) AS has_tenant",
        [@moonpostgres.Value::Text("tenant")],
      )
      @expect.expect(rows.length()).to_equal(1)
      let row = rows[0]
      @expect.expect_all(s => {
        s.expect(row.int_by("answer")).to_equal(1)
        s.expect(row.text_by("db_name")).to_equal(info.database)
        s.expect(row.bool_by("has_tenant")).to_equal(true)
      })
    })
  })
}
