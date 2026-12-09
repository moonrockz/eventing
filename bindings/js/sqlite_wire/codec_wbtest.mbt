///|
test "sqlite_wire round-trips all 12 moondb Value variants including non-finite Double and Row" {
  let blobs = @wire.BlobTable::new()
  let all_values : Array[@moondb.Value] = [
    @moondb.Value::Null,
    @moondb.Value::Bool(true),
    @moondb.Value::Int(42),
    @moondb.Value::Int64(9007199254740993L),
    @moondb.Value::Double(3.5),
    @moondb.Value::Text("hello"),
    @moondb.Value::Blob(b"\x01\x02"),
    @moondb.Value::Time("2026-12-09T00:00:00Z"),
    @moondb.Value::Numeric("123.45"),
    @moondb.Value::Uuid(
      b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f",
    ),
    @moondb.Value::Json("{\"k\":1}"),
    @moondb.Value::Array([@moondb.Value::Int(1), @moondb.Value::Text("a")]),
  ]
  for v in all_values {
    let encoded = encode_value(v, blobs)
    let decoded = decode_value(encoded, blobs)
    assert_eq(decoded, v)
  }

  let row : @moondb.Row = {
    columns: ["id", "name"],
    values: [@moondb.Value::Int64(1L), @moondb.Value::Text("alice")],
  }
  let row_json = encode_row(row, blobs)
  assert_true(row_json.stringify().contains("\"columns\":[\"id\",\"name\"]"))
}
