///|
/// Total, non-raising MoonBit runtime actor loop driving all native bridge requests.

///|
async fn dispatch_request(
  registry : HandleRegistry,
  req : InboundRequest,
) -> Unit {
  if req.op == OP_INTERNAL_SESSION_CLOSE {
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
async fn actor_main(ext_loop : BridgeExternalLoop) -> Unit {
  let registry = HandleRegistry::new()
  @async.with_task_group(group => {
    for ;; {
      while pop_inbound_request() is Some(req) {
        group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
          dispatch_request(registry, req) catch {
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
      ext_loop.inbound_cond.wait()
    }
  }) catch {
    _ => ()
  }
}
