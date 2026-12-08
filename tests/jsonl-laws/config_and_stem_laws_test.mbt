///|
let id_alphabet : ReadOnlyArray[Char] = [
  'a', 'b', 'c', 'x', 'y', 'z', 'A', 'B', 'C', 'X', 'Y', 'Z', '0', '1', '9', '-',
  '_', '/', '\\', ':', '.', '*', '?', '"', '<', '>', '|', ' ',
]

///|
let safe_edge_chars : ReadOnlyArray[Char] = [
  'a', 'z', 'A', 'Z', '0', '9', '/', ':', '_', '-',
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
/// Arbitrary valid StreamId text containing punctuation, slashes, spaces, and mixed case.
#derive(Debug)
priv struct ValidStreamText {
  chars : Array[Char]
}

///|
fn ValidStreamText::as_string(self : ValidStreamText) -> String {
  chars_to_string(self.chars)
}

///|
impl @quickcheck.Arbitrary for ValidStreamText with fn arbitrary(size, rng) {
  let max_len = clamp_int(size, 1, 128)
  let len = rng.next_positive_int() % max_len + 1
  let chars : Array[Char] = []
  chars.push(pick_char(safe_edge_chars, rng))
  for _ in 1..<len {
    chars.push(pick_char(id_alphabet, rng))
  }
  if chars.length() > 1 {
    chars[chars.length() - 1] = pick_char(safe_edge_chars, rng)
  }
  { chars, }
}

///|
impl @quickcheck.Shrink for ValidStreamText with fn shrink(self) {
  let out : Array[ValidStreamText] = []
  if self.chars.length() > 1 {
    out.push({ chars: [self.chars[0]], })
  }
  out.iter()
}

///|
/// Valid LockTimeout millisecond value in 0..=3_600_000.
#derive(Debug)
priv struct ValidLockTimeoutMs(Int32)

///|
impl @quickcheck.Arbitrary for ValidLockTimeoutMs with fn arbitrary(_, rng) {
  ValidLockTimeoutMs(rng.next_positive_int() % 3_600_001)
}

///|
impl @quickcheck.Shrink for ValidLockTimeoutMs with fn shrink(self) {
  let ValidLockTimeoutMs(v) = self
  if v > 0 {
    [ValidLockTimeoutMs(0), ValidLockTimeoutMs(v / 2)].iter()
  } else {
    [].iter()
  }
}

///|
/// Valid StaleLockTtl millisecond value in 1_000..=3_600_000.
#derive(Debug)
priv struct ValidStaleTtlMs(Int32)

///|
impl @quickcheck.Arbitrary for ValidStaleTtlMs with fn arbitrary(_, rng) {
  ValidStaleTtlMs(1_000 + rng.next_positive_int() % 3_599_001)
}

///|
impl @quickcheck.Shrink for ValidStaleTtlMs with fn shrink(self) {
  let ValidStaleTtlMs(v) = self
  if v > 1_000 {
    [ValidStaleTtlMs(1_000)].iter()
  } else {
    [].iter()
  }
}

///|
fn is_safe_stem_char(c : Char) -> Bool {
  let code = c.to_int()
  (code >= 'a'.to_int() && code <= 'z'.to_int()) ||
  (code >= '0'.to_int() && code <= '9'.to_int()) ||
  c == '-' ||
  c == '_'
}

///|
fn is_lower_hex(c : Char) -> Bool {
  let code = c.to_int()
  (code >= '0'.to_int() && code <= '9'.to_int()) ||
  (code >= 'a'.to_int() && code <= 'f'.to_int())
}

///|
test "Law: SafeFileStem always yields bounded ASCII [a-z0-9_-] ending in --<16hex>" {
  @expect.for_all(
    (raw : ValidStreamText) => {
      let sid = @eventing.StreamId(raw.as_string())
      let stem = @jsonl_core.SafeFileStem::for_stream(sid).as_string()
      let len = stem.length()
      let mut all_safe = true
      for c in stem {
        if !is_safe_stem_char(c) {
          all_safe = false
        }
      }
      let sep_idx = len - 18
      let has_sep = len >= 19 &&
        stem[sep_idx].to_int() == '-'.to_int() &&
        stem[sep_idx + 1].to_int() == '-'.to_int()
      let mut all_hex = has_sep
      if has_sep {
        for i in (sep_idx + 2)..<len {
          let ch = Int32::unsafe_to_char(stem[i].to_int())
          if !is_lower_hex(ch) {
            all_hex = false
          }
        }
      }
      @expect.expect_all(s => {
        s.expect(len >= 19 && len <= 66).to_be_true()
        s.expect(all_safe).to_be_true()
        s.expect(has_sep).to_be_true()
        s.expect(all_hex).to_be_true()
      })
    },
    count=150,
    max_size=128,
    seed=2026120801UL,
  )
}

///|
test "Law: SafeFileStem is deterministic and preserves case-only distinctions" {
  @expect.for_all(
    (raw : ValidStreamText) => {
      let text = raw.as_string()
      let sid = @eventing.StreamId(text)
      let stem1 = @jsonl_core.SafeFileStem::for_stream(sid)
      let stem2 = @jsonl_core.SafeFileStem::for_stream(sid)
      @expect.expect(stem1).to_equal(stem2)
      let lower_text = text.to_lower()
      let upper_text = text.to_upper()
      if lower_text != upper_text {
        let s_low = @eventing.StreamId(lower_text)
        let s_up = @eventing.StreamId(upper_text)
        @expect.expect(
          @jsonl_core.SafeFileStem::for_stream(s_low) !=
          @jsonl_core.SafeFileStem::for_stream(s_up),
        ).to_be_true()
      }
    },
    count=120,
    max_size=64,
    seed=2026120802UL,
  )
}

///|
test "Law: LockTimeout and StaleLockTtl accept every in-range value and round-trip millis" {
  @expect.for_all(
    (ms : ValidLockTimeoutMs) => {
      let ValidLockTimeoutMs(v) = ms
      let parsed = @jsonl_core.LockTimeout(v)
      @expect.expect(parsed.millis()).to_equal(v)
    },
    count=150,
    max_size=64,
    seed=2026120803UL,
  )
  @expect.for_all(
    (ms : ValidStaleTtlMs) => {
      let ValidStaleTtlMs(v) = ms
      let parsed = @jsonl_core.StaleLockTtl(v)
      @expect.expect(parsed.millis()).to_equal(v)
    },
    count=150,
    max_size=64,
    seed=2026120804UL,
  )
}

///|
test "Law: JsonlRootDir accepts any valid non-control trimmed path and round-trips" {
  @expect.for_all(
    (raw : ValidStreamText) => {
      let text = raw.as_string()
      let dir = @jsonl_core.JsonlRootDir(text)
      @expect.expect_all(s => {
        s.expect(dir.as_string()).to_equal(text)
        s.expect(Show::to_string(dir)).to_equal(text)
      })
    },
    count=120,
    max_size=64,
    seed=2026120805UL,
  )
}
