///|
let literal_body_chars : ReadOnlyArray[Char] = [
  'a', 'b', 'c', '1', '2', ' ', '?', '|', '&', '$', ':', '_', '-', '!',
]

///|
/// Literal text that may contain `?`, `?|`, `?&`, and `$1` but no quotes or newlines.
#derive(Debug)
priv struct SafeSpanText {
  chars : Array[Char]
}

///|
fn SafeSpanText::text(self : SafeSpanText) -> String {
  chars_to_string(self.chars)
}

///|
impl @quickcheck.Arbitrary for SafeSpanText with fn arbitrary(size, rng) {
  let max_len = clamp_int(size, 1, 32)
  let len = rng.next_positive_int() % max_len + 1
  let chars : Array[Char] = []
  for _ in 0..<len {
    chars.push(pick_char(literal_body_chars, rng))
  }
  { chars, }
}

///|
impl @quickcheck.Shrink for SafeSpanText with fn shrink(self) {
  let out : Array[SafeSpanText] = []
  if self.chars.length() > 1 {
    out.push({ chars: [self.chars[0]], })
    let half = self.chars.length() / 2
    if half > 1 {
      let shrunk : Array[Char] = []
      for i in 0..<half {
        shrunk.push(self.chars[i])
      }
      out.push({ chars: shrunk, })
    }
  }
  out.iter()
}

///|
/// Mixed SQL predicate carrying JSONB operators, positional parameters, and protected spans.
#derive(Debug)
priv struct MixedSqlInput {
  col : ValidPgIdent
  literal : SafeSpanText
  dollar_body : SafeSpanText
  comment : SafeSpanText
  op_kind : Int32
  param_a : Int32
  param_b : Int32
}

///|
impl @quickcheck.Arbitrary for MixedSqlInput with fn arbitrary(size, rng) {
  let col : ValidPgIdent = @quickcheck.Arbitrary::arbitrary(
    clamp_int(size, 1, 16),
    rng,
  )
  let literal : SafeSpanText = @quickcheck.Arbitrary::arbitrary(size, rng)
  let dollar_body : SafeSpanText = @quickcheck.Arbitrary::arbitrary(size, rng)
  let comment : SafeSpanText = @quickcheck.Arbitrary::arbitrary(size, rng)
  let op_kind = rng.next_positive_int() % 3
  let param_a = rng.next_positive_int() % 20 + 1
  let param_b = rng.next_positive_int() % 20 + 1
  { col, literal, dollar_body, comment, op_kind, param_a, param_b, }
}

///|
impl @quickcheck.Shrink for MixedSqlInput with fn shrink(self) {
  let out : Array[MixedSqlInput] = []
  for c in @quickcheck.Shrink::shrink(self.col) {
    out.push({ ..self, col: c, })
  }
  for l in @quickcheck.Shrink::shrink(self.literal) {
    out.push({ ..self, literal: l, })
  }
  for d in @quickcheck.Shrink::shrink(self.dollar_body) {
    out.push({ ..self, dollar_body: d, })
  }
  out.iter()
}

///|
/// Model reference for `PgQuery` composition laws.
#derive(Debug)
priv struct QuerySpec {
  fragments : Array[String]
  values : Array[Int32]
}

///|
fn QuerySpec::build(self : QuerySpec) -> @sql.PgQuery {
  let mut q = @sql.PgQuery::empty()
  for i in 0..<self.values.length() {
    q = q.sql(self.fragments[i]).param(@sql.PgParam::Int(self.values[i]))
  }
  q.sql(self.fragments[self.values.length()])
}

///|
let query_fragment_choices : ReadOnlyArray[String] = [
  "SELECT ", " WHERE metadata ? ", " AND data ?| ", " AND data ?& ", " AND note = 'ok?' AND x = ",
  " AND body = $$q?$$ AND y = ", " ORDER BY id", "",
]

///|
impl @quickcheck.Arbitrary for QuerySpec with fn arbitrary(size, rng) {
  let param_count = rng.next_positive_int() % clamp_int(size, 1, 6)
  let fragments : Array[String] = []
  let values : Array[Int32] = []
  for _ in 0..<param_count {
    fragments.push(
      query_fragment_choices[rng.next_positive_int() %
      query_fragment_choices.length()],
    )
    values.push(rng.next_positive_int() % 1000)
  }
  fragments.push(
    query_fragment_choices[rng.next_positive_int() %
    query_fragment_choices.length()],
  )
  { fragments, values, }
}

///|
impl @quickcheck.Shrink for QuerySpec with fn shrink(self) {
  let out : Array[QuerySpec] = []
  if !self.values.is_empty() {
    let next_len = self.values.length() - 1
    let fragments : Array[String] = []
    let values : Array[Int32] = []
    for i in 0..<next_len {
      fragments.push(self.fragments[i])
      values.push(self.values[i])
    }
    fragments.push(self.fragments[next_len])
    out.push({ fragments, values, })
  }
  out.iter()
}

///|
test "law: escape_jsonb_operators leaves quoted literals, dollar quotes, identifiers, and comments untouched" {
  @expect.for_all(
    (input : MixedSqlInput) => {
      let lit = input.literal.text()
      // Dollar-quote body must not accidentally contain our chosen closing tag `$law$`.
      let dbody = input.dollar_body.text()
      let cmt = input.comment.text()
      let sql = "SELECT '" +
        lit +
        "', '" +
        lit +
        "''" +
        lit +
        "', E'" +
        lit +
        "', $law$" +
        dbody +
        "$law$, \"" +
        lit +
        "\" -- " +
        cmt +
        "\n/* " +
        cmt +
        " */"
      let escaped = @sql.escape_jsonb_operators(sql)
      let prepared = @sql.RawSql(sql).prepare()
      @expect.expect_all(s => {
        s.expect(escaped).to_equal(sql)
        s.expect(prepared.as_string()).to_equal(sql)
      })
    },
    count=80,
    max_size=32,
    seed=20260720UL,
  )
}

///|
test "law: escape_jsonb_operators escapes only unquoted ?, ?|, ?& while preserving $n positional placeholders" {
  @expect.for_all(
    (input : MixedSqlInput) => {
      let (raw_op, escaped_op) = match input.op_kind {
        0 => ("?", "??")
        1 => ("?|", "??|")
        _ => ("?&", "??&")
      }
      let p1 = "$" + input.param_a.to_string()
      let p2 = "$" + input.param_b.to_string()
      let col = input.col.text()
      let lit = input.literal.text()
      let raw = "UPDATE tbl SET val = " +
        p1 +
        ", label = '" +
        lit +
        "' WHERE " +
        col +
        " " +
        raw_op +
        " " +
        p2
      let expected = "UPDATE tbl SET val = " +
        p1 +
        ", label = '" +
        lit +
        "' WHERE " +
        col +
        " " +
        escaped_op +
        " " +
        p2
      let actual = @sql.escape_jsonb_operators(raw)
      @expect.expect_all(s => {
        s.expect(actual).to_equal(expected)
        s.expect(@sql.RawSql(raw).prepare().as_string()).to_equal(expected)
      })
    },
    count=100,
    max_size=32,
    seed=20260721UL,
  )
}

///|
test "law: PgQuery forms a Monoid with sequential $1..$n placeholder renumbering" {
  @expect.for_all(
    (triple : (QuerySpec, QuerySpec, QuerySpec)) => {
      let a = triple.0.build()
      let b = triple.1.build()
      let c = triple.2.build()
      let empty = @sql.PgQuery::empty()
      let left_assoc = a.append(b).append(c)
      let right_assoc = a.append(b.append(c))
      let total_params = a.param_count() + b.param_count() + c.param_count()
      let rendered = left_assoc.to_pg_sql().as_string()
      @expect.expect_all(s => {
        // Monoid identity laws
        s.expect(empty.append(a)).to_equal(a)
        s.expect(a.append(empty)).to_equal(a)
        // Monoid associativity law
        s.expect(left_assoc).to_equal(right_assoc)
        s.expect(left_assoc.to_pg_sql()).to_equal(right_assoc.to_pg_sql())
        s.expect(left_assoc.params()).to_equal(right_assoc.params())
        // Parameter accounting
        s.expect(left_assoc.param_count()).to_equal(total_params)
        s.expect(left_assoc.params().length()).to_equal(total_params)
      })
      // Every sequential placeholder `$1..$total_params` appears in the rendered SQL.
      for idx in 1..<=total_params {
        @expect.expect(rendered.contains("$" + idx.to_string())).to_be_true()
      }
    },
    count=80,
    max_size=6,
    seed=20260722UL,
  )
}
