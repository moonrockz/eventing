///|
fn is_safe_unquoted_ident(text : String) -> Bool {
  if text.is_empty() || text.length() > 63 {
    return false
  }
  let mut first = true
  for ch in text {
    let c = ch.to_int()
    let alpha_or_under = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95
    let digit = c >= 48 && c <= 57
    if first {
      if !alpha_or_under {
        return false
      }
      first = false
    } else if !(alpha_or_under || digit) {
      return false
    }
  }
  true
}

///|
/// Valid `(PgSchemaName, TablePrefix?)` pair for DDL safety laws.
#derive(Debug)
priv struct DdlConfigInput {
  schema : ValidPgIdent
  prefix : ValidPrefixIdent?
}

///|
impl @quickcheck.Arbitrary for DdlConfigInput with fn arbitrary(size, rng) {
  let schema : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(size, rng)
  let use_none = rng.next_positive_int() % 5 == 0
  let prefix : ValidPrefixIdent? = if use_none {
    None
  } else {
    Some(@quickcheck.Arbitrary::arbitrary(size, rng))
  }
  { schema, prefix, }
}

///|
impl @quickcheck.Shrink for DdlConfigInput with fn shrink(self) {
  let out : Array[DdlConfigInput] = []
  for s in @quickcheck.Shrink::shrink(self.schema) {
    out.push({ schema: s, prefix: self.prefix, })
  }
  match self.prefix {
    Some(p) => {
      out.push({ schema: self.schema, prefix: None, })
      for sp in @quickcheck.Shrink::shrink(p) {
        out.push({ schema: self.schema, prefix: Some(sp), })
      }
    }
    None => ()
  }
  out.iter()
}

///|
test "law: DDL identifiers stay within 63 ASCII bytes, quote safely, and bootstrap statements remain idempotent" {
  @expect.for_all(
    (input : DdlConfigInput) => {
      let schema = @sql.PgSchemaName(input.schema.text())
      let prefix = match input.prefix {
        Some(p) => @sql.TablePrefix(p.text())
        None => @sql.TablePrefix::none()
      }
      let layout = @sql.PgSchemaLayout(schema~, table_prefix=prefix)
      let stmts = layout.bootstrap_statements()
      let expected_schema_quote = "\"" + schema.as_string() + "\""
      @expect.expect_all(s => {
        s
        .expect(is_safe_unquoted_ident(layout.streams_table_name()))
        .to_be_true()
        s
        .expect(is_safe_unquoted_ident(layout.events_table_name()))
        .to_be_true()
        s
        .expect(is_safe_unquoted_ident(layout.event_progression_table_name()))
        .to_be_true()
        s
        .expect(is_safe_unquoted_ident(layout.snapshots_table_name()))
        .to_be_true()
        s
        .expect(is_safe_unquoted_ident(layout.append_events_function_name()))
        .to_be_true()
        s
        .expect(is_safe_unquoted_ident(layout.streams_type_index_name()))
        .to_be_true()
        s.expect(stmts.length()).to_equal(7)
        s
        .expect(stmts[0])
        .to_equal("CREATE SCHEMA IF NOT EXISTS " + expected_schema_quote)
        s
        .expect(
          stmts[1].contains(
            "CREATE TABLE IF NOT EXISTS " + layout.streams_table(),
          ),
        )
        .to_be_true()
        s
        .expect(
          stmts[2].contains(
            "CREATE TABLE IF NOT EXISTS " + layout.events_table(),
          ),
        )
        .to_be_true()
        s
        .expect(
          stmts[3].contains(
            "CREATE INDEX IF NOT EXISTS \"" +
            layout.streams_type_index_name() +
            "\"",
          ),
        )
        .to_be_true()
        s
        .expect(
          stmts[4].contains(
            "CREATE TABLE IF NOT EXISTS " + layout.event_progression_table(),
          ),
        )
        .to_be_true()
        s
        .expect(
          stmts[5].contains(
            "CREATE TABLE IF NOT EXISTS " + layout.snapshots_table(),
          ),
        )
        .to_be_true()
        s
        .expect(
          stmts[6].contains(
            "CREATE OR REPLACE FUNCTION " + layout.append_events_function(),
          ),
        )
        .to_be_true()
      })
      for stmt in stmts {
        @expect.expect(@sql.escape_jsonb_operators(stmt)).to_equal(stmt)
      }
    },
    count=80,
    max_size=63,
    seed=20260710UL,
  )
}
