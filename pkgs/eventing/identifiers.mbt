///|
let max_identifier_length : Int32 = 256

///|
priv enum IdentifierViolation {
  Empty
  SurroundingWhitespace
  ControlCharacter
  TooLong(max_length~ : Int32, actual_length~ : Int32)
}

///|
fn parse_identifier_text(text : String) -> Result[String, IdentifierViolation] {
  let mut has_non_whitespace = false
  let mut first_char : Char? = None
  let mut last_char : Char? = None
  let mut has_control = false
  for c in text {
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
    return Err(Empty)
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if first.is_whitespace() || last.is_whitespace() {
        return Err(SurroundingWhitespace)
      }
    _ => ()
  }
  if has_control {
    return Err(ControlCharacter)
  }
  let len = text.length()
  if len > max_identifier_length {
    return Err(TooLong(max_length=max_identifier_length, actual_length=len))
  }
  Ok(text)
}

///|
/// Parse failure raised when constructing a `StreamId` from invalid text.
#derive(Eq, Debug)
pub suberror StreamIdError {
  /// The input string is empty or contains only whitespace characters.
  Empty(input~ : String)
  /// The input string has leading or trailing whitespace.
  SurroundingWhitespace(input~ : String)
  /// The input string contains an ASCII control character (`< 0x20` or `0x7F`).
  ControlCharacter(input~ : String)
  /// The input string exceeds the maximum length of 256 UTF-16 code units.
  TooLong(input~ : String, max_length~ : Int32, actual_length~ : Int32)
}

///|
/// A validated, non-empty identifier for an event stream.
#derive(Eq, Compare, Hash, Debug)
pub struct StreamId {
  priv value : String
}

///|
/// Parse raw text into a `StreamId`.
///
/// Rejects empty or whitespace-only text, leading or trailing whitespace, ASCII control
/// characters, and strings longer than 256 UTF-16 code units.
pub fn StreamId::StreamId(text : String) -> StreamId raise StreamIdError {
  match parse_identifier_text(text) {
    Ok(value) => StreamId::{ value, }
    Err(Empty) => raise StreamIdError::Empty(input=text)
    Err(SurroundingWhitespace) =>
      raise StreamIdError::SurroundingWhitespace(input=text)
    Err(ControlCharacter) => raise StreamIdError::ControlCharacter(input=text)
    Err(TooLong(max_length~, actual_length~)) =>
      raise StreamIdError::TooLong(input=text, max_length~, actual_length~)
  }
}

///|
/// Return the canonical text of this `StreamId`.
pub fn StreamId::as_string(self : StreamId) -> String {
  self.value
}

///|
pub impl Show for StreamId with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Parse failure raised when constructing an `EventId` from invalid text.
#derive(Eq, Debug)
pub suberror EventIdError {
  /// The input string is empty or contains only whitespace characters.
  Empty(input~ : String)
  /// The input string has leading or trailing whitespace.
  SurroundingWhitespace(input~ : String)
  /// The input string contains an ASCII control character (`< 0x20` or `0x7F`).
  ControlCharacter(input~ : String)
  /// The input string exceeds the maximum length of 256 UTF-16 code units.
  TooLong(input~ : String, max_length~ : Int32, actual_length~ : Int32)
}

///|
/// A validated, non-empty identifier for an event.
#derive(Eq, Compare, Hash, Debug)
pub struct EventId {
  priv value : String
}

///|
/// Parse raw text into an `EventId`.
///
/// Rejects empty or whitespace-only text, leading or trailing whitespace, ASCII control
/// characters, and strings longer than 256 UTF-16 code units.
pub fn EventId::EventId(text : String) -> EventId raise EventIdError {
  match parse_identifier_text(text) {
    Ok(value) => EventId::{ value, }
    Err(Empty) => raise EventIdError::Empty(input=text)
    Err(SurroundingWhitespace) =>
      raise EventIdError::SurroundingWhitespace(input=text)
    Err(ControlCharacter) => raise EventIdError::ControlCharacter(input=text)
    Err(TooLong(max_length~, actual_length~)) =>
      raise EventIdError::TooLong(input=text, max_length~, actual_length~)
  }
}

///|
/// Return the canonical text of this `EventId`.
pub fn EventId::as_string(self : EventId) -> String {
  self.value
}

///|
pub impl Show for EventId with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Parse failure raised when constructing an `EventType` from invalid text.
#derive(Eq, Debug)
pub suberror EventTypeError {
  /// The input string is empty or contains only whitespace characters.
  Empty(input~ : String)
  /// The input string has leading or trailing whitespace.
  SurroundingWhitespace(input~ : String)
  /// The input string contains an ASCII control character (`< 0x20` or `0x7F`).
  ControlCharacter(input~ : String)
  /// The input string exceeds the maximum length of 256 UTF-16 code units.
  TooLong(input~ : String, max_length~ : Int32, actual_length~ : Int32)
}

///|
/// A validated wire event type name decoupled from MoonBit compiler type names.
#derive(Eq, Compare, Hash, Debug)
pub struct EventType {
  priv value : String
}

///|
/// Parse raw text into an `EventType`.
///
/// Rejects empty or whitespace-only text, leading or trailing whitespace, ASCII control
/// characters, and strings longer than 256 UTF-16 code units.
pub fn EventType::EventType(text : String) -> EventType raise EventTypeError {
  match parse_identifier_text(text) {
    Ok(value) => EventType::{ value, }
    Err(Empty) => raise EventTypeError::Empty(input=text)
    Err(SurroundingWhitespace) =>
      raise EventTypeError::SurroundingWhitespace(input=text)
    Err(ControlCharacter) => raise EventTypeError::ControlCharacter(input=text)
    Err(TooLong(max_length~, actual_length~)) =>
      raise EventTypeError::TooLong(input=text, max_length~, actual_length~)
  }
}

///|
/// Return the canonical text of this `EventType`.
pub fn EventType::as_string(self : EventType) -> String {
  self.value
}

///|
pub impl Show for EventType with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Parse failure raised when constructing a `ContentType` from invalid text.
#derive(Eq, Debug)
pub suberror ContentTypeError {
  /// The input string is empty or contains only whitespace characters.
  Empty(input~ : String)
  /// The input string has leading or trailing whitespace.
  SurroundingWhitespace(input~ : String)
  /// The input string contains an ASCII control character (`< 0x20` or `0x7F`).
  ControlCharacter(input~ : String)
  /// The input string exceeds the maximum length of 256 UTF-16 code units.
  TooLong(input~ : String, max_length~ : Int32, actual_length~ : Int32)
  /// The input string does not match the required `type/subtype` token structure.
  InvalidFormat(input~ : String)
}

///|
/// A validated media type in `type/subtype` form for binary payloads.
#derive(Eq, Compare, Hash, Debug)
pub struct ContentType {
  priv value : String
}

///|
fn parse_content_type_text(text : String) -> String raise ContentTypeError {
  match parse_identifier_text(text) {
    Err(Empty) => raise ContentTypeError::Empty(input=text)
    Err(SurroundingWhitespace) =>
      raise ContentTypeError::SurroundingWhitespace(input=text)
    Err(ControlCharacter) =>
      raise ContentTypeError::ControlCharacter(input=text)
    Err(TooLong(max_length~, actual_length~)) =>
      raise ContentTypeError::TooLong(input=text, max_length~, actual_length~)
    Ok(value) => {
      let mut slash_count = 0
      let mut before_slash_len = 0
      let mut after_slash_len = 0
      for c in value {
        if c.is_whitespace() {
          raise ContentTypeError::InvalidFormat(input=text)
        }
        if c == '/' {
          slash_count += 1
        } else if slash_count == 0 {
          before_slash_len += 1
        } else {
          after_slash_len += 1
        }
      }
      if slash_count == 1 && before_slash_len > 0 && after_slash_len > 0 {
        value
      } else {
        raise ContentTypeError::InvalidFormat(input=text)
      }
    }
  }
}

///|
/// Parse raw text into a `ContentType`.
///
/// Requires a non-empty `type/subtype` structure with exactly one `/`, no whitespace,
/// no ASCII control characters, and length at most 256 UTF-16 code units.
pub fn ContentType::ContentType(
  text : String,
) -> ContentType raise ContentTypeError {
  ContentType::{ value: parse_content_type_text(text), }
}

///|
/// Return the canonical text of this `ContentType`.
pub fn ContentType::as_string(self : ContentType) -> String {
  self.value
}

///|
pub impl Show for ContentType with fn output(self, logger) {
  logger.write_string(self.value)
}
