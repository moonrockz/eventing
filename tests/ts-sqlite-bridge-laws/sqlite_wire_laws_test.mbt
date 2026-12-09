///|
/// Property-based laws for `bindings/js/sqlite_wire` (+native+js).

///|
#derive(Debug)
priv struct ArbSqliteValue {
  variant : Int32
  b : Bool
  i32 : Int32
  i64 : Int64
  d_mode : Int32
  text : String
  bytes : Bytes
}

///|
impl @quickcheck.Arbitrary for ArbSqliteValue with fn arbitrary(size, rng) {
  let cap = if size <= 0 { 1 } else if size > 16 { 16 } else { size }
  let blen = rng.next_positive_int() % (cap + 1)
  let bytes = Bytes::makei(blen, _ => (rng.next_positive_int() % 256).to_byte())
  let i32 = match rng.next_positive_int() % 4 {
    0 => @int.MIN_VALUE
    1 => @int.MAX_VALUE
    2 => 0
    _ => rng.next_int()
  }
  let i64 = match rng.next_positive_int() % 4 {
    0 => @int64.MIN_VALUE
    1 => @int64.MAX_VALUE
    2 => 9_007_199_254_740_993L
    _ => rng.next_uint64().reinterpret_as_int64()
  }
  {
    variant: rng.next_positive_int() % 12,
    b: rng.next_positive_int() % 2 == 0,
    i32,
    i64,
    d_mode: rng.next_positive_int() % 5,
    text: "v-\{rng.next_positive_int() % 1000}",
    bytes,
  }
}

///|
impl @quickcheck.Shrink for ArbSqliteValue with fn shrink(_self) {
  [].iter()
}

///|
fn ArbSqliteValue::to_value(self : ArbSqliteValue) -> @moondb.Value {
  match self.variant {
    0 => Null
    1 => Bool(self.b)
    2 => Int(self.i32)
    3 => Int64(self.i64)
    4 => {
      let d : Double = match self.d_mode {
        0 => @double.not_a_number
        1 => @double.infinity
        2 => @double.neg_infinity
        3 => 0.0
        _ => 3.5
      }
      Double(d)
    }
    5 => Text(self.text)
    6 => Blob(self.bytes)
    7 => Time("2026-12-09T00:00:00Z")
    8 => Numeric("123.45")
    9 => Uuid(self.bytes)
    10 => Json("{\"x\":1}")
    _ => Array([Text(self.text), Null, Int64(self.i64)])
  }
}

///|
fn sqlite_values_equal(a : @moondb.Value, b : @moondb.Value) -> Bool {
  match (a, b) {
    (Double(x), Double(y)) => (x.is_nan() && y.is_nan()) || x == y
    (Array(xs), Array(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !sqlite_values_equal(xs[i], ys[i]) {
          return false
        }
      }
      true
    }
    _ => a == b
  }
}

///|
test "law: sqlite_wire round-trips all 12 @moondb.Value variants including NaN and +-Infinity" {
  @expect.for_all(
    (sample : ArbSqliteValue) => {
      let value = sample.to_value()
      let blobs = @wire.BlobTable::new()
      let encoded = @sqlite_wire.encode_value(value, blobs)
      let decoded = @sqlite_wire.decode_value(encoded, blobs)
      @expect.expect(sqlite_values_equal(decoded, value)).to_equal(true)
    },
    count=120,
    max_size=32,
    seed=2026120905UL,
  )
}

///|
test "golden vectors: sqlite section matches sqlite_wire codecs" {
  let root = @wire.expect_object(
    @wire.parse_json(@wire.golden_vectors_json),
    context="vectors.json",
  )
  let sqlite = @wire.expect_object(
    @wire.require_field(root, "sqlite"),
    context="sqlite",
  )
  for
    _, v in @wire.expect_object(
      @wire.require_field(sqlite, "journalModes"),
      context="journalModes",
    ) {
    assert_eq(
      @sqlite_wire.encode_journal_mode(@sqlite_wire.decode_journal_mode(v)),
      v,
    )
  }
  let blobs = @wire.BlobTable::from_blobs([b"\xde\xad\xbe\xef"])
  for
    _, v in @wire.expect_object(
      @wire.require_field(sqlite, "values"),
      context="values",
    ) {
    let out_b = @wire.BlobTable::new()
    assert_eq(
      @sqlite_wire.encode_value(@sqlite_wire.decode_value(v, blobs), out_b),
      v,
    )
  }
}
