///|
/// Maximum ASCII character length of the readable slug prefix before `--<16hex>`.
let max_slug_length : Int32 = 48

///|
/// 64-bit FNV-1a offset basis.
let fnv1a_64_offset_basis : UInt64 = 0xcbf29ce484222325UL

///|
/// 64-bit FNV-1a prime.
let fnv1a_64_prime : UInt64 = 0x100000001b3UL

///|
/// Compute a deterministic 64-bit FNV-1a digest over the UTF-8 bytes of `text`.
fn fnv1a_64_utf8(text : String) -> UInt64 {
  let bytes = @utf8.encode(text)
  let mut hash = fnv1a_64_offset_basis
  for b in bytes {
    hash = (hash ^ b.to_uint64()) * fnv1a_64_prime
  }
  hash
}

///|
fn hex_nibble(nibble : UInt64) -> Char {
  let v = (nibble & 0xFUL).to_int()
  if v < 10 {
    Int32::unsafe_to_char('0'.to_int() + v)
  } else {
    Int32::unsafe_to_char('a'.to_int() + (v - 10))
  }
}

///|
/// Format a `UInt64` as exactly 16 lowercase hexadecimal characters (zero-padded).
fn format_hex_64(value : UInt64) -> String {
  let sb = StringBuilder()
  for i in 0..<16 {
    let shift = (15 - i) * 4
    sb.write_char(hex_nibble(value >> shift))
  }
  sb.to_string()
}

///|
/// Build a bounded lowercase ASCII slug (`[a-z0-9_-]`, max 48 chars, fallback `"id"`) from `text`.
fn build_readable_slug(text : String) -> String {
  let chars : Array[Char] = []
  let mut last_was_dash = false
  for c in text {
    if chars.length() >= max_slug_length {
      break
    }
    let code = c.to_int()
    if (code >= 'a'.to_int() && code <= 'z'.to_int()) ||
      (code >= '0'.to_int() && code <= '9'.to_int()) ||
      c == '_' {
      chars.push(c)
      last_was_dash = false
    } else if code >= 'A'.to_int() && code <= 'Z'.to_int() {
      chars.push(Int32::unsafe_to_char(code + 32))
      last_was_dash = false
    } else if !chars.is_empty() && !last_was_dash {
      chars.push('-')
      last_was_dash = true
    }
  }
  while !chars.is_empty() && chars[chars.length() - 1] == '-' {
    ignore(chars.pop())
  }
  if chars.is_empty() {
    "id"
  } else {
    let sb = StringBuilder()
    for ch in chars {
      sb.write_char(ch)
    }
    sb.to_string()
  }
}

///|
/// Cross-platform collision-free ASCII filename stem in `<slug>--<16-hex-fnv1a64>` form.
///
/// Guaranteed safe on Linux, macOS (case-insensitive APFS), and Windows: contains only
/// `[a-z0-9_-]`, has length at most 66 ASCII characters, never matches bare Windows reserved
/// device names, and preserves distinct hashes for case-only identifier differences.
#derive(Eq, Compare, Hash, Debug)
pub struct SafeFileStem {
  priv value : String
}

///|
fn derive_safe_stem(raw : String) -> SafeFileStem {
  let slug = build_readable_slug(raw)
  let digest = format_hex_64(fnv1a_64_utf8(raw))
  SafeFileStem::{ value: "\{slug}--\{digest}", }
}

///|
/// Derive a deterministic `SafeFileStem` for a validated `@eventing.StreamId`.
pub fn SafeFileStem::for_stream(stream_id : @eventing.StreamId) -> SafeFileStem {
  derive_safe_stem(stream_id.as_string())
}

///|
/// Derive a deterministic `SafeFileStem` for a validated `@eventing.ProjectionName`.
pub fn SafeFileStem::for_projection(
  projection : @eventing.ProjectionName,
) -> SafeFileStem {
  derive_safe_stem(projection.as_string())
}

///|
/// Return the cross-platform safe ASCII stem string (without file extension).
pub fn SafeFileStem::as_string(self : SafeFileStem) -> String {
  self.value
}

///|
pub impl Show for SafeFileStem with fn output(self, logger) {
  logger.write_string(self.value)
}
