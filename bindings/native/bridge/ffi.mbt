///|
/// C FFI declarations, `ExternalEventLoop` integration, outbound event emission,
/// and the native actor entry point (`eventing_mbt_actor_entry`).

///|
const EVENT_KIND_RESPONSE : UInt32 = 1U

///|
const OP_INTERNAL_SESSION_CLOSE : UInt32 = 0xFFFFFFFEU

///|
extern "C" fn c_wakeup_loop() -> Unit = "eventing_shim_wakeup_loop"

///|
extern "C" fn c_wait_loop(timeout_ms : Int32) -> Int32 = "eventing_shim_wait_loop"

///|
extern "C" fn c_pop_inbound() -> Int32 = "eventing_shim_pop_inbound"

///|
extern "C" fn c_cur_session_id() -> UInt64 = "eventing_shim_cur_session_id"

///|
extern "C" fn c_cur_req_id() -> UInt64 = "eventing_shim_cur_req_id"

///|
extern "C" fn c_cur_op() -> UInt32 = "eventing_shim_cur_op"

///|
extern "C" fn c_cur_handle_id() -> UInt64 = "eventing_shim_cur_handle_id"

///|
extern "C" fn c_cur_json_bytes() -> Bytes = "eventing_shim_cur_json_bytes"

///|
extern "C" fn c_cur_blob_count() -> Int32 = "eventing_shim_cur_blob_count"

///|
extern "C" fn c_cur_blob_bytes(idx : Int32) -> Bytes = "eventing_shim_cur_blob_bytes"

///|
extern "C" fn c_cur_free() -> Unit = "eventing_shim_cur_free"

///|
#borrow(json_bytes)
extern "C" fn c_out_begin(
  session_id : UInt64,
  req_id : UInt64,
  aux_id : UInt64,
  kind : UInt32,
  json_bytes : Bytes,
  json_len : Int32,
  blob_count : Int32,
) -> Unit = "eventing_shim_out_begin"

///|
#borrow(blob_bytes)
extern "C" fn c_out_set_blob(
  idx : Int32,
  blob_bytes : Bytes,
  blob_len : Int32,
) -> Unit = "eventing_shim_out_set_blob"

///|
extern "C" fn c_out_commit() -> Unit = "eventing_shim_out_commit"

///|
extern "C" fn c_now_epoch_millis() -> Int64 = "eventing_shim_now_epoch_millis"

///|
/// Return the current system wall-clock timestamp (UTC epoch milliseconds).
fn system_now_timestamp() -> @eventing.Timestamp {
  let raw = c_now_epoch_millis()
  @eventing.Timestamp(if raw < 0L { 0L } else { raw }) catch {
    _ => @eventing.Timestamp::zero()
  }
}

///|
/// ExternalEventLoop backed by `shim.c`'s cross-platform mutex + condition variable + `wakeup_pending`.
/// Both `poll` and `terminate` are strictly total (never raise).
priv struct BridgeExternalLoop {
  inbound_cond : @cond_var.Cond
}

///|
impl @external_loop_integration.ExternalEventLoop for BridgeExternalLoop with fn get_wakeup_callback_for_foreign_thread(
  _self,
) {
  () => c_wakeup_loop()
}

///|
impl @external_loop_integration.ExternalEventLoop for BridgeExternalLoop with fn poll(
  self,
  timeout?,
) {
  let has_inbound = c_wait_loop(timeout.unwrap_or(-1))
  if has_inbound != 0 {
    self.inbound_cond.signal()
  }
}

///|
impl @external_loop_integration.ExternalEventLoop for BridgeExternalLoop with fn terminate(
  _self,
) {
  ()
}

///|
/// Push an outbound event (`RESPONSE`, `SQLITE_PROJ_INVOKE`, `PG_PROJ_INVOKE`) to `session_id`.
fn emit_event(
  session_id : UInt64,
  req_id : UInt64,
  aux_id : UInt64,
  kind : UInt32,
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> Unit {
  let json_bytes = @utf8.encode(json_text)
  c_out_begin(
    session_id,
    req_id,
    aux_id,
    kind,
    json_bytes,
    json_bytes.length(),
    blobs.length(),
  )
  for i in 0..<blobs.length() {
    let b = blobs[i]
    c_out_set_blob(i, b, b.length())
  }
  c_out_commit()
}

///|
/// Reply with a `WireReply` (`{"ok": ...}` or `{"err": ...}`) for `(session_id, req_id)`.
fn send_wire_reply(
  session_id : UInt64,
  req_id : UInt64,
  reply : @wire.WireReply,
) -> Unit {
  emit_event(
    session_id,
    req_id,
    0UL,
    EVENT_KIND_RESPONSE,
    reply.json,
    reply.blobs,
  )
}

///|
/// Reply with a distinct bridge-level fault envelope `{"bridgeErr": {"code": ..., "reason": ...}}`.
fn send_bridge_error(
  session_id : UInt64,
  req_id : UInt64,
  code : @pg_wire.BridgeErrorCode,
  reason : String,
) -> Unit {
  let json = @pg_wire.encode_bridge_error_envelope({ code, reason, }).stringify()
  emit_event(session_id, req_id, 0UL, EVENT_KIND_RESPONSE, json, [])
}

///|
/// Reply with a `WireDecodeError` encoded as an `EventStoreError.StorageError` domain error.
fn send_wire_decode_err(
  session_id : UInt64,
  req_id : UInt64,
  err : @wire.WireDecodeError,
) -> Unit {
  send_wire_reply(
    session_id,
    req_id,
    @wire.WireReply::err(@wire.encode_wire_decode_error(err)),
  )
}

///|
/// Decoded request frame popped from `shim.c`'s inbound queue.
priv struct InboundRequest {
  session_id : UInt64
  req_id : UInt64
  op : UInt32
  handle_id : UInt64
  json_bytes : Bytes
  blobs : ReadOnlyArray[Bytes]
}

///|
/// Pop the next inbound request from `shim.c`, copying into MoonBit-managed `Bytes` and freeing C memory.
fn pop_inbound_request() -> InboundRequest? {
  if c_pop_inbound() == 0 {
    return None
  }
  let session_id = c_cur_session_id()
  let req_id = c_cur_req_id()
  let op = c_cur_op()
  let handle_id = c_cur_handle_id()
  let json_bytes = c_cur_json_bytes()
  let blob_count = c_cur_blob_count()
  let blob_arr : Array[Bytes] = Array(capacity=blob_count)
  for i in 0..<blob_count {
    blob_arr.push(c_cur_blob_bytes(i))
  }
  c_cur_free()
  Some({
    session_id,
    req_id,
    op,
    handle_id,
    json_bytes,
    blobs: ReadOnlyArray::from_array(blob_arr),
  })
}

///|
/// Dedicated runtime thread entry point invoked by `shim.c` immediately after `moonbit_init()`.
///
/// Disables MoonBit's default global signal cancellation (`SIGINT`/`SIGTERM`/`SIGHUP`) so host
/// processes (JVM shutdown hooks, Scala Native apps) retain full signal control, installs a
/// non-panicking deadlock handler, attaches `BridgeExternalLoop`, and runs the total non-raising
/// `actor_main` event loop.
#export_name("eventing_mbt_actor_entry")
pub fn eventing_mbt_actor_entry() -> Unit {
  @signal.set_global_cancellation_signals([])
  @async.set_deadlock_handler(_ => ())
  let ext_loop : BridgeExternalLoop = { inbound_cond: @cond_var.Cond(), }
  @async.run_async_main(async fn() {
    @async.set_external_event_loop(ext_loop)
    actor_main(ext_loop)
  })
}
