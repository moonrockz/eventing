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
pub type JsEnvSpec

///|
#external
pub type JsCallback

///|
#external
priv type AnyValue

///|
#external
priv type JsCallbackOutcome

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
#external
priv type JsHandleRegistry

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
extern "js" fn js_now_epoch_millis() -> Int64 =
  #|() => BigInt(Date.now())

///|
/// Build an `@idb.IdbEnvironment` from `{ kind: "global" | "unavailable" | "custom", indexedDB?, IDBKeyRange? }`.
extern "js" fn js_resolve_env(spec : JsEnvSpec) -> @idb.IdbEnvironment =
  #|(spec) => {
  #|  if (!spec || spec.kind === "global") {
  #|    return {
  #|      indexedDB: typeof globalThis.indexedDB === "undefined" ? null : globalThis.indexedDB,
  #|      IDBKeyRange: typeof globalThis.IDBKeyRange === "undefined" ? null : globalThis.IDBKeyRange,
  #|    };
  #|  }
  #|  if (spec.kind === "unavailable") {
  #|    return { indexedDB: null, IDBKeyRange: null };
  #|  }
  #|  return {
  #|    indexedDB: spec.indexedDB ?? null,
  #|    IDBKeyRange: spec.IDBKeyRange ?? null,
  #|  };
  #|}

///|
/// Synchronous try/catch callback trampoline that rejects throws and Promise/thenable returns.
extern "js" fn js_invoke_sync_callback(
  cb : JsCallback,
  arg_json : String,
  arg_blobs : FixedArray[Bytes],
) -> JsCallbackOutcome =
  #|(cb, argJson, argBlobs) => {
  #|  try {
  #|    if (typeof cb !== "function") {
  #|      return { ok: false, error: "expected synchronous callback function" };
  #|    }
  #|    const copied = [];
  #|    for (let i = 0; i < argBlobs.length; i++) {
  #|      copied.push(Uint8Array.from(argBlobs[i]));
  #|    }
  #|    const res = cb(argJson, copied);
  #|    if (res !== null && (typeof res === "object" || typeof res === "function") && typeof res.then === "function") {
  #|      return { ok: false, error: "synchronous inline projection callback returned a Promise/thenable" };
  #|    }
  #|    if (!res || typeof res !== "object" || typeof res.json !== "string") {
  #|      return { ok: false, error: "inline projection callback returned invalid envelope" };
  #|    }
  #|    const outBlobs = Array.isArray(res.blobs) ? res.blobs : [];
  #|    for (let i = 0; i < outBlobs.length; i++) {
  #|      if (!(outBlobs[i] instanceof Uint8Array)) {
  #|        return { ok: false, error: "inline projection callback returned non-Uint8Array blob" };
  #|      }
  #|    }
  #|    return { ok: true, json: res.json, blobs: outBlobs };
  #|  } catch (e) {
  #|    return { ok: false, error: e instanceof Error ? e.message : String(e) };
  #|  }
  #|}

///|
extern "js" fn js_invoke_listener(cb : JsCallback, note_json : String) -> Unit =
  #|(cb, noteJson) => {
  #|  try {
  #|    if (typeof cb === "function") {
  #|      cb(noteJson);
  #|    }
  #|  } catch (_e) {
  #|    // Isolate subscriber exceptions so BroadcastChannel and other subscribers stay intact.
  #|  }
  #|}

///|
extern "js" fn js_outcome_ok(o : JsCallbackOutcome) -> Bool =
  #|(o) => !!o.ok

///|
extern "js" fn js_outcome_error(o : JsCallbackOutcome) -> String =
  #|(o) => String(o.error ?? "callback failed")

///|
extern "js" fn js_outcome_json(o : JsCallbackOutcome) -> String =
  #|(o) => String(o.json ?? "")

///|
extern "js" fn js_outcome_blobs(o : JsCallbackOutcome) -> JsBlobs =
  #|(o) => o.blobs || []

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
        "storageError",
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
fn wire_err_reply(err : @wire.WireDecodeError) -> JsBridgeReply {
  reply_of(@wire.WireReply::err(@wire.encode_wire_decode_error(err)))
}
