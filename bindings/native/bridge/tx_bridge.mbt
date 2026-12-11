///|
/// Unified non-blocking `@aqueue.Queue` coroutine suspension registry for both SQLite
/// (`SqliteInlineProjection::apply`) and PostgreSQL (`PgInlineProjection::apply`,
/// `PgEventStore::with_transaction`) transaction callbacks.
///
/// Guarantees:
/// - Strict FIFO serialization of transaction commands per `tx_id`
/// - Zero blocking of the MoonBit event loop for other stores, pools, or sessions
/// - Bounded rollback on callback timeout (`callback_timeout_ms`) or session close

///|
const EVENT_KIND_SQLITE_PROJ_INVOKE : UInt32 = 2U

///|
const EVENT_KIND_PG_PROJ_INVOKE : UInt32 = 3U

///|
const OP_SQLITE_TX_EXECUTE : UInt32 = 220U

///|
const OP_SQLITE_TX_QUERY : UInt32 = 221U

///|
const OP_SQLITE_TX_QUERY_ONE : UInt32 = 222U

///|
const OP_SQLITE_PROJ_COMPLETE : UInt32 = 223U

///|
const OP_PG_TX_EXECUTE : UInt32 = 330U

///|
const OP_PG_TX_QUERY : UInt32 = 331U

///|
const OP_PG_TX_QUERY_ONE : UInt32 = 332U

///|
const OP_PG_TX_APPEND : UInt32 = 333U

///|
const OP_PG_TX_LOAD_CHECKPOINT : UInt32 = 334U

///|
const OP_PG_TX_SAVE_CHECKPOINT : UInt32 = 335U

///|
const OP_PG_PROJ_COMPLETE : UInt32 = 336U

///|
#derive(Eq)
priv enum TxKind {
  SqliteTx
  PgTx
}

///|
fn TxKind::name(self : TxKind) -> String {
  match self {
    SqliteTx => "SqliteTransaction"
    PgTx => "PgTx"
  }
}

///|
priv struct TxCommand {
  session_id : UInt64
  req_id : UInt64
  op : UInt32
  json_text : String
  blobs : ReadOnlyArray[Bytes]
}

///|
const MAX_CLOSED_TX_PER_SESSION : Int32 = 256

///|
priv struct ActiveTx {
  session_id : UInt64
  kind : TxKind
  queue : @aqueue.Queue[TxCommand]
  mut in_flight_cmd : (UInt64, UInt64)?
}

///|
priv struct TxRegistry {
  mut next_tx_id : UInt64
  mut next_invoke_id : UInt64
  active : Map[UInt64, ActiveTx]
  closed_by_session : Map[UInt64, UInt64]
  closed_order_by_session : Map[UInt64, Array[UInt64]]
}

///|
fn TxRegistry::new() -> TxRegistry {
  {
    next_tx_id: 1UL,
    next_invoke_id: 1UL,
    active: Map([]),
    closed_by_session: Map([]),
    closed_order_by_session: Map([]),
  }
}

///|
fn TxRegistry::begin(
  self : TxRegistry,
  session_id : UInt64,
  kind : TxKind,
) -> (UInt64, UInt64, @aqueue.Queue[TxCommand]) {
  let tx_id = self.next_tx_id
  self.next_tx_id = tx_id + 1UL
  let invoke_id = self.next_invoke_id
  self.next_invoke_id = invoke_id + 1UL
  let queue : @aqueue.Queue[TxCommand] = @aqueue.Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  self.active[tx_id] = { session_id, kind, queue, in_flight_cmd: None, }
  (tx_id, invoke_id, queue)
}

///|
fn TxRegistry::mark_in_flight(
  self : TxRegistry,
  tx_id : UInt64,
  session_id : UInt64,
  req_id : UInt64,
) -> Unit {
  if self.active.get(tx_id) is Some(entry) {
    entry.in_flight_cmd = Some((session_id, req_id))
  }
}

///|
fn TxRegistry::clear_in_flight(self : TxRegistry, tx_id : UInt64) -> Unit {
  if self.active.get(tx_id) is Some(entry) {
    entry.in_flight_cmd = None
  }
}

///|
fn TxRegistry::record_closed_bounded(
  self : TxRegistry,
  tx_id : UInt64,
  session_id : UInt64,
) -> Unit {
  self.closed_by_session[tx_id] = session_id
  let order = match self.closed_order_by_session.get(session_id) {
    Some(arr) => arr
    None => {
      let arr : Array[UInt64] = []
      self.closed_order_by_session[session_id] = arr
      arr
    }
  }
  order.push(tx_id)
  if order.length() > MAX_CLOSED_TX_PER_SESSION {
    let evicted = order.remove(0)
    self.closed_by_session.remove(evicted)
  }
}

///|
fn drain_tx_entry(tx_id : UInt64, entry : ActiveTx) -> Unit {
  if entry.in_flight_cmd is Some((sid, rid)) {
    entry.in_flight_cmd = None
    send_bridge_error(
      sid,
      rid,
      @pg_wire.BridgeErrorCode::HandleClosed,
      "transaction \{tx_id} ended while command was in flight",
    )
  }
  for ;; {
    let next_opt : TxCommand? = entry.queue.try_get() catch { _ => None }
    match next_opt {
      Some(pending) =>
        send_bridge_error(
          pending.session_id,
          pending.req_id,
          @pg_wire.BridgeErrorCode::HandleClosed,
          "transaction \{tx_id} ended before queued command ran",
        )
      None => break
    }
  }
  entry.queue.close(clear=true)
}

///|
fn TxRegistry::finish(
  self : TxRegistry,
  tx_id : UInt64,
  session_id : UInt64,
) -> Unit {
  if self.active.get(tx_id) is Some(entry) {
    self.active.remove(tx_id)
    drain_tx_entry(tx_id, entry)
  }
  self.record_closed_bounded(tx_id, session_id)
}

///|
/// Abort all active transactions owned by `session_id` on session shutdown and clear closed-tx history.
fn TxRegistry::abort_session(self : TxRegistry, session_id : UInt64) -> Unit {
  let active_ids : Array[UInt64] = []
  for tx_id, entry in self.active {
    if entry.session_id == session_id {
      active_ids.push(tx_id)
    }
  }
  for tx_id in active_ids {
    if self.active.get(tx_id) is Some(entry) {
      self.active.remove(tx_id)
      drain_tx_entry(tx_id, entry)
    }
  }
  if self.closed_order_by_session.get(session_id) is Some(order) {
    for tx_id in order {
      self.closed_by_session.remove(tx_id)
    }
    self.closed_order_by_session.remove(session_id)
  }
}

///|
fn is_sqlite_tx_op(op : UInt32) -> Bool {
  op == OP_SQLITE_TX_EXECUTE ||
  op == OP_SQLITE_TX_QUERY ||
  op == OP_SQLITE_TX_QUERY_ONE ||
  op == OP_SQLITE_PROJ_COMPLETE
}

///|
fn is_pg_tx_op(op : UInt32) -> Bool {
  op == OP_PG_TX_EXECUTE ||
  op == OP_PG_TX_QUERY ||
  op == OP_PG_TX_QUERY_ONE ||
  op == OP_PG_TX_APPEND ||
  op == OP_PG_TX_LOAD_CHECKPOINT ||
  op == OP_PG_TX_SAVE_CHECKPOINT ||
  op == OP_PG_PROJ_COMPLETE
}

///|
fn is_tx_op(op : UInt32) -> Bool {
  is_sqlite_tx_op(op) || is_pg_tx_op(op)
}

///|
/// Route a transaction op synchronously in FIFO arrival order into its suspended coroutine's
/// `@aqueue.Queue[TxCommand]`. Replies immediately with a `bridgeErr` on invalid/wrong-kind/closed `tx_id`.
fn TxRegistry::route_tx_request(
  self : TxRegistry,
  req : InboundRequest,
) -> Unit {
  let expected_kind : TxKind = if is_sqlite_tx_op(req.op) {
    TxKind::SqliteTx
  } else {
    TxKind::PgTx
  }
  let json_text = @utf8.decode(req.json_bytes) catch {
    err => {
      send_bridge_error(
        req.session_id,
        req.req_id,
        @pg_wire.BridgeErrorCode::InvalidUtf8,
        "invalid UTF-8 in transaction payload: \{@debug.to_string(err)}",
      )
      return
    }
  }
  match self.active.get(req.handle_id) {
    None =>
      match self.closed_by_session.get(req.handle_id) {
        Some(owner_sid) if owner_sid == req.session_id =>
          send_bridge_error(
            req.session_id,
            req.req_id,
            @pg_wire.BridgeErrorCode::HandleClosed,
            "transaction \{req.handle_id} is no longer active",
          )
        _ =>
          send_bridge_error(
            req.session_id,
            req.req_id,
            @pg_wire.BridgeErrorCode::InvalidHandle,
            "transaction \{req.handle_id} does not exist for session \{req.session_id}",
          )
      }
    Some(entry) => {
      if entry.session_id != req.session_id {
        send_bridge_error(
          req.session_id,
          req.req_id,
          @pg_wire.BridgeErrorCode::InvalidHandle,
          "transaction \{req.handle_id} is not owned by session \{req.session_id}",
        )
        return
      }
      if entry.kind != expected_kind {
        send_bridge_error(
          req.session_id,
          req.req_id,
          @pg_wire.BridgeErrorCode::WrongHandleKind,
          "expected \{expected_kind.name()} for tx \{req.handle_id}, found \{entry.kind.name()}",
        )
        return
      }
      let pushed = entry.queue.try_put({
        session_id: req.session_id,
        req_id: req.req_id,
        op: req.op,
        json_text,
        blobs: req.blobs,
      }) catch {
        _ => false
      }
      if !pushed {
        send_bridge_error(
          req.session_id,
          req.req_id,
          @pg_wire.BridgeErrorCode::HandleClosed,
          "transaction \{req.handle_id} queue is closed",
        )
      }
    }
  }
}

///|
priv enum TxCompletion {
  CompleteOk(Json)
  CompleteErr(@eventing.EventStoreError)
}

///|
/// Parse a `OP_*_PROJ_COMPLETE` payload (`{"ok": <json>}` or `{"err": EventStoreError}`).
fn parse_tx_completion(
  json_text : String,
) -> TxCompletion raise @wire.WireDecodeError {
  let root = @wire.parse_json(json_text)
  let map = @wire.expect_object(root, context="ProjCompleteRequest")
  if map.get("err") is Some(err_json) {
    return CompleteErr(@wire.decode_event_store_error(err_json))
  }
  match map.get("ok") {
    Some(ok_val) => CompleteOk(ok_val)
    None =>
      raise @wire.WireDecodeError::MissingField(
        field="ok or err in projection completion",
      )
  }
}
