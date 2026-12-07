///|
fn is_sql_ident_unit(u : UInt16) -> Bool {
  let c = u.to_int()
  (c >= 65 && c <= 90) ||
  (c >= 97 && c <= 122) ||
  (c >= 48 && c <= 57) ||
  c == 95 ||
  c == 36
}

///|
fn is_dollar_tag_start_unit(u : UInt16) -> Bool {
  let c = u.to_int()
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
}

///|
fn is_dollar_tag_body_unit(u : UInt16) -> Bool {
  let c = u.to_int()
  is_dollar_tag_start_unit(u) || (c >= 48 && c <= 57)
}

///|
/// Return the closing `$` index of a PostgreSQL dollar-quote opening tag starting at `start`,
/// or `-1` when `sql[start:]` does not begin a valid dollar-quote delimiter (for example `$1`).
fn dollar_quote_tag_end(sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  if start + 1 >= n {
    return -1
  }
  let next = sql[start + 1]
  if next == '$' {
    return start + 1
  }
  if !is_dollar_tag_start_unit(next) {
    return -1
  }
  let mut i = start + 2
  while i < n {
    let ch = sql[i]
    if ch == '$' {
      return i
    }
    if !is_dollar_tag_body_unit(ch) {
      return -1
    }
    i += 1
  }
  -1
}

///|
/// Find the first index `>= from` where `needle` matches inside `hay`, or `-1`.
fn find_slice(hay : String, needle : StringView, from : Int32) -> Int32 {
  let hn = hay.length()
  let nn = needle.length()
  if nn == 0 {
    return from
  }
  let mut i = from
  while i + nn <= hn {
    let mut j = 0
    while j < nn && hay[i + j] == needle[j] {
      j += 1
    }
    if j == nn {
      return i
    }
    i += 1
  }
  -1
}

///|
/// Escape unquoted PostgreSQL JSONB existence operators (`?`, `?|`, `?&`) into `moonpostgres`-safe
/// doubled forms (`??`, `??|`, `??&`).
///
/// All input SQL is assumed to use PostgreSQL-native `$1`, `$2`, ... positional bind placeholders
/// rather than `?` placeholders. Lexes and preserves verbatim:
/// - Single-quoted string literals (`'...'`, including `''` escapes)
/// - PostgreSQL escape string literals (`E'...'` / `e'...'`, including `\'` and `\\` escapes)
/// - Double-quoted identifiers (`"..."`, including `""` escapes)
/// - Dollar-quoted string blocks (`$$...$$` and `$tag$...$tag$`)
/// - Line comments (`-- ...`) and nested block comments (`/* ... */`)
/// - Positional parameter placeholders (`$1`, `$2`, ...)
pub fn escape_jsonb_operators(sql : String) -> String {
  let sb = StringBuilder()
  let n = sql.length()
  let mut i = 0
  let mut copy_from = 0
  while i < n {
    let c = sql[i]
    if (c == 'E' || c == 'e') &&
      i + 1 < n &&
      sql[i + 1] == '\'' &&
      (i == 0 || !is_sql_ident_unit(sql[i - 1])) {
      // Escape string literal: E'...' with backslash and '' escapes
      i += 2
      while i < n {
        let d = sql[i]
        if d == '\\' && i + 1 < n {
          i += 2
          continue
        }
        if d == '\'' {
          if i + 1 < n && sql[i + 1] == '\'' {
            i += 2
            continue
          }
          i += 1
          break
        }
        i += 1
      }
    } else if c == '\'' {
      // Standard SQL single-quoted string literal: '' escapes a quote
      i += 1
      while i < n {
        if sql[i] == '\'' {
          if i + 1 < n && sql[i + 1] == '\'' {
            i += 2
            continue
          }
          i += 1
          break
        }
        i += 1
      }
    } else if c == '"' {
      // Double-quoted identifier: "" escapes a quote
      i += 1
      while i < n {
        if sql[i] == '"' {
          if i + 1 < n && sql[i + 1] == '"' {
            i += 2
            continue
          }
          i += 1
          break
        }
        i += 1
      }
    } else if c == '$' {
      let tag_end = dollar_quote_tag_end(sql, i)
      if tag_end < 0 {
        i += 1
      } else {
        let tag = sql[i:tag_end + 1]
        let body_start = tag_end + 1
        let close = find_slice(sql, tag, body_start)
        if close < 0 {
          i = n
        } else {
          i = close + tag.length()
        }
      }
    } else if c == '-' && i + 1 < n && sql[i + 1] == '-' {
      // Line comment until newline or EOF
      i += 2
      while i < n && sql[i] != '\n' {
        i += 1
      }
    } else if c == '/' && i + 1 < n && sql[i + 1] == '*' {
      // Nested PostgreSQL block comment
      i += 2
      let mut depth = 1
      while i < n && depth > 0 {
        if i + 1 < n && sql[i] == '/' && sql[i + 1] == '*' {
          depth += 1
          i += 2
        } else if i + 1 < n && sql[i] == '*' && sql[i + 1] == '/' {
          depth -= 1
          i += 2
        } else {
          i += 1
        }
      }
    } else if c == '?' {
      if i > copy_from {
        sb.write_view(sql[copy_from:i])
      }
      if i + 1 < n && sql[i + 1] == '|' {
        sb.write_string("??|")
        i += 2
      } else if i + 1 < n && sql[i + 1] == '&' {
        sb.write_string("??&")
        i += 2
      } else {
        sb.write_string("??")
        i += 1
      }
      copy_from = i
    } else {
      i += 1
    }
  }
  if copy_from < n {
    sb.write_view(sql[copy_from:n])
  }
  sb.to_string()
}

///|
/// Unescaped PostgreSQL SQL text using `$1`, `$2`, ... positional placeholders and native
/// JSONB existence operators (`?`, `?|`, `?&`).
///
/// Free-form SQL text has no structural validation rule here; call `RawSql::prepare` to cross
/// the type boundary into `PgSql` exactly once without risk of double-escaping.
#derive(Eq, Debug)
pub struct RawSql {
  priv text : String
}

///|
/// Wrap raw PostgreSQL SQL text in a `RawSql` value prior to JSONB operator escaping.
pub fn RawSql::RawSql(text : String) -> RawSql {
  RawSql::{ text, }
}

///|
/// Return the underlying raw SQL text.
pub fn RawSql::as_string(self : RawSql) -> String {
  self.text
}

///|
/// Escape unquoted JSONB existence operators (`?`, `?|`, `?&` -> `??`, `??|`, `??&`) and
/// produce a prepared `PgSql` value ready for `moonpostgres`.
pub fn RawSql::prepare(self : RawSql) -> PgSql {
  PgSql::{ text: escape_jsonb_operators(self.text), }
}

///|
/// Prepared PostgreSQL SQL text whose unquoted JSONB existence operators (`?`, `?|`, `?&`)
/// have been escaped once into `??`, `??|`, and `??&` for `moonpostgres`.
///
/// Private fields enforce the `RawSql` -> `PgSql` boundary so already-escaped SQL cannot be
/// accidentally double-escaped.
#derive(Eq, Debug)
pub struct PgSql {
  priv text : String
}

///|
/// Return the prepared SQL text ready to send to `moonpostgres`.
pub fn PgSql::as_string(self : PgSql) -> String {
  self.text
}

///|
pub impl Show for PgSql with fn output(self, logger) {
  logger.write_string(self.text)
}

///|
fn clone_json(value : @json.Json) -> @json.Json {
  match value {
    Null | True | False | Number(_) | String(_) => value
    Array(items) => @json.Json::array(items.map(clone_json))
    Object(entries) => {
      let copy : Map[String, @json.Json] = Map([])
      for key, entry in entries {
        copy[key] = clone_json(entry)
      }
      @json.Json::object(copy)
    }
  }
}

///|
/// A typed immutable bind parameter value carried by a `PgQuery`.
///
/// Keeps the pure four-target `sql` package decoupled from driver-specific value types while
/// preserving full PostgreSQL scalar, binary, JSON, and array expressiveness.
#derive(Eq, Debug)
pub(all) enum PgParam {
  /// SQL `NULL`.
  Null
  /// SQL `BOOLEAN`.
  Bool(Bool)
  /// SQL `INTEGER` (`INT4`).
  Int(Int32)
  /// SQL `BIGINT` (`INT8`).
  Int64(Int64)
  /// SQL `DOUBLE PRECISION` (`FLOAT8`).
  Double(Double)
  /// SQL `TEXT`.
  Text(String)
  /// SQL `BYTEA`.
  Bytes(Bytes)
  /// SQL `JSONB` / `JSON`.
  Json(@json.Json)
  /// SQL array (`T[]`) of nested `PgParam` elements.
  Array(ReadOnlyArray[PgParam])
}

///|
/// Return a deep copy of this `PgParam` with nested JSON collections isolated from external mutation.
pub fn PgParam::clone(self : PgParam) -> PgParam {
  match self {
    Null | Bool(_) | Int(_) | Int64(_) | Double(_) | Text(_) | Bytes(_) => self
    Json(value) => Json(clone_json(value))
    Array(items) => {
      let copied = Array::makei(items.length(), fn(idx) { items[idx].clone() })
      Array(ReadOnlyArray::from_array(copied))
    }
  }
}

///|
#derive(Eq, Debug)
priv enum QuerySegment {
  Sql(String)
  Param(PgParam)
}

///|
/// Immutable PostgreSQL query builder separating SQL text fragments from typed bind parameters.
///
/// Calling `.sql(fragment)` escapes unquoted JSONB existence operators (`?`, `?|`, `?&`) within
/// that SQL fragment, while `.param(value)` appends a typed bind parameter rendered as the next
/// sequential `$1`, `$2`, ... placeholder. Confusion between bind placeholders and JSONB operators
/// is unrepresentable by construction.
#derive(Eq, Debug)
pub struct PgQuery {
  priv segments : ReadOnlyArray[QuerySegment]
}

///|
/// Construct an empty immutable `PgQuery`.
pub fn PgQuery::PgQuery() -> PgQuery {
  PgQuery::{ segments: [], }
}

///|
/// Return an empty immutable `PgQuery` (identity element for `PgQuery::append`).
pub fn PgQuery::empty() -> PgQuery {
  PgQuery::{ segments: [], }
}

///|
/// Construct a `PgQuery` initialized with one SQL fragment whose JSONB existence operators are escaped.
pub fn PgQuery::from_sql(fragment : String) -> PgQuery {
  PgQuery::empty().sql(fragment)
}

///|
/// Return a new `PgQuery` with `fragment` appended after escaping unquoted JSONB existence operators,
/// leaving `self` unchanged.
///
/// Each fragment should contain complete lexical tokens (do not split a string literal across calls).
pub fn PgQuery::sql(self : PgQuery, fragment : String) -> PgQuery {
  if fragment.is_empty() {
    return self
  }
  let escaped = escape_jsonb_operators(fragment)
  let len = self.segments.length()
  if len > 0 {
    match self.segments[len - 1] {
      Sql(prev) => {
        let next : Array[QuerySegment] = Array(capacity=len)
        for i in 0..<(len - 1) {
          next.push(self.segments[i])
        }
        next.push(QuerySegment::Sql(prev + escaped))
        return PgQuery::{ segments: ReadOnlyArray::from_array(next), }
      }
      Param(_) => ()
    }
  }
  let next : Array[QuerySegment] = Array(capacity=len + 1)
  for seg in self.segments {
    next.push(seg)
  }
  next.push(QuerySegment::Sql(escaped))
  PgQuery::{ segments: ReadOnlyArray::from_array(next), }
}

///|
/// Return a new `PgQuery` with a typed bind parameter appended as the next positional placeholder
/// (`$n`) outside JSONB operator escaping, leaving `self` unchanged.
pub fn PgQuery::param(self : PgQuery, value : PgParam) -> PgQuery {
  let next : Array[QuerySegment] = Array(capacity=self.segments.length() + 1)
  for seg in self.segments {
    next.push(seg)
  }
  next.push(QuerySegment::Param(value.clone()))
  PgQuery::{ segments: ReadOnlyArray::from_array(next), }
}

///|
/// Concatenate two `PgQuery` values into a new `PgQuery`, automatically renumbering all positional
/// placeholders (`$1`, `$2`, ...) sequentially without mutating either input.
pub fn PgQuery::append(self : PgQuery, other : PgQuery) -> PgQuery {
  if other.segments.is_empty() {
    return self
  }
  if self.segments.is_empty() {
    return other
  }
  let left_len = self.segments.length()
  let right_len = other.segments.length()
  let next : Array[QuerySegment] = Array(capacity=left_len + right_len)
  match (self.segments[left_len - 1], other.segments[0]) {
    (Sql(left_tail), Sql(right_head)) => {
      for i in 0..<(left_len - 1) {
        next.push(self.segments[i])
      }
      next.push(QuerySegment::Sql(left_tail + right_head))
      for i in 1..<right_len {
        next.push(other.segments[i])
      }
    }
    _ => {
      for seg in self.segments {
        next.push(seg)
      }
      for seg in other.segments {
        next.push(seg)
      }
    }
  }
  PgQuery::{ segments: ReadOnlyArray::from_array(next), }
}

///|
/// Render this `PgQuery` into a prepared `PgSql` with sequential `$1`, `$2`, ... placeholders and
/// escaped JSONB existence operators.
pub fn PgQuery::to_pg_sql(self : PgQuery) -> PgSql {
  let sb = StringBuilder()
  let mut param_index = 0
  for seg in self.segments {
    match seg {
      Sql(text) => sb.write_string(text)
      Param(_) => {
        param_index += 1
        sb.write_char('$')
        sb.write_string(param_index.to_string())
      }
    }
  }
  PgSql::{ text: sb.to_string(), }
}

///|
/// Return the ordered bind parameters of this `PgQuery` as an immutable `ReadOnlyArray[PgParam]`,
/// with nested JSON values defensively cloned.
pub fn PgQuery::params(self : PgQuery) -> ReadOnlyArray[PgParam] {
  let out : Array[PgParam] = []
  for seg in self.segments {
    match seg {
      Sql(_) => ()
      Param(value) => out.push(value.clone())
    }
  }
  ReadOnlyArray::from_array(out)
}

///|
/// Return the number of positional bind parameters in this `PgQuery`.
pub fn PgQuery::param_count(self : PgQuery) -> Int32 {
  let mut count = 0
  for seg in self.segments {
    match seg {
      Sql(_) => ()
      Param(_) => count += 1
    }
  }
  count
}
