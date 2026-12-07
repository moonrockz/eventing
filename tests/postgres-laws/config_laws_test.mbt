///|
let pg_start_chars : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p',
  'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z', 'A', 'B', 'C', 'D', 'E', 'F',
  'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V',
  'W', 'X', 'Y', 'Z', '_',
]

///|
let pg_body_chars : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p',
  'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z', 'A', 'B', 'C', 'D', 'E', 'F',
  'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V',
  'W', 'X', 'Y', 'Z', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '_',
]

///|
let pg_bad_chars : ReadOnlyArray[Char] = [
  ' ', ';', '"', '\'', '-', '.', '/', '\\', '\u{00}', '\n', '\t', '\u{7F}', '?',
  '$',
]

///|
let ascii_digits : ReadOnlyArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
]

///|
fn pick_char(
  alphabet : ReadOnlyArray[Char],
  rng : @quickcheck.RandomState,
) -> Char {
  alphabet[rng.next_positive_int() % alphabet.length()]
}

///|
fn clamp_int(value : Int32, lo : Int32, hi : Int32) -> Int32 {
  if value < lo {
    lo
  } else if value > hi {
    hi
  } else {
    value
  }
}

///|
fn chars_to_string(chars : Array[Char]) -> String {
  let sb = StringBuilder()
  for ch in chars {
    sb.write_char(ch)
  }
  sb.to_string()
}

///|
/// Valid PostgreSQL identifier `[A-Za-z_][A-Za-z0-9_]*` of length 1..=63.
#derive(Debug)
priv struct ValidPgIdent {
  chars : Array[Char]
}

///|
fn ValidPgIdent::text(self : ValidPgIdent) -> String {
  chars_to_string(self.chars)
}

///|
impl @quickcheck.Arbitrary for ValidPgIdent with fn arbitrary(size, rng) {
  let max_len = clamp_int(size, 1, 63)
  let len = rng.next_positive_int() % max_len + 1
  let chars : Array[Char] = []
  chars.push(pick_char(pg_start_chars, rng))
  for _ in 1..<len {
    chars.push(pick_char(pg_body_chars, rng))
  }
  { chars, }
}

///|
impl @quickcheck.Shrink for ValidPgIdent with fn shrink(self) {
  let out : Array[ValidPgIdent] = []
  let len = self.chars.length()
  if len > 1 {
    out.push({ chars: [self.chars[0]], })
    if len > 2 {
      let half = len / 2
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
/// Valid non-empty `TablePrefix` text `[A-Za-z_][A-Za-z0-9_]*` of length 1..=45.
#derive(Debug)
priv struct ValidPrefixIdent {
  chars : Array[Char]
}

///|
fn ValidPrefixIdent::text(self : ValidPrefixIdent) -> String {
  chars_to_string(self.chars)
}

///|
impl @quickcheck.Arbitrary for ValidPrefixIdent with fn arbitrary(size, rng) {
  let max_len = clamp_int(size, 1, 45)
  let len = rng.next_positive_int() % max_len + 1
  let chars : Array[Char] = []
  chars.push(pick_char(pg_start_chars, rng))
  for _ in 1..<len {
    chars.push(pick_char(pg_body_chars, rng))
  }
  { chars, }
}

///|
impl @quickcheck.Shrink for ValidPrefixIdent with fn shrink(self) {
  let out : Array[ValidPrefixIdent] = []
  let len = self.chars.length()
  if len > 1 {
    out.push({ chars: [self.chars[0]], })
    if len > 2 {
      let half = len / 2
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
/// Valid identifier with one disallowed character injected at a deterministic position.
#derive(Debug)
priv struct BadCharIdentInput {
  left : ValidPrefixIdent
  right : ValidPrefixIdent
  bad_index : Int32
}

///|
impl @quickcheck.Arbitrary for BadCharIdentInput with fn arbitrary(size, rng) {
  let half = clamp_int(size / 2, 1, 16)
  let left : ValidPrefixIdent = @quickcheck.Arbitrary::arbitrary(half, rng)
  let right : ValidPrefixIdent = @quickcheck.Arbitrary::arbitrary(half, rng)
  let bad_index = rng.next_positive_int() % pg_bad_chars.length()
  { left, right, bad_index, }
}

///|
impl @quickcheck.Shrink for BadCharIdentInput with fn shrink(self) {
  let out : Array[BadCharIdentInput] = []
  for l in @quickcheck.Shrink::shrink(self.left) {
    out.push({ left: l, right: self.right, bad_index: self.bad_index, })
  }
  for r in @quickcheck.Shrink::shrink(self.right) {
    out.push({ left: self.left, right: r, bad_index: self.bad_index, })
  }
  out.iter()
}

///|
/// Strictly positive `Int64` duration (`>= 1`).
#derive(Debug)
priv struct PositiveMillis {
  millis : Int64
}

///|
impl @quickcheck.Arbitrary for PositiveMillis with fn arbitrary(size, rng) {
  let cap : Int64 = if size <= 0 { 1L } else { size.to_int64() * 10_000L }
  let raw = rng.next_uint64(limit=cap.reinterpret_as_uint64())
  { millis: raw.reinterpret_as_int64() + 1L, }
}

///|
impl @quickcheck.Shrink for PositiveMillis with fn shrink(self) {
  let out : Array[PositiveMillis] = []
  if self.millis > 1L {
    out.push({ millis: 1L, })
    let half = self.millis / 2L
    if half > 1L {
      out.push({ millis: half, })
    }
  }
  out.iter()
}

///|
/// Non-positive `Int64` duration (`<= 0`).
#derive(Debug)
priv struct NonPositiveMillis {
  millis : Int64
}

///|
impl @quickcheck.Arbitrary for NonPositiveMillis with fn arbitrary(size, rng) {
  let mode = rng.next_positive_int() % 8
  if mode == 0 {
    { millis: 0L, }
  } else if mode == 1 {
    { millis: @int64.MIN_VALUE, }
  } else {
    let cap : Int64 = if size <= 0 { 1L } else { size.to_int64() * 10_000L }
    let mag = rng
      .next_uint64(limit=cap.reinterpret_as_uint64())
      .reinterpret_as_int64()
    { millis: -mag, }
  }
}

///|
impl @quickcheck.Shrink for NonPositiveMillis with fn shrink(self) {
  let out : Array[NonPositiveMillis] = []
  if self.millis < 0L {
    out.push({ millis: 0L, })
    if self.millis < -1L {
      out.push({ millis: -1L, })
      out.push({ millis: self.millis / 2L, })
    }
  }
  out.iter()
}

///|
/// Valid pool bounds (`0 <= min <= max`, `max >= 1`).
#derive(Debug)
priv struct ValidPoolBounds {
  min_connections : Int32
  max_connections : Int32
  timeout : PositiveMillis
}

///|
impl @quickcheck.Arbitrary for ValidPoolBounds with fn arbitrary(size, rng) {
  let cap = clamp_int(size, 1, 256)
  let max_connections = rng.next_positive_int() % cap + 1
  let min_connections = rng.next_positive_int() % (max_connections + 1)
  let timeout : PositiveMillis = @quickcheck.Arbitrary::arbitrary(size, rng)
  { min_connections, max_connections, timeout, }
}

///|
impl @quickcheck.Shrink for ValidPoolBounds with fn shrink(self) {
  let out : Array[ValidPoolBounds] = []
  if self.min_connections > 0 {
    out.push({
      min_connections: 0,
      max_connections: self.max_connections,
      timeout: self.timeout,
    })
  }
  if self.max_connections > 1 && self.min_connections < self.max_connections {
    out.push({
      min_connections: self.min_connections,
      max_connections: self.max_connections - 1,
      timeout: self.timeout,
    })
  }
  for t in @quickcheck.Shrink::shrink(self.timeout) {
    out.push({
      min_connections: self.min_connections,
      max_connections: self.max_connections,
      timeout: t,
    })
  }
  out.iter()
}

///|
test "law: PgSchemaName and PgChannelName round-trip, quote safely, and preserve ordering" {
  @expect.for_all(
    (pair : (ValidPgIdent, ValidPgIdent)) => {
      let a = pair.0.text()
      let b = pair.1.text()
      let s_a = @sql.PgSchemaName(a)
      let s_b = @sql.PgSchemaName(b)
      let c_a = @sql.PgChannelName(a)
      let c_b = @sql.PgChannelName(b)
      let expected_ord = a.compare(b)
      @expect.expect_all(s => {
        s.expect(s_a.as_string()).to_equal(a)
        s.expect(Show::to_string(s_a)).to_equal(a)
        s.expect(s_a.quoted()).to_equal("\"" + a + "\"")
        s.expect(@sql.PgSchemaName(s_a.as_string())).to_equal(s_a)
        s.expect(Compare::compare(s_a, s_b)).to_equal(expected_ord)
        s.expect(c_a.as_string()).to_equal(a)
        s.expect(Show::to_string(c_a)).to_equal(a)
        s.expect(c_a.quoted()).to_equal("\"" + a + "\"")
        s.expect(@sql.PgChannelName(c_a.as_string())).to_equal(c_a)
        s.expect(Compare::compare(c_a, c_b)).to_equal(expected_ord)
      })
    },
    count=80,
    max_size=63,
    seed=20260701UL,
  )
}

///|
test "law: TablePrefix round-trips valid prefixes up to 45 bytes and preserves ordering" {
  @expect.for_all(
    (pair : (ValidPrefixIdent, ValidPrefixIdent)) => {
      let a = pair.0.text()
      let b = pair.1.text()
      let p_a = @sql.TablePrefix(a)
      let p_b = @sql.TablePrefix(b)
      @expect.expect_all(s => {
        s.expect(p_a.as_string()).to_equal(a)
        s.expect(Show::to_string(p_a)).to_equal(a)
        s.expect(p_a.is_empty()).to_be_false()
        s.expect(@sql.TablePrefix(p_a.as_string())).to_equal(p_a)
        s.expect(Compare::compare(p_a, p_b)).to_equal(a.compare(b))
      })
    },
    count=80,
    max_size=45,
    seed=20260702UL,
  )
}

///|
test "law: unsafe characters, digit starts, and overlong inputs are rejected by all PG identifier parsers" {
  @expect.for_all(
    (input : BadCharIdentInput) => {
      let bad_ch = pg_bad_chars[input.bad_index]
      let injected = input.left.text() + bad_ch.to_string() + input.right.text()
      let digit_led = ascii_digits[input.bad_index % ascii_digits.length()].to_string() +
        input.left.text()
      let pad_64 = StringBuilder()
      for _ in 0..<64 {
        pad_64.write_char('x')
      }
      let over_63 = pad_64.to_string() + input.left.text()
      let pad_46 = StringBuilder()
      for _ in 0..<46 {
        pad_46.write_char('p')
      }
      let over_45 = pad_46.to_string() + input.left.text()
      try ignore(@sql.PgSchemaName(injected)) catch {
        @sql.PgConfigError::InvalidIdentifierCharacter(
          field=@sql.PgIdentifierField::Schema,
          input=actual,
          ch=actual_ch,
        ) => {
          @expect.expect(actual).to_equal(injected)
          @expect.expect(actual_ch).to_equal(bad_ch)
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierCharacter for PgSchemaName")
      }
      try ignore(@sql.PgChannelName(injected)) catch {
        @sql.PgConfigError::InvalidIdentifierCharacter(
          field=@sql.PgIdentifierField::Channel,
          input=actual,
          ch=actual_ch,
        ) => {
          @expect.expect(actual).to_equal(injected)
          @expect.expect(actual_ch).to_equal(bad_ch)
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierCharacter for PgChannelName")
      }
      try ignore(@sql.TablePrefix(injected)) catch {
        @sql.PgConfigError::InvalidIdentifierCharacter(
          field=@sql.PgIdentifierField::Prefix,
          input=actual,
          ch=actual_ch,
        ) => {
          @expect.expect(actual).to_equal(injected)
          @expect.expect(actual_ch).to_equal(bad_ch)
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierCharacter for TablePrefix")
      }
      try ignore(@sql.PgSchemaName(digit_led)) catch {
        @sql.PgConfigError::InvalidIdentifierStart(
          field=@sql.PgIdentifierField::Schema,
          input=actual,
        ) => @expect.expect(actual).to_equal(digit_led)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierStart for PgSchemaName")
      }
      try ignore(@sql.PgChannelName(digit_led)) catch {
        @sql.PgConfigError::InvalidIdentifierStart(
          field=@sql.PgIdentifierField::Channel,
          input=actual,
        ) => @expect.expect(actual).to_equal(digit_led)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierStart for PgChannelName")
      }
      try ignore(@sql.TablePrefix(digit_led)) catch {
        @sql.PgConfigError::InvalidIdentifierStart(
          field=@sql.PgIdentifierField::Prefix,
          input=actual,
        ) => @expect.expect(actual).to_equal(digit_led)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidIdentifierStart for TablePrefix")
      }
      try ignore(@sql.PgSchemaName(over_63)) catch {
        @sql.PgConfigError::IdentifierTooLong(
          field=@sql.PgIdentifierField::Schema,
          input=actual,
          max_bytes=63,
          actual_bytes=len,
        ) => {
          @expect.expect(actual).to_equal(over_63)
          @expect.expect(len).to_equal(over_63.length())
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected IdentifierTooLong for PgSchemaName")
      }
      try ignore(@sql.TablePrefix(over_45)) catch {
        @sql.PgConfigError::IdentifierTooLong(
          field=@sql.PgIdentifierField::Prefix,
          input=actual,
          max_bytes=45,
          actual_bytes=len,
        ) => {
          @expect.expect(actual).to_equal(over_45)
          @expect.expect(len).to_equal(over_45.length())
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected IdentifierTooLong for TablePrefix")
      }
    },
    count=80,
    max_size=32,
    seed=20260703UL,
  )
}

///|
test "law: DurationMillis and PoolConfig enforce numeric invariants" {
  @expect.for_all(
    (bounds : ValidPoolBounds) => {
      let timeout = @sql.DurationMillis(bounds.timeout.millis)
      let pool = @sql.PoolConfig(
        min_connections=bounds.min_connections,
        max_connections=bounds.max_connections,
        acquire_timeout=timeout,
      )
      @expect.expect_all(s => {
        s.expect(timeout.millis()).to_equal(bounds.timeout.millis)
        s.expect(pool.min_connections()).to_equal(bounds.min_connections)
        s.expect(pool.max_connections()).to_equal(bounds.max_connections)
        s.expect(pool.acquire_timeout()).to_equal(timeout)
      })
      // Swapping into min > max must always fail with MinExceedsMaxConnections.
      let invalid_min = bounds.max_connections + 1
      try
        ignore(
          @sql.PoolConfig(
            min_connections=invalid_min,
            max_connections=bounds.max_connections,
            acquire_timeout=timeout,
          ),
        )
      catch {
        @sql.PgConfigError::MinExceedsMaxConnections(
          min_connections=m,
          max_connections=x,
        ) => {
          @expect.expect(m).to_equal(invalid_min)
          @expect.expect(x).to_equal(bounds.max_connections)
        }
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected MinExceedsMaxConnections")
      }
    },
    count=80,
    max_size=64,
    seed=20260704UL,
  )
  @expect.for_all(
    (bad : NonPositiveMillis) => {
      try ignore(@sql.DurationMillis(bad.millis)) catch {
        @sql.PgConfigError::NonPositiveDuration(millis=actual) =>
          @expect.expect(actual).to_equal(bad.millis)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected NonPositiveDuration")
      }
      let neg_int = if bad.millis == @int64.MIN_VALUE {
        @int.MIN_VALUE
      } else {
        clamp_int(bad.millis.to_int(), @int.MIN_VALUE, 0)
      }
      try
        ignore(@sql.PoolConfig(min_connections=0, max_connections=neg_int))
      catch {
        @sql.PgConfigError::NonPositiveMaxConnections(max_connections=actual) =>
          @expect.expect(actual).to_equal(neg_int)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected NonPositiveMaxConnections")
      }
    },
    count=80,
    max_size=64,
    seed=20260705UL,
  )
}

///|
test "law: AdvisoryLockKey::for_projection is deterministic and PgStoreConfig builders are immutable" {
  @expect.for_all(
    (pair : (ValidPgIdent, ValidPgIdent)) => {
      let schema_a = @sql.PgSchemaName(pair.0.text())
      let schema_b = @sql.PgSchemaName(pair.1.text())
      let proj = @eventing.ProjectionName(pair.1.text())
      let key1 = @sql.AdvisoryLockKey::for_projection(schema_a, proj)
      let key2 = @sql.AdvisoryLockKey::for_projection(schema_a, proj)
      let channel = @sql.PgChannelName(pair.1.text())
      let base = @sql.PgStoreConfig(
        clock=@eventing.Clock::fixed(@eventing.Timestamp::zero()),
        schema=schema_a,
      )
      let derived = base
        .with_schema(schema_b)
        .with_notify_channel(Some(channel))
      @expect.expect_all(s => {
        s.expect(key1).to_equal(key2)
        s.expect(key1.to_int64()).to_equal(key2.to_int64())
        s.expect(base.schema()).to_equal(schema_a)
        s.expect(base.notify_channel()).to_equal(None)
        s.expect(derived.schema()).to_equal(schema_b)
        s.expect(derived.notify_channel()).to_equal(Some(channel))
      })
    },
    count=80,
    max_size=63,
    seed=20260706UL,
  )
}
