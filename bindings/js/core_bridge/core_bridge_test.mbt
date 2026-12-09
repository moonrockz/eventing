///|
extern "js" fn reply_json(r : @core_bridge.JsBridgeReply) -> String =
  #|(r) => r.json

///|
extern "js" fn reply_wire_version(r : @core_bridge.JsBridgeReply) -> Int32 =
  #|(r) => r.wireVersion

///|
extern "js" fn reply_handle(
  r : @core_bridge.JsBridgeReply,
) -> @core_bridge.JsHandle =
  #|(r) => r.handle

///|
extern "js" fn empty_blobs() -> @core_bridge.JsBlobs =
  #|() => []

///|
test "core_bridge version delegates to @eventing.version and validates primitives" {
  assert_eq(@core_bridge.version(), @eventing.version())
  let ok_id = @core_bridge.parse_primitive("streamId", "\"account-1\"")
  assert_eq(reply_wire_version(ok_id), 1)
  assert_eq(reply_json(ok_id), "{\"ok\":\"account-1\"}")

  let bad_id = @core_bridge.parse_primitive("streamId", "\"  padded  \"")
  assert_true(reply_json(bad_id).contains("\"surroundingWhitespace\""))

  let bad_float = @core_bridge.parse_primitive("batchSize", "1.5")
  assert_true(reply_json(bad_float).contains("\"storageError\""))

  let bad_i64 = @core_bridge.parse_primitive(
    "streamVersion", "\"9223372036854775808\"",
  )
  assert_true(reply_json(bad_i64).contains("\"storageError\""))

  let big_i64 = @core_bridge.parse_primitive(
    "streamVersion", "\"9007199254740993\"",
  )
  assert_eq(reply_json(big_i64), "{\"ok\":\"9007199254740993\"}")
}

///|
test "core_bridge rejects mismatched handle kinds cleanly without throwing" {
  let cp = @core_bridge.in_memory_checkpoint_store_new()
  let cp_handle = reply_handle(cp)
  let wrong = @core_bridge.in_memory_event_store_stream_version(
    cp_handle, "account-1",
  )
  assert_true(reply_json(wrong).contains("\"invalid handle kind"))

  let es = @core_bridge.in_memory_event_store_new("fixed", "1000")
  let es_handle = reply_handle(es)
  let append_req = "{\"streamId\":\"s-1\",\"expectedVersion\":{\"noStream\":{}},\"events\":[{\"eventId\":\"e-1\",\"eventType\":\"Created\",\"payload\":{\"json\":{\"x\":1}}}]}"
  let appended = @core_bridge.in_memory_event_store_append(
    es_handle,
    append_req,
    empty_blobs(),
  )
  assert_true(reply_json(appended).contains("\"ok\""))
  assert_true(reply_json(appended).contains("\"recordedAt\":\"1000\""))
}
