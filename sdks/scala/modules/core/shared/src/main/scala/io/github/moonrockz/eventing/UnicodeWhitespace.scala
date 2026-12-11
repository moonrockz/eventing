package io.github.moonrockz.eventing

private[eventing] object UnicodeWhitespace:
  final val MaxIdentifierLength: Int = 256

  enum Violation:
    case Empty
    case SurroundingWhitespace
    case ControlCharacter
    case TooLong(maxLength: Int, actualLength: Int)

  /** Exact port of MoonBit `Char::is_whitespace` (`lib/core/builtin/char.mbt`). */
  def isMoonBitWhitespace(cp: Int): Boolean =
    if cp <= 0x20 then cp == ' '.toInt || (cp >= 0x09 && cp <= 0x0d)
    else
      cp == 0x0085 ||
      cp == 0x00a0 ||
      cp == 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200a) ||
      cp == 0x2028 ||
      cp == 0x2029 ||
      cp == 0x202f ||
      cp == 0x205f ||
      cp == 0x3000

  /** Exact port of MoonBit `Char::is_ascii_control` (`lib/core/builtin/char.mbt`). */
  def isAsciiControl(cp: Int): Boolean =
    (cp >= 0x00 && cp <= 0x1f) || cp == 0x7f

  def parseIdentifierText(
      text: String,
      maxLength: Int = MaxIdentifierLength
  ): Either[Violation, String] =
    val len = text.length
    var i = 0
    var hasNonWhitespace = false
    var firstCp = -1
    var lastCp = -1
    var hasControl = false
    while i < len do
      val cp = text.codePointAt(i)
      if firstCp == -1 then firstCp = cp
      lastCp = cp
      if !isMoonBitWhitespace(cp) then hasNonWhitespace = true
      if isAsciiControl(cp) then hasControl = true
      i += Character.charCount(cp)

    if !hasNonWhitespace then Left(Violation.Empty)
    else if isMoonBitWhitespace(firstCp) || isMoonBitWhitespace(lastCp) then
      Left(Violation.SurroundingWhitespace)
    else if hasControl then Left(Violation.ControlCharacter)
    else if len > maxLength then Left(Violation.TooLong(maxLength, len))
    else Right(text)
