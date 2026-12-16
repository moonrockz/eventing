///|
#external
pub type JsBridgeReply

///|
#external
pub type JsHandle

///|
#external
pub type JsBlobs

///|
#external
pub type JsReplayCallback

///|
#external
pub type JsSubscribeCallback

///|
#external
pub type JsRawEnv

///|
#external
priv type JsCallbackResult

///|
#external
priv type AnyValue

///|
#external
priv type JsHandleRegistry

///|
extern "js" fn js_make_reply(
  wire_version : Int32,
  json : String,
  blobs : FixedArray[Bytes],
) -> JsBridgeReply =
  #|(wireVersion, json, blobs) => {
  #|  const out = [];
  #|  for (let i = 0; i < blobs.length; i++) {
  #|    out.push(Uint8Array.from(blobs[i]));
  #|  }
  #|  return { wireVersion, json, blobs: out };
  #|}

///|
extern "js" fn js_make_handle_reply(
  wire_version : Int32,
  json : String,
  blobs : FixedArray[Bytes],
  handle : JsHandle,
) -> JsBridgeReply =
  #|(wireVersion, json, blobs, handle) => {
  #|  const out = [];
  #|  for (let i = 0; i < blobs.length; i++) {
  #|    out.push(Uint8Array.from(blobs[i]));
  #|  }
  #|  return { wireVersion, json, blobs: out, handle };
  #|}

///|
extern "js" fn js_new_handle_registry() -> JsHandleRegistry =
  #|() => new WeakMap()

///|
let handle_registry : JsHandleRegistry = js_new_handle_registry()

///|
extern "js" fn js_wrap_handle(
  registry : JsHandleRegistry,
  kind : String,
  inner : AnyValue,
) -> JsHandle =
  #|(registry, kind, inner) => {
  #|  const handle = Object.freeze({ __kind: kind });
  #|  registry.set(handle, { kind, inner });
  #|  return handle;
  #|}

///|
extern "js" fn js_check_handle_kind(
  registry : JsHandleRegistry,
  raw : JsHandle,
  expected : String,
) -> Bool =
  #|(registry, raw, expected) => {
  #|  if (raw === null || typeof raw !== "object") return false;
  #|  const entry = registry.get(raw);
  #|  return entry !== undefined && entry.kind === expected;
  #|}

///|
extern "js" fn js_extract_handle_inner(
  registry : JsHandleRegistry,
  raw : JsHandle,
) -> AnyValue =
  #|(registry, raw) => registry.get(raw).inner

///|
extern "js" fn js_blobs_length(blobs : JsBlobs) -> Int32 =
  #|(blobs) => (Array.isArray(blobs) ? blobs.length : -1)

///|
extern "js" fn js_blobs_is_uint8array(blobs : JsBlobs, index : Int32) -> Bool =
  #|(blobs, index) => blobs[index] instanceof Uint8Array

///|
extern "js" fn js_blobs_copy_at(blobs : JsBlobs, index : Int32) -> Bytes =
  #|(blobs, index) => Uint8Array.from(blobs[index])

///|
extern "js" fn js_normalize_env(raw : JsRawEnv) -> @browser.BrowserIdbEnv =
  #|(raw) => ({
  #|  indexedDB: raw && raw.indexedDB ? raw.indexedDB : null,
  #|  IDBKeyRange: raw && raw.IDBKeyRange ? raw.IDBKeyRange : null,
  #|})

///|
extern "js" fn js_invoke_replay(
  cb : JsReplayCallback,
  batch_reply : JsBridgeReply,
  seen_reply : JsBridgeReply,
) -> JsCallbackResult =
  #|(cb, batchReply, seenReply) => {
  #|  try {
  #|    if (typeof cb !== "function") {
  #|      return { ok: false, error: "replay callback must be a function" };
  #|    }
  #|    const res = cb(batchReply, seenReply);
  #|    if (res !== null && (typeof res === "object" || typeof res === "function") && typeof res.then === "function") {
  #|      try { res.then(() => {}, () => {}); } catch (_) {}
  #|      return { ok: false, error: "replay callback must be synchronous (returned a thenable/Promise)" };
  #|    }
  #|    if (typeof res !== "string") {
  #|      return { ok: false, error: "replay callback must return a JSON decision string" };
  #|    }
  #|    return { ok: true, json: res };
  #|  } catch (e) {
  #|    return { ok: false, error: e instanceof Error ? e.message : String(e) };
  #|  }
  #|}

///|
extern "js" fn js_is_function_sub(cb : JsSubscribeCallback) -> Bool =
  #|(cb) => typeof cb === "function"

///|
extern "js" fn js_invoke_subscribe(
  cb : JsSubscribeCallback,
  reply : JsBridgeReply,
) -> Unit =
  #|(cb, reply) => {
  #|  try {
  #|    const res = cb(reply);
  #|    if (res !== null && (typeof res === "object" || typeof res === "function") && typeof res.then === "function") {
  #|      try { res.then(() => {}, () => {}); } catch (_) {}
  #|    }
  #|  } catch (_) {}
  #|}

///|
extern "js" fn JsCallbackResult::ok(self : JsCallbackResult) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsCallbackResult::json(self : JsCallbackResult) -> String =
  #|(r) => r.json || ""

///|
extern "js" fn JsCallbackResult::error(self : JsCallbackResult) -> String =
  #|(r) => r.error || "replay callback failed"

///|
fn[T] to_any(v : T) -> AnyValue = "%identity"

///|
fn[T] from_any(v : AnyValue) -> T = "%identity"

///|
fn[T] wrap_handle(kind : String, value : T) -> JsHandle {
  js_wrap_handle(handle_registry, kind, to_any(value))
}

///|
fn[T] unwrap_handle(raw : JsHandle, expected_kind : String) -> T? {
  if js_check_handle_kind(handle_registry, raw, expected_kind) {
    Some(from_any(js_extract_handle_inner(handle_registry, raw)))
  } else {
    None
  }
}

///|
fn to_fixed_blobs(blobs : ReadOnlyArray[Bytes]) -> FixedArray[Bytes] {
  FixedArray::makei(blobs.length(), fn(i) { @wire.clone_bytes(blobs[i]) })
}

///|
fn reply_of(reply : @wire.WireReply) -> JsBridgeReply {
  js_make_reply(@wire.wire_version, reply.json, to_fixed_blobs(reply.blobs))
}

///|
fn reply_with_handle(
  reply : @wire.WireReply,
  handle : JsHandle,
) -> JsBridgeReply {
  js_make_handle_reply(
    @wire.wire_version,
    reply.json,
    to_fixed_blobs(reply.blobs),
    handle,
  )
}

///|
fn decode_js_blobs(
  raw : JsBlobs,
) -> @wire.BlobTable raise @wire.WireDecodeError {
  let len = js_blobs_length(raw)
  if len < 0 {
    raise @wire.WireDecodeError::ExpectedArray(field="blobs")
  }
  let copied : Array[Bytes] = []
  for i in 0..<len {
    if !js_blobs_is_uint8array(raw, i) {
      raise @wire.WireDecodeError::InvalidDomainValue(
        field="blobs[\{i}]",
        reason="expected Uint8Array",
      )
    }
    copied.push(@wire.clone_bytes(js_blobs_copy_at(raw, i)))
  }
  @wire.BlobTable::from_blobs(ReadOnlyArray::from_array(copied))
}

///|
fn invalid_handle_reply(expected_kind : String) -> JsBridgeReply {
  reply_of(
    @wire.WireReply::err(
      @wire.tag_value(
        "invalidHandle",
        @wire.obj([
          (
            "reason",
            Json::string("invalid handle kind: expected \{expected_kind}"),
          ),
        ]),
      ),
    ),
  )
}

///|
fn callback_error_reply(reason : String) -> JsBridgeReply {
  reply_of(
    @wire.WireReply::err(
      @wire.tag_value(
        "callbackError",
        @wire.obj([("reason", Json::string(reason))]),
      ),
    ),
  )
}

///|
fn any_err_reply(err : Error) -> JsBridgeReply {
  reply_of(@wire.WireReply::err(@git_wire.encode_any_error(err)))
}
