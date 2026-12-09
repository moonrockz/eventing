///|
pub fn encode_config_error(err : @sqlite.SqliteConfigError) -> Json {
  match err {
    EmptyPath => @wire.tag_unit("emptyPath")
    InvalidPathWhitespace(input~) =>
      @wire.tag_value(
        "invalidPathWhitespace",
        @wire.obj([("input", Json::string(input))]),
      )
    InvalidPathControlChar(input~) =>
      @wire.tag_value(
        "invalidPathControlChar",
        @wire.obj([("input", Json::string(input))]),
      )
    ReservedMemoryPath => @wire.tag_unit("reservedMemoryPath")
    NegativeBusyTimeout(millis~) =>
      @wire.tag_value(
        "negativeBusyTimeout",
        @wire.obj([("millis", @wire.encode_int32(millis))]),
      )
    BusyTimeoutTooLarge(millis~, max_millis~) =>
      @wire.tag_value(
        "busyTimeoutTooLarge",
        @wire.obj([
          ("millis", @wire.encode_int32(millis)),
          ("maxMillis", @wire.encode_int32(max_millis)),
        ]),
      )
  }
}

///|
pub fn encode_open_error(err : @sqlite.SqliteOpenError) -> Json {
  match err {
    UnsupportedTargetStorage(target~, reason~) =>
      @wire.tag_value(
        "unsupportedTargetStorage",
        @wire.obj([
          ("target", Json::string(target)),
          ("reason", Json::string(reason)),
        ]),
      )
    UnsupportedSchemaVersion(found~, max_supported~) =>
      @wire.tag_value(
        "unsupportedSchemaVersion",
        @wire.obj([
          ("found", @wire.encode_int32(found)),
          ("maxSupported", @wire.encode_int32(max_supported)),
        ]),
      )
    DriverError(reason~) =>
      @wire.tag_value(
        "driverError",
        @wire.obj([("reason", Json::string(reason))]),
      )
  }
}

///|
pub fn encode_journal_mode(mode : @sqlite.FileJournalMode) -> Json {
  match mode {
    Wal => @wire.tag_unit("wal")
    Delete => @wire.tag_unit("delete")
  }
}

///|
pub fn decode_journal_mode(
  value : Json,
) -> @sqlite.FileJournalMode raise @wire.WireDecodeError {
  let (tag, payload) = @wire.expect_tagged(value, context="FileJournalMode")
  @wire.expect_unit_payload(payload, context="FileJournalMode.\{tag}")
  match tag {
    "wal" => @sqlite.FileJournalMode::Wal
    "delete" => @sqlite.FileJournalMode::Delete
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(
        context="FileJournalMode",
        tag~,
      )
  }
}

///|
/// Encode all 12 `@moondb.Value` variants as externally tagged camelCase JSON + binary sidecar.
pub fn encode_value(value : @moondb.Value, blobs : @wire.BlobTable) -> Json {
  match value {
    Null => @wire.tag_unit("null")
    Bool(b) => @wire.tag_value("bool", Json::boolean(b))
    Int(i) => @wire.tag_value("int", @wire.encode_int32(i))
    Int64(n) => @wire.tag_value("int64", @wire.encode_int64(n))
    Double(d) => @wire.tag_value("double", @wire.encode_double(d))
    Text(s) => @wire.tag_value("text", Json::string(s))
    Blob(bytes) => {
      let idx = blobs.push(bytes)
      @wire.tag_value(
        "blob",
        @wire.obj([("blobIndex", @wire.encode_int32(idx))]),
      )
    }
    Time(t) => @wire.tag_value("time", Json::string(t))
    Numeric(n) => @wire.tag_value("numeric", Json::string(n))
    Uuid(bytes) => {
      let idx = blobs.push(bytes)
      @wire.tag_value(
        "uuid",
        @wire.obj([("blobIndex", @wire.encode_int32(idx))]),
      )
    }
    Json(j) => @wire.tag_value("json", Json::string(j))
    Array(items) => {
      let encoded : Array[Json] = []
      for item in items {
        encoded.push(encode_value(item, blobs))
      }
      @wire.tag_value("array", Json::array(encoded))
    }
  }
}

///|
/// Decode all 12 `@moondb.Value` variants from externally tagged camelCase JSON + binary sidecar.
pub fn decode_value(
  value : Json,
  blobs : @wire.BlobTable,
) -> @moondb.Value raise @wire.WireDecodeError {
  let (tag, inner) = @wire.expect_tagged(value, context="SqliteValue")
  match tag {
    "null" => {
      @wire.expect_unit_payload(inner, context="SqliteValue.null")
      @moondb.Value::Null
    }
    "bool" => @moondb.Value::Bool(@wire.expect_bool(inner, field="bool"))
    "int" => @moondb.Value::Int(@wire.expect_int32(inner, field="int"))
    "int64" => @moondb.Value::Int64(@wire.expect_int64(inner, field="int64"))
    "double" =>
      @moondb.Value::Double(@wire.expect_double(inner, field="double"))
    "text" => @moondb.Value::Text(@wire.expect_string(inner, field="text"))
    "blob" => {
      let map = @wire.expect_object(inner, context="SqliteValue.blob")
      let idx = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @moondb.Value::Blob(blobs.get(idx))
    }
    "time" => @moondb.Value::Time(@wire.expect_string(inner, field="time"))
    "numeric" =>
      @moondb.Value::Numeric(@wire.expect_string(inner, field="numeric"))
    "uuid" => {
      let map = @wire.expect_object(inner, context="SqliteValue.uuid")
      let idx = @wire.expect_int32(
        @wire.require_field(map, "blobIndex"),
        field="blobIndex",
      )
      @moondb.Value::Uuid(blobs.get(idx))
    }
    "json" => @moondb.Value::Json(@wire.expect_string(inner, field="json"))
    "array" => {
      let arr = @wire.expect_array(inner, field="array")
      let items : Array[@moondb.Value] = []
      for item in arr {
        items.push(decode_value(item, blobs))
      }
      @moondb.Value::Array(items)
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="SqliteValue", tag~)
  }
}

///|
pub fn encode_row(row : @moondb.Row, blobs : @wire.BlobTable) -> Json {
  let cols : Array[Json] = []
  for c in row.columns {
    cols.push(Json::string(c))
  }
  let vals : Array[Json] = []
  for v in row.values {
    vals.push(encode_value(v, blobs))
  }
  @wire.obj([("columns", Json::array(cols)), ("values", Json::array(vals))])
}
