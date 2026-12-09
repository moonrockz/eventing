///|
test "indexeddb_wire encodes and decodes durability, projection values, ops, and errors" {
  assert_eq(
    decode_durability(encode_durability(@idb_core.IdbDurability::Strict)),
    @idb_core.IdbDurability::Strict,
  )
  assert_eq(
    decode_durability(encode_durability(@idb_core.IdbDurability::Relaxed)),
    @idb_core.IdbDurability::Relaxed,
  )
  assert_eq(
    decode_durability(encode_durability(@idb_core.IdbDurability::Default)),
    @idb_core.IdbDurability::Default,
  )

  let blobs = @wire.BlobTable::new()
  let bin_val = @idb_core.IdbProjectionValue::Binary(b"\x01\x02\x03")
  let encoded = encode_projection_value(bin_val, blobs)
  let decoded = decode_projection_value(encoded, blobs)
  assert_eq(decoded, bin_val)

  let op_json = @wire.tag_value(
    "put",
    @wire.obj([
      ("store", Json::string("balances")),
      ("key", Json::string("acc-1")),
      ("value", encoded),
    ]),
  )
  let op = decode_projection_op(op_json, blobs)
  assert_true(op is @idb_core.IdbProjectionOp::Put(..))

  let unavail = encode_open_error(
    @idb_core.IndexedDbOpenError::Unavailable(reason="missing"),
  )
  assert_eq(unavail.stringify(), "{\"unavailable\":{\"reason\":\"missing\"}}")
}
