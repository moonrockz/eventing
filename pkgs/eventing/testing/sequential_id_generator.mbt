///|
let max_id_prefix_length : Int32 = 236

///|
/// Parse failure raised when constructing a `SequentialIdGenerator` with an invalid prefix.
#derive(Eq, Debug)
pub suberror SequentialIdGeneratorError {
  /// The supplied prefix is empty or contains only whitespace characters.
  EmptyPrefix(input~ : String)
  /// The supplied prefix has leading or trailing whitespace.
  SurroundingWhitespace(input~ : String)
  /// The supplied prefix contains an ASCII control character (`< 0x20` or `0x7F`).
  ControlCharacter(input~ : String)
  /// The supplied prefix exceeds the maximum length of 236 UTF-16 code units, which reserves
  /// room for `"-"` and any positive `Int64` sequence number within `EventId`'s 256-unit limit.
  PrefixTooLong(input~ : String, max_length~ : Int32, actual_length~ : Int32)
}

///|
fn parse_prefix(prefix : String) -> String raise SequentialIdGeneratorError {
  let mut has_non_whitespace = false
  let mut first_char : Char? = None
  let mut last_char : Char? = None
  let mut has_control = false
  for c in prefix {
    if first_char is None {
      first_char = Some(c)
    }
    last_char = Some(c)
    if !c.is_whitespace() {
      has_non_whitespace = true
    }
    if c.is_ascii_control() {
      has_control = true
    }
  }
  if !has_non_whitespace {
    raise SequentialIdGeneratorError::EmptyPrefix(input=prefix)
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if first.is_whitespace() || last.is_whitespace() {
        raise SequentialIdGeneratorError::SurroundingWhitespace(input=prefix)
      }
    _ => ()
  }
  if has_control {
    raise SequentialIdGeneratorError::ControlCharacter(input=prefix)
  }
  let len = prefix.length()
  if len > max_id_prefix_length {
    raise SequentialIdGeneratorError::PrefixTooLong(
      input=prefix,
      max_length=max_id_prefix_length,
      actual_length=len,
    )
  }
  prefix
}

///|
/// Deterministic sequential `EventId` generator test double producing `prefix-1`, `prefix-2`, ...
/// without reading ambient randomness or global mutable state.
pub struct SequentialIdGenerator {
  priv prefix : String
  priv mut counter : Int64
}

///|
/// Construct a `SequentialIdGenerator` with a validated `prefix` (default `"evt"`).
///
/// Rejects empty or whitespace-only prefixes, leading or trailing whitespace, ASCII control
/// characters, and prefixes longer than 236 UTF-16 code units so every generated `prefix-N`
/// identifier is a valid `EventId` by construction.
pub fn SequentialIdGenerator::SequentialIdGenerator(
  prefix~ : String = "evt",
) -> SequentialIdGenerator raise SequentialIdGeneratorError {
  SequentialIdGenerator::{ prefix: parse_prefix(prefix), counter: 0L, }
}

///|
/// Construct a `SequentialIdGenerator` with the default `"evt"` prefix.
pub fn SequentialIdGenerator::default() -> SequentialIdGenerator {
  SequentialIdGenerator::{ prefix: "evt", counter: 0L, }
}

///|
pub impl Default for SequentialIdGenerator with fn default() {
  SequentialIdGenerator::default()
}

///|
/// Return the validated prefix used for generated `EventId` values.
pub fn SequentialIdGenerator::prefix(self : SequentialIdGenerator) -> String {
  self.prefix
}

///|
/// Return the total number of `EventId` values generated so far.
pub fn SequentialIdGenerator::generated_count(
  self : SequentialIdGenerator,
) -> Int64 {
  self.counter
}

///|
/// Generate and return the next sequential `EventId` (`<prefix>-1`, `<prefix>-2`, ...).
pub fn SequentialIdGenerator::next(
  self : SequentialIdGenerator,
) -> @eventing.EventId {
  self.counter += 1L
  try! @eventing.EventId("\{self.prefix}-\{self.counter}")
}

///|
/// Return an `@eventing.IdGenerator` view backed by this `SequentialIdGenerator`.
pub fn SequentialIdGenerator::id_generator(
  self : SequentialIdGenerator,
) -> @eventing.IdGenerator {
  @eventing.IdGenerator(() => self.next())
}
