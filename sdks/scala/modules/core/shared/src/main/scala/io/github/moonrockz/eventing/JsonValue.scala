package io.github.moonrockz.eventing

import scala.collection.mutable.ArrayBuffer

enum JsonParseError derives CanEqual:
  case UnexpectedEnd(position: Int)
  case UnexpectedChar(position: Int, char: Char)
  case InvalidEscape(position: Int, reason: String)
  case InvalidNumber(position: Int, token: String)
  case TrailingContent(position: Int)
  case NonFiniteNumber(value: Double)

sealed trait JsonValue derives CanEqual

object JsonValue:
  case object Null extends JsonValue
  final case class Bool(value: Boolean) extends JsonValue
  final class Num private[eventing] (val value: Double, val repr: Option[String]) extends JsonValue:
    override def equals(that: Any): Boolean = that match
      case other: Num =>
        java.lang.Double.doubleToLongBits(value) == java.lang.Double.doubleToLongBits(
          other.value
        ) && repr == other.repr
      case _ => false

    override def hashCode(): Int =
      val bits = java.lang.Double.doubleToLongBits(value)
      31 * (bits ^ (bits >>> 32)).toInt + repr.hashCode

    override def toString: String = s"Num($value, $repr)"

  object Num:
    private[eventing] def apply(value: Double, repr: Option[String] = None): Num =
      new Num(value, repr)

    def unapply(n: Num): Some[(Double, Option[String])] =
      Some((n.value, n.repr))

  final case class Str(value: String) extends JsonValue
  final case class Arr(values: Vector[JsonValue]) extends JsonValue
  final case class Obj(fields: Vector[(String, JsonValue)]) extends JsonValue

  def number(value: Double): Either[JsonParseError, JsonValue] =
    if value.isNaN || value.isInfinite then Left(JsonParseError.NonFiniteNumber(value))
    else Right(new JsonValue.Num(value, None))

  def fromLong(value: Long): JsonValue =
    new JsonValue.Num(value.toDouble, Some(value.toString))

  def fromInt(value: Int): JsonValue =
    new JsonValue.Num(value.toDouble, Some(value.toString))

  def obj(fields: (String, JsonValue)*): JsonValue =
    JsonValue.Obj(fields.toVector)

  def arr(values: JsonValue*): JsonValue =
    JsonValue.Arr(values.toVector)

  def parse(input: String): Either[JsonParseError, JsonValue] =
    val parser = new JsonParser(input)
    parser.parseDocument()

  def stringify(value: JsonValue): String =
    val sb = new StringBuilder(64)
    writeValue(value, sb)
    sb.toString

  private def writeValue(value: JsonValue, sb: StringBuilder): Unit =
    value match
      case JsonValue.Null => sb.append("null")
      case JsonValue.Bool(b) => sb.append(if b then "true" else "false")
      case JsonValue.Num(d, repr) =>
        repr match
          case Some(raw) => sb.append(raw)
          case None => sb.append(formatFiniteDouble(d))
      case JsonValue.Str(s) => writeString(s, sb)
      case JsonValue.Arr(values) =>
        sb.append('[')
        var i = 0
        val n = values.length
        while i < n do
          if i > 0 then sb.append(',')
          writeValue(values(i), sb)
          i += 1
        sb.append(']')
      case JsonValue.Obj(fields) =>
        sb.append('{')
        var i = 0
        val n = fields.length
        while i < n do
          if i > 0 then sb.append(',')
          val (k, v) = fields(i)
          writeString(k, sb)
          sb.append(':')
          writeValue(v, sb)
          i += 1
        sb.append('}')

  /** Deterministic cross-platform RFC 8259 finite Double formatting.
    *
    * Avoids JVM (`1.0`, `1.0E21`) vs Scala.js (`1`, `1e+21`) divergence: exact integer doubles in
    * `[-9007199254740991, 9007199254740991]` format without `.0`; `-0.0` formats as `0`; other
    * finite doubles normalize `E` to lowercase `e` and strip redundant `.0` before `e`.
    */
  def formatFiniteDouble(d: Double): String =
    if d == 0.0 then "0"
    else if d.isWhole && d >= -9007199254740991.0 && d <= 9007199254740991.0 then d.toLong.toString
    else
      val raw = java.lang.Double.toString(d)
      val eIdx = raw.indexOf('E')
      if eIdx >= 0 then
        val mantissa =
          val m = raw.substring(0, eIdx)
          if m.endsWith(".0") then m.substring(0, m.length - 2) else m
        val expStr = raw.substring(eIdx + 1)
        val exp = expStr.toInt
        if exp >= 0 then s"${mantissa}e+$exp" else s"${mantissa}e$exp"
      else if raw.endsWith(".0") then raw.substring(0, raw.length - 2)
      else raw

  private def writeString(s: String, sb: StringBuilder): Unit =
    sb.append('"')
    var i = 0
    val len = s.length
    while i < len do
      val c = s.charAt(i)
      c match
        case '"' => sb.append("\\\"")
        case '\\' => sb.append("\\\\")
        case '\b' => sb.append("\\b")
        case '\f' => sb.append("\\f")
        case '\n' => sb.append("\\n")
        case '\r' => sb.append("\\r")
        case '\t' => sb.append("\\t")
        case ch if ch < 0x20 =>
          sb.append("\\u00")
          val hex = "0123456789abcdef"
          sb.append(hex.charAt((ch >> 4) & 0xf))
          sb.append(hex.charAt(ch & 0xf))
        case ch => sb.append(ch)
      i += 1
    sb.append('"')

  extension (self: JsonValue)
    def asObject: Option[Vector[(String, JsonValue)]] = self match
      case JsonValue.Obj(fields) => Some(fields)
      case _ => None

    def field(name: String): Option[JsonValue] = self match
      case JsonValue.Obj(fields) =>
        var i = fields.length - 1
        var found: Option[JsonValue] = None
        while i >= 0 && found.isEmpty do
          if fields(i)._1 == name then found = Some(fields(i)._2)
          i -= 1
        found
      case _ => None

    def asString: Option[String] = self match
      case JsonValue.Str(s) => Some(s)
      case _ => None

    def asBoolean: Option[Boolean] = self match
      case JsonValue.Bool(b) => Some(b)
      case _ => None

    def asArray: Option[Vector[JsonValue]] = self match
      case JsonValue.Arr(vs) => Some(vs)
      case _ => None

    def asInt: Option[Int] = self match
      case JsonValue.Num(d, repr) =>
        repr match
          case Some(raw) => raw.toIntOption
          case None =>
            if d.isWhole && d >= Int.MinValue.toDouble && d <= Int.MaxValue.toDouble then
              Some(d.toInt)
            else None
      case _ => None

    def asDouble: Option[Double] = self match
      case JsonValue.Num(d, _) => Some(d)
      case _ => None

private final class JsonParser(input: String):
  private val len = input.length
  private var pos = 0

  def parseDocument(): Either[JsonParseError, JsonValue] =
    skipWs()
    parseValue().flatMap { value =>
      skipWs()
      if pos != len then Left(JsonParseError.TrailingContent(pos))
      else Right(value)
    }

  private def skipWs(): Unit =
    while pos < len do
      val c = input.charAt(pos)
      if c == ' ' || c == '\t' || c == '\n' || c == '\r' then pos += 1
      else return

  private def parseValue(): Either[JsonParseError, JsonValue] =
    skipWs()
    if pos >= len then Left(JsonParseError.UnexpectedEnd(pos))
    else
      input.charAt(pos) match
        case 'n' => parseLiteral("null", JsonValue.Null)
        case 't' => parseLiteral("true", JsonValue.Bool(true))
        case 'f' => parseLiteral("false", JsonValue.Bool(false))
        case '"' => parseString().map(JsonValue.Str(_))
        case '[' => parseArray()
        case '{' => parseObject()
        case c if c == '-' || (c >= '0' && c <= '9') => parseNumber()
        case c => Left(JsonParseError.UnexpectedChar(pos, c))

  private def parseLiteral(lit: String, value: JsonValue): Either[JsonParseError, JsonValue] =
    val litLen = lit.length
    if pos + litLen > len then Left(JsonParseError.UnexpectedEnd(pos))
    else if input.regionMatches(pos, lit, 0, litLen) then
      pos += litLen
      Right(value)
    else Left(JsonParseError.UnexpectedChar(pos, input.charAt(pos)))

  private def parseArray(): Either[JsonParseError, JsonValue] =
    pos += 1 // '['
    skipWs()
    if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
    if input.charAt(pos) == ']' then
      pos += 1
      return Right(JsonValue.Arr(Vector.empty))

    val buf = ArrayBuffer.empty[JsonValue]
    var done = false
    while !done do
      parseValue() match
        case Left(err) => return Left(err)
        case Right(v) => buf += v
      skipWs()
      if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
      input.charAt(pos) match
        case ',' =>
          pos += 1
          skipWs()
        case ']' =>
          pos += 1
          done = true
        case c => return Left(JsonParseError.UnexpectedChar(pos, c))
    Right(JsonValue.Arr(buf.toVector))

  private def parseObject(): Either[JsonParseError, JsonValue] =
    pos += 1 // '{'
    skipWs()
    if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
    if input.charAt(pos) == '}' then
      pos += 1
      return Right(JsonValue.Obj(Vector.empty))

    val buf = ArrayBuffer.empty[(String, JsonValue)]
    var done = false
    while !done do
      skipWs()
      if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
      if input.charAt(pos) != '"' then
        return Left(JsonParseError.UnexpectedChar(pos, input.charAt(pos)))
      val key = parseString() match
        case Left(err) => return Left(err)
        case Right(k) => k
      skipWs()
      if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
      if input.charAt(pos) != ':' then
        return Left(JsonParseError.UnexpectedChar(pos, input.charAt(pos)))
      pos += 1
      val value = parseValue() match
        case Left(err) => return Left(err)
        case Right(v) => v
      buf += ((key, value))
      skipWs()
      if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
      input.charAt(pos) match
        case ',' =>
          pos += 1
          skipWs()
        case '}' =>
          pos += 1
          done = true
        case c => return Left(JsonParseError.UnexpectedChar(pos, c))
    Right(JsonValue.Obj(buf.toVector))

  private def parseString(): Either[JsonParseError, String] =
    pos += 1 // opening '"'
    val sb = new StringBuilder
    while pos < len do
      val c = input.charAt(pos)
      if c == '"' then
        pos += 1
        return Right(sb.toString)
      else if c == '\\' then
        pos += 1
        if pos >= len then return Left(JsonParseError.UnexpectedEnd(pos))
        input.charAt(pos) match
          case '"' => sb.append('"'); pos += 1
          case '\\' => sb.append('\\'); pos += 1
          case '/' => sb.append('/'); pos += 1
          case 'b' => sb.append('\b'); pos += 1
          case 'f' => sb.append('\f'); pos += 1
          case 'n' => sb.append('\n'); pos += 1
          case 'r' => sb.append('\r'); pos += 1
          case 't' => sb.append('\t'); pos += 1
          case 'u' =>
            pos += 1
            parseHex4() match
              case Left(err) => return Left(err)
              case Right(codeUnit) => sb.append(codeUnit.toChar)
          case other =>
            return Left(JsonParseError.InvalidEscape(pos, s"unknown escape \\$other"))
      else if c < 0x20 then return Left(JsonParseError.UnexpectedChar(pos, c))
      else
        sb.append(c)
        pos += 1
    Left(JsonParseError.UnexpectedEnd(pos))

  private def parseHex4(): Either[JsonParseError, Int] =
    if pos + 4 > len then return Left(JsonParseError.UnexpectedEnd(pos))
    var acc = 0
    var i = 0
    while i < 4 do
      val c = input.charAt(pos + i)
      val digit =
        if c >= '0' && c <= '9' then c - '0'
        else if c >= 'a' && c <= 'f' then 10 + (c - 'a')
        else if c >= 'A' && c <= 'F' then 10 + (c - 'A')
        else return Left(JsonParseError.InvalidEscape(pos + i, s"invalid hex digit '$c'"))
      acc = (acc << 4) | digit
      i += 1
    pos += 4
    Right(acc)

  private def parseNumber(): Either[JsonParseError, JsonValue] =
    val start = pos
    if pos < len && input.charAt(pos) == '-' then pos += 1
    if pos >= len then return Left(JsonParseError.InvalidNumber(start, input.substring(start)))
    val firstDigit = input.charAt(pos)
    if firstDigit == '0' then pos += 1
    else if firstDigit >= '1' && firstDigit <= '9' then
      pos += 1
      while pos < len && input.charAt(pos) >= '0' && input.charAt(pos) <= '9' do pos += 1
    else return Left(JsonParseError.InvalidNumber(start, input.substring(start, pos + 1)))

    if pos < len && input.charAt(pos) == '.' then
      pos += 1
      val fracStart = pos
      while pos < len && input.charAt(pos) >= '0' && input.charAt(pos) <= '9' do pos += 1
      if pos == fracStart then
        return Left(JsonParseError.InvalidNumber(start, input.substring(start, pos)))

    if pos < len && (input.charAt(pos) == 'e' || input.charAt(pos) == 'E') then
      pos += 1
      if pos < len && (input.charAt(pos) == '+' || input.charAt(pos) == '-') then pos += 1
      val expStart = pos
      while pos < len && input.charAt(pos) >= '0' && input.charAt(pos) <= '9' do pos += 1
      if pos == expStart then
        return Left(JsonParseError.InvalidNumber(start, input.substring(start, pos)))

    val token = input.substring(start, pos)
    val parsed =
      try token.toDouble
      catch case _: NumberFormatException => Double.NaN
    if parsed.isNaN || parsed.isInfinite then Left(JsonParseError.InvalidNumber(start, token))
    else Right(JsonValue.Num(parsed, Some(token)))
