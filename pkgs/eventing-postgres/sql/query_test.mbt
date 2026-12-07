///|
test "escape_jsonb_operators escapes unquoted ?, ?|, and ?& while preserving $n placeholders" {
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT * FROM events WHERE metadata ? 'tenant'",
    ),
    "SELECT * FROM events WHERE metadata ?? 'tenant'",
  )
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT * FROM events WHERE data ?| array['a','b']",
    ),
    "SELECT * FROM events WHERE data ??| array['a','b']",
  )
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT * FROM events WHERE data ?& array['a','b']",
    ),
    "SELECT * FROM events WHERE data ??& array['a','b']",
  )
  assert_eq(
    @sql.escape_jsonb_operators(
      "UPDATE account_balances SET balance = $1 WHERE metadata ? $2",
    ),
    "UPDATE account_balances SET balance = $1 WHERE metadata ?? $2",
  )
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT $1, $2 FROM t WHERE a ? $3 AND b ?| $4 AND c ?& $5",
    ),
    "SELECT $1, $2 FROM t WHERE a ?? $3 AND b ??| $4 AND c ??& $5",
  )
  assert_eq(@sql.escape_jsonb_operators("a?'k'"), "a??'k'")
  assert_eq(@sql.escape_jsonb_operators("a?|b"), "a??|b")
  assert_eq(@sql.escape_jsonb_operators("a?&b"), "a??&b")
}

///|
test "escape_jsonb_operators preserves single quotes, escape strings, identifiers, dollar quotes, and comments" {
  assert_eq(
    @sql.escape_jsonb_operators("SELECT 'is valid?', 'it''s valid?'"),
    "SELECT 'is valid?', 'it''s valid?'",
  )
  // Standard SQL single-quoted string ends at `'` even after backslash.
  assert_eq(
    @sql.escape_jsonb_operators("SELECT 'path\\' WHERE metadata ? $1"),
    "SELECT 'path\\' WHERE metadata ?? $1",
  )
  // PostgreSQL E'...' escape string honors `\'` and `\\`.
  assert_eq(
    @sql.escape_jsonb_operators("SELECT E'it\\'s?' WHERE metadata ? $1"),
    "SELECT E'it\\'s?' WHERE metadata ?? $1",
  )
  assert_eq(
    @sql.escape_jsonb_operators("SELECT e'dir\\\\' WHERE metadata ? $1"),
    "SELECT e'dir\\\\' WHERE metadata ?? $1",
  )
  // Dollar-quoted blocks (anonymous and tagged, including nested $$ inside $tag$).
  assert_eq(
    @sql.escape_jsonb_operators("SELECT $$why?$$, $tag$what ?| ?& ?$tag$"),
    "SELECT $$why?$$, $tag$what ?| ?& ?$tag$",
  )
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT $outer$inner $$ ? $$ still ?$outer$ WHERE data ? $1",
    ),
    "SELECT $outer$inner $$ ? $$ still ?$outer$ WHERE data ?? $1",
  )
  // Double-quoted identifiers with escaped `""`.
  assert_eq(
    @sql.escape_jsonb_operators(
      "SELECT \"col?name\", \"a\"\"?\" FROM \"tbl?\" WHERE \"col?name\" ? $1",
    ),
    "SELECT \"col?name\", \"a\"\"?\" FROM \"tbl?\" WHERE \"col?name\" ?? $1",
  )
  // Line comments and nested block comments.
  assert_eq(
    @sql.escape_jsonb_operators(
      "-- is this ? a comment\n/* outer /* inner ?| */ still ?& */ SELECT data ? $1",
    ),
    "-- is this ? a comment\n/* outer /* inner ?| */ still ?& */ SELECT data ?? $1",
  )
  // Non-BMP Unicode characters (surrogate pairs in UTF-16) survive untouched.
  assert_eq(
    @sql.escape_jsonb_operators("SELECT '🚀?' WHERE metadata ? '🚀'"),
    "SELECT '🚀?' WHERE metadata ?? '🚀'",
  )
}

///|
test "escape_jsonb_operators handles unterminated spans safely without panicking" {
  assert_eq(
    @sql.escape_jsonb_operators("SELECT 'unterminated ?"),
    "SELECT 'unterminated ?",
  )
  assert_eq(
    @sql.escape_jsonb_operators("SELECT $$unterminated ?"),
    "SELECT $$unterminated ?",
  )
  assert_eq(
    @sql.escape_jsonb_operators("SELECT /* unterminated ?"),
    "SELECT /* unterminated ?",
  )
  assert_eq(
    @sql.escape_jsonb_operators("SELECT $unclosed_tag ? $1"),
    "SELECT $unclosed_tag ?? $1",
  )
}

///|
test "RawSql::prepare crosses type boundary into PgSql" {
  let raw = @sql.RawSql(
    "UPDATE banking.account_balances SET balance = $1 WHERE metadata ? $2",
  )
  assert_eq(
    raw.as_string(),
    "UPDATE banking.account_balances SET balance = $1 WHERE metadata ? $2",
  )
  let prepared = raw.prepare()
  assert_eq(
    prepared.as_string(),
    "UPDATE banking.account_balances SET balance = $1 WHERE metadata ?? $2",
  )
  assert_eq(
    Show::to_string(prepared),
    "UPDATE banking.account_balances SET balance = $1 WHERE metadata ?? $2",
  )
}

///|
test "PgQuery composes fragments and typed params immutably with automatic renumbering" {
  let base = @sql.PgQuery()
    .sql("UPDATE \"banking\".\"account_balances\" SET balance = ")
    .param(@sql.PgParam::Int64(500L))
    .sql(" WHERE metadata ? ")
    .param(@sql.PgParam::Text("tenant"))
  let branch_a = base
    .sql(" AND data ?| ")
    .param(
      @sql.PgParam::Array([@sql.PgParam::Text("a"), @sql.PgParam::Text("b")]),
    )
  let suffix = @sql.PgQuery::from_sql(" AND active = ")
    .param(@sql.PgParam::Bool(true))
    .sql(" AND note = 'keep?'")
  let branch_b = base.append(suffix)
  // Base query is unchanged.
  assert_eq(
    base.to_pg_sql().as_string(),
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ?? $2",
  )
  assert_eq(base.param_count(), 2)
  assert_eq(base.params(), [
    @sql.PgParam::Int64(500L),
    @sql.PgParam::Text("tenant"),
  ])
  // Branch A has $1..$3 and escaped ?|.
  assert_eq(
    branch_a.to_pg_sql().as_string(),
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ?? $2 AND data ??| $3",
  )
  assert_eq(branch_a.param_count(), 3)
  // Branch B renumbers appended suffix's $1 -> $3 without mutating suffix.
  assert_eq(
    suffix.to_pg_sql().as_string(),
    " AND active = $1 AND note = 'keep?'",
  )
  assert_eq(
    branch_b.to_pg_sql().as_string(),
    "UPDATE \"banking\".\"account_balances\" SET balance = $1 WHERE metadata ?? $2 AND active = $3 AND note = 'keep?'",
  )
  assert_eq(branch_b.param_count(), 3)
  assert_eq(branch_b.params()[2], @sql.PgParam::Bool(true))
  // Coalesced SQL fragments compare equal canonically.
  assert_eq(
    @sql.PgQuery::from_sql("SELECT ").sql("1"),
    @sql.PgQuery::from_sql("SELECT 1"),
  )
}

///|
test "PgQuery defensively clones PgParam::Json so external mutation cannot corrupt stored params" {
  let obj : Map[String, Json] = Map([("k", Json::string("original"))])
  let query = @sql.PgQuery::from_sql("SELECT ").param(
    @sql.PgParam::Json(Json::object(obj)),
  )
  // Mutate caller's map after construction.
  obj["k"] = Json::string("mutated")
  let extracted = query.params()
  match extracted[0] {
    @sql.PgParam::Json(Object(map)) => {
      assert_eq(map.get("k"), Some(Json::string("original")))
      // Mutating extracted map must not affect subsequent reads either.
      map["k"] = Json::string("tampered")
    }
    other => fail("expected Json object, got \{Repr(other)}")
  }
  match query.params()[0] {
    @sql.PgParam::Json(Object(map)) =>
      assert_eq(map.get("k"), Some(Json::string("original")))
    other => fail("expected Json object, got \{Repr(other)}")
  }
}
