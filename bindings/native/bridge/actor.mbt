///|
/// Total, non-raising MoonBit runtime actor loop driving all native bridge requests.

///|
async fn dispatch_request(
  registry : HandleRegistry,
  tx_registry : TxRegistry,
  req : InboundRequest,
) -> Unit {
  if req.op == OP_INTERNAL_SESSION_CLOSE {
    tx_registry.abort_session(req.session_id)
    registry.close_session_handles(req.session_id)
    return
  }
  let json_text = @utf8.decode(req.json_bytes) catch {
    err => {
      send_bridge_error(
        req.session_id,
        req.req_id,
        @pg_wire.BridgeErrorCode::InvalidUtf8,
        "invalid UTF-8 in request payload: \{@debug.to_string(err)}",
      )
      return
    }
  }
  match req.op {
    OP_CORE_VALIDATE_PRIMITIVE =>
      send_wire_reply(
        req.session_id,
        req.req_id,
        handle_validate_primitive(json_text),
      )
    OP_HANDLE_CLOSE => {
      registry.close_handle(req.session_id, req.handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(req.session_id, req.req_id, code, reason)
        }
      }
      send_wire_reply(req.session_id, req.req_id, @wire.WireReply::ok_unit())
    }
    op if op >= 100U && op < 200U =>
      handle_jsonl_op(
        registry,
        req.session_id,
        req.req_id,
        op,
        req.handle_id,
        json_text,
        req.blobs,
      )
    op if op >= 200U && op < 300U =>
      handle_sqlite_op(
        registry,
        tx_registry,
        req.session_id,
        req.req_id,
        op,
        req.handle_id,
        json_text,
        req.blobs,
      )
    op if op >= 300U && op < 400U =>
      handle_pg_op(
        registry,
        tx_registry,
        req.session_id,
        req.req_id,
        op,
        req.handle_id,
        json_text,
        req.blobs,
      )
    _ =>
      send_bridge_error(
        req.session_id,
        req.req_id,
        @pg_wire.BridgeErrorCode::Internal,
        "unsupported op code \{req.op}",
      )
  }
}

///|
/// Total non-raising actor loop. Never lets any error escape into `@async.run_async_main`.
///
/// Transaction operations (`OP_SQLITE_TX_*`, `OP_PG_TX_*`, `OP_*_PROJ_COMPLETE`) are routed
/// synchronously in strict FIFO arrival order onto their per-`tx_id` `@aqueue.Queue` BEFORE
/// spawning any background task, guaranteeing FIFO serialization on `SqliteTransaction` and `PgTx`.
async fn actor_main(ext_loop : BridgeExternalLoop) -> Unit {
  let registry = HandleRegistry::new()
  let tx_registry = TxRegistry::new()
  @async.with_task_group(group => {
    for ;; {
      while pop_inbound_request() is Some(req) {
        if is_tx_op(req.op) {
          tx_registry.route_tx_request(req)
        } else {
          group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
            dispatch_request(registry, tx_registry, req) catch {
              err =>
                send_bridge_error(
                  req.session_id,
                  req.req_id,
                  @pg_wire.BridgeErrorCode::Internal,
                  "unhandled task error: \{err}",
                )
            }
          })
        }
      }
      ext_loop.inbound_cond.wait()
    }
  }) catch {
    _ => ()
  }
}
