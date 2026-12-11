///|
/// Four-target wire codecs for PostgreSQL `@sql.PgParam`, `@sql.RawSql`, `@sql.PgSql`,
/// `@sql.PgQuery`, and `PgStatementDto`.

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
fn dollar_quote_tag_end(sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  if start + 1 >= n {
    return -1
  }
  let next = sql.code_unit_at(start + 1)
  if next == '$' {
    return start + 1
  }
  if !is_dollar_tag_start_unit(next) {
    return -1
  }
  let mut i = start + 2
  while i < n {
    let ch = sql.code_unit_at(i)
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
fn find_slice(hay : String, needle : StringView, from : Int32) -> Int32 {
  let hn = hay.length()
  let nn = needle.length()
  if nn == 0 {
    return from
  }
  let mut i = from
  while i + nn <= hn {
    let mut j = 0
    while j < nn && hay.code_unit_at(i + j) == needle.code_unit_at(j) {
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
/// Skip one SQL literal or comment starting at `i` if present, returning the index after it or `-1`.
fn scan_sql_protected_token(sql : String, start : Int32) -> Int32 {
  let n = sql.length()
  let c = sql.code_unit_at(start)
  if (c == 'E' || c == 'e') &&
    start + 1 < n &&
    sql.code_unit_at(start + 1) == '\'' &&
    (start == 0 || !is_sql_ident_unit(sql.code_unit_at(start - 1))) {
    let mut i = start + 2
    while i < n {
      let d = sql.code_unit_at(i)
      if d == '\\' && i + 1 < n {
        i += 2
        continue
      }
      if d == '\'' {
        if i + 1 < n && sql.code_unit_at(i + 1) == '\'' {
          i += 2
          continue
        }
        return i + 1
      }
      i += 1
    }
    return n
  }
  if c == '\'' {
    let mut i = start + 1
    while i < n {
      if sql.code_unit_at(i) == '\'' {
        if i + 1 < n && sql.code_unit_at(i + 1) == '\'' {
          i += 2
          continue
        }
        return i + 1
      }
      i += 1
    }
    return n
  }
  if c == '"' {
    let mut i = start + 1
    while i < n {
      if sql.code_unit_at(i) == '"' {
        if i + 1 < n && sql.code_unit_at(i + 1) == '"' {
          i += 2
          continue
        }
        return i + 1
      }
      i += 1
    }
    return n
  }
  if c == '$' {
    let tag_end = dollar_quote_tag_end(sql, start)
    if tag_end >= 0 {
      let tag = sql[start:tag_end + 1]
      let close = find_slice(sql, tag, tag_end + 1)
      if close < 0 {
        return n
      }
      return close + tag.length()
    }
    return -1
  }
  if c == '-' && start + 1 < n && sql.code_unit_at(start + 1) == '-' {
    let mut i = start + 2
    while i < n && sql.code_unit_at(i) != '\n' {
      i += 1
    }
    return i
  }
  if c == '/' && start + 1 < n && sql.code_unit_at(start + 1) == '*' {
    let mut i = start + 2
    let mut depth = 1
    while i < n && depth > 0 {
      if i + 1 < n &&
        sql.code_unit_at(i) == '/' &&
        sql.code_unit_at(i + 1) == '*' {
        depth += 1
        i += 2
      } else if i + 1 < n &&
        sql.code_unit_at(i) == '*' &&
        sql.code_unit_at(i + 1) == '/' {
        depth -= 1
        i += 2
      } else {
        i += 1
      }
    }
    return i
  }
  -1
}

///|
/// Invert `@sql.escape_jsonb_operators` on already-prepared `PgSql` text, collapsing unquoted
/// `??` pairs into `?` while preserving literals and comments verbatim. Rejects lone unquoted `?`.
fn unescape_pg_sql_text(sql : String) -> String raise @wire.WireDecodeError {
  let sb = StringBuilder()
  let n = sql.length()
  let mut i = 0
  let mut copy_from = 0
  while i < n {
    let next_protected = scan_sql_protected_token(sql, i)
    if next_protected >= 0 {
      i = next_protected
      continue
    }
    if sql.code_unit_at(i) == '?' {
      if i + 1 >= n || sql.code_unit_at(i + 1) != '?' {
        raise @wire.WireDecodeError::InvalidDomainValue(
          field="sql",
          reason="unescaped '?' in prepared PgSql",
        )
      }
      if i > copy_from {
        sb.write_view(sql[copy_from:i])
      }
      sb.write_char('?')
      i += 2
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
/// Encode a `@sql.PgParam` as externally tagged camelCase JSON + binary sidecar for `Bytes`.
pub fn encode_pg_param(param : @sql.PgParam, blobs : @wire.BlobTable) -> Json {
  match param {
    Null => @wire.tag_unit("null")
    Bool(b) => @wire.tag_value("bool", Json::boolean(b))
    Int(i) => @wire.tag_value("int", @wire.encode_int32(i))
    Int64(n) => @wire.tag_value("int64", @wire.encode_int64(n))
    Double(d) => @wire.tag_value("double", @wire.encode_double(d))
    Text(s) => @wire.tag_value("text", Json::string(s))
    Bytes(bytes) => {
      let idx = blobs.push(bytes)
      @wire.tag_value(
        "bytes",
        @wire.obj([("blobIndex", @wire.encode_int32(idx))]),
      )
    }
    Json(j) => @wire.tag_value("json", @wire.clone_json(j))
    Array(items) => {
      let encoded : Array[Json] = []
      for item in items {
        encoded.push(encode_pg_param(item, blobs))
      }
      @wire.tag_value("array", Json::array(encoded))
    }
  }
}

///|
/// Decode a `@sql.PgParam` from externally tagged camelCase JSON + binary sidecar.
pub fn decode_pg_param(
  value : Json,
  blobs : @wire.BlobTable,
) -> @sql.PgParam raise @wire.WireDecodeError {
  let (tag, inner) = @wire.expect_tagged(value, context="PgParam")
  match tag {
    "null" => {
      @wire.expect_unit_payload(inner, context="PgParam.null")
      @sql.PgParam::Null
    }
    "bool" => @sql.PgParam::Bool(@wire.expect_bool(inner, field="bool"))
    "int" => @sql.PgParam::Int(@wire.expect_int32(inner, field="int"))
    "int64" => @sql.PgParam::Int64(@wire.expect_int64(inner, field="int64"))
    "double" => @sql.PgParam::Double(@wire.expect_double(inner, field="double"))
    "text" => @sql.PgParam::Text(@wire.expect_string(inner, field="text"))
    "bytes" => {
      let map = @wire.expect_object(inner, context="PgParam.bytes")
      let idx = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @sql.PgParam::Bytes(blobs.get(idx))
    }
    "json" => @sql.PgParam::Json(@wire.clone_json(inner))
    "array" => {
      let arr = @wire.expect_array(inner, field="array")
      let items : Array[@sql.PgParam] = []
      for item in arr {
        items.push(decode_pg_param(item, blobs))
      }
      @sql.PgParam::Array(ReadOnlyArray::from_array(items))
    }
    _ => raise @wire.WireDecodeError::InvalidVariant(context="PgParam", tag~)
  }
}

///|
/// Encode a `@sql.RawSql` as a JSON string.
pub fn encode_raw_sql(raw : @sql.RawSql) -> Json {
  Json::string(raw.as_string())
}

///|
/// Decode a `@sql.RawSql` from a JSON string.
pub fn decode_raw_sql(value : Json) -> @sql.RawSql raise @wire.WireDecodeError {
  @sql.RawSql(@wire.expect_string(value, field="sql"))
}

///|
/// Encode a prepared `@sql.PgSql` as a JSON string.
pub fn encode_pg_sql(pg_sql : @sql.PgSql) -> Json {
  Json::string(pg_sql.as_string())
}

///|
/// Decode a prepared `@sql.PgSql` from a JSON string, verifying JSONB operator escaping and
/// reconstructing a genuine `@sql.PgSql` without double-escaping.
pub fn decode_pg_sql(value : Json) -> @sql.PgSql raise @wire.WireDecodeError {
  let prepared_text = @wire.expect_string(value, field="sql")
  let unescaped = unescape_pg_sql_text(prepared_text)
  @sql.RawSql(unescaped).prepare()
}

///|
/// Encode a `@sql.PgQuery` as `{"sql": "<PgSql>", "params": [...]}`.
pub fn encode_pg_query(query : @sql.PgQuery, blobs : @wire.BlobTable) -> Json {
  let encoded_params : Array[Json] = []
  for param in query.params() {
    encoded_params.push(encode_pg_param(param, blobs))
  }
  @wire.obj([
    ("sql", encode_pg_sql(query.to_pg_sql())),
    ("params", Json::array(encoded_params)),
  ])
}

///|
/// Parse a positive positional placeholder `$N` starting at `start` (where `sql[start] == '$'`).
/// Returns `(placeholder_index, next_char_index)` or `None`.
fn parse_dollar_placeholder(sql : String, start : Int32) -> (Int32, Int32)? {
  let n = sql.length()
  if start + 1 >= n {
    return None
  }
  let first = sql.code_unit_at(start + 1).to_int()
  if first < 49 || first > 57 {
    return None
  }
  let mut acc = first - 48
  let mut i = start + 2
  while i < n {
    let cu = sql.code_unit_at(i).to_int()
    if cu < 48 || cu > 57 {
      break
    }
    if acc > (2147483647 - (cu - 48)) / 10 {
      return None
    }
    acc = acc * 10 + (cu - 48)
    i += 1
  }
  Some((acc, i))
}

///|
/// Decode a `@sql.PgQuery` from `{"sql": "<PgSql>", "params": [...]}` back into a genuine
/// `@sql.PgQuery` preserving escaped JSONB operators and sequential `$1..$n` placeholders.
pub fn decode_pg_query(
  value : Json,
  blobs : @wire.BlobTable,
) -> @sql.PgQuery raise @wire.WireDecodeError {
  let map = @wire.expect_object(value, context="PgQuery")
  let sql_text = @wire.expect_string(
    @wire.require_field(map, "sql"),
    field="sql",
  )
  let raw_params = @wire.expect_array(
    @wire.require_field(map, "params"),
    field="params",
  )
  let params : Array[@sql.PgParam] = []
  for item in raw_params {
    params.push(decode_pg_param(item, blobs))
  }
  let mut query = @sql.PgQuery::empty()
  let mut frag = StringBuilder()
  let n = sql_text.length()
  let mut i = 0
  let mut next_param_idx = 1
  while i < n {
    let next_protected = scan_sql_protected_token(sql_text, i)
    if next_protected >= 0 {
      frag.write_view(sql_text[i:next_protected])
      i = next_protected
      continue
    }
    let c = sql_text.code_unit_at(i)
    if c == '?' {
      if i + 1 >= n || sql_text.code_unit_at(i + 1) != '?' {
        raise @wire.WireDecodeError::InvalidDomainValue(
          field="sql",
          reason="unescaped '?' in PgQuery SQL",
        )
      }
      frag.write_char('?')
      i += 2
      continue
    }
    if c == '$' && next_param_idx <= params.length() {
      if parse_dollar_placeholder(sql_text, i) is Some((idx, end_i)) &&
        idx == next_param_idx {
        let pending = frag.to_string()
        if !pending.is_empty() {
          query = query.sql(pending)
          frag = StringBuilder()
        }
        query = query.param(params[next_param_idx - 1])
        next_param_idx += 1
        i = end_i
        continue
      }
    }
    frag.write_view(sql_text[i:i + 1])
    i += 1
  }
  let tail = frag.to_string()
  if !tail.is_empty() {
    query = query.sql(tail)
  }
  if next_param_idx - 1 != params.length() {
    raise @wire.WireDecodeError::InvalidDomainValue(
      field="params",
      reason="expected \{params.length()} sequential placeholders in PgQuery, matched \{next_param_idx - 1}",
    )
  }
  query
}

///|
/// Encode a `PgStatementDto` as externally tagged camelCase JSON:
/// `{"query": PgQuery}` | `{"rawSql": {"sql": RawSql, "params": [...]}}` |
/// `{"prepared": {"sql": PgSql, "params": [...]}}`.
pub fn encode_pg_statement_dto(
  stmt : PgStatementDto,
  blobs : @wire.BlobTable,
) -> Json {
  match stmt {
    Query(q) => @wire.tag_value("query", encode_pg_query(q, blobs))
    RawSql(sql~, params~) => {
      let encoded_params : Array[Json] = []
      for p in params {
        encoded_params.push(encode_pg_param(p, blobs))
      }
      @wire.tag_value(
        "rawSql",
        @wire.obj([
          ("sql", encode_raw_sql(sql)),
          ("params", Json::array(encoded_params)),
        ]),
      )
    }
    Prepared(sql~, params~) => {
      let encoded_params : Array[Json] = []
      for p in params {
        encoded_params.push(encode_pg_param(p, blobs))
      }
      @wire.tag_value(
        "prepared",
        @wire.obj([
          ("sql", encode_pg_sql(sql)),
          ("params", Json::array(encoded_params)),
        ]),
      )
    }
  }
}

///|
/// Decode a `PgStatementDto` from externally tagged camelCase JSON + binary sidecar.
pub fn decode_pg_statement_dto(
  value : Json,
  blobs : @wire.BlobTable,
) -> PgStatementDto raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="PgStatementDto")
  match tag {
    "query" => PgStatementDto::Query(decode_pg_query(payload, blobs))
    "rawSql" => {
      let map = @wire.expect_object(payload, context="PgStatementDto.rawSql")
      let sql = decode_raw_sql(@wire.require_field(map, "sql"))
      let raw_params = @wire.expect_array(
        @wire.require_field(map, "params"),
        field="params",
      )
      let params : Array[@sql.PgParam] = []
      for item in raw_params {
        params.push(decode_pg_param(item, blobs))
      }
      PgStatementDto::RawSql(sql~, params=ReadOnlyArray::from_array(params))
    }
    "prepared" => {
      let map = @wire.expect_object(payload, context="PgStatementDto.prepared")
      let sql = decode_pg_sql(@wire.require_field(map, "sql"))
      let raw_params = @wire.expect_array(
        @wire.require_field(map, "params"),
        field="params",
      )
      let params : Array[@sql.PgParam] = []
      for item in raw_params {
        params.push(decode_pg_param(item, blobs))
      }
      PgStatementDto::Prepared(sql~, params=ReadOnlyArray::from_array(params))
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="PgStatementDto",
        tag~,
      )
  }
}
