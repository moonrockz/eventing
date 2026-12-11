///|
/// Native bridge operation handlers for `moonrockz/eventing-jsonl` (ops 100..110).

///|
const OP_JSONL_OPEN : UInt32 = 100U

///|
const OP_JSONL_CLOSE : UInt32 = 101U

///|
const OP_JSONL_IS_CLOSED : UInt32 = 102U

///|
const OP_JSONL_APPEND : UInt32 = 103U

///|
const OP_JSONL_READ_STREAM : UInt32 = 104U

///|
const OP_JSONL_READ_ALL : UInt32 = 105U

///|
const OP_JSONL_STREAM_VERSION : UInt32 = 106U

///|
const OP_JSONL_CHECKPOINT_LOAD : UInt32 = 107U

///|
const OP_JSONL_CHECKPOINT_SAVE : UInt32 = 108U

///|
const OP_JSONL_SNAPSHOT_LOAD : UInt32 = 109U

///|
const OP_JSONL_SNAPSHOT_SAVE : UInt32 = 110U

///|
async fn handle_jsonl_op(
  registry : HandleRegistry,
  session_id : UInt64,
  req_id : UInt64,
  op : UInt32,
  handle_id : UInt64,
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> Unit {
  match op {
    OP_JSONL_OPEN => {
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="JsonlConfig") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let dir_raw = @wire.expect_string(
        @wire.require_field(map, "rootDir") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
        field="rootDir",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let root_dir = @jsonl_core.JsonlRootDir(dir_raw) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(
              @jsonl_wire.encode_open_error(
                @jsonl_core.JsonlOpenError::IoError(
                  reason=@debug.to_string(err),
                ),
              ),
            ),
          )
      }
      let layout = @jsonl_wire.decode_layout(
        @wire.require_field(map, "layout") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let clock_mode = @wire.expect_string(
        @wire.require_field(map, "clockMode") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
        field="clockMode",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let initial_millis = match map.get("initialMillis") {
        Some(v) =>
          @wire.expect_string(v, field="initialMillis") catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
        None => "0"
      }
      let (clock, clock_slot, is_custom_clock) = build_native_clock(
        clock_mode, initial_millis,
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let mut cfg = @jsonl_core.JsonlConfig::directory(
        root_dir,
        clock~,
        layout~,
      )
      if map.get("syncPolicy") is Some(v) {
        let sp = @jsonl_wire.decode_sync_policy(v) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        cfg = cfg.with_sync_policy(sp)
      }
      if map.get("recoveryPolicy") is Some(v) {
        let rp = @jsonl_wire.decode_recovery_policy(v) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        cfg = cfg.with_recovery_policy(rp)
      }
      if map.get("lockTimeoutMillis") is Some(v) {
        let n = @wire.expect_int32(v, field="lockTimeoutMillis") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        let lt = @jsonl_core.LockTimeout(n) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(
                @jsonl_wire.encode_open_error(
                  @jsonl_core.JsonlOpenError::IoError(
                    reason=@debug.to_string(err),
                  ),
                ),
              ),
            )
        }
        cfg = cfg.with_lock_timeout(lt)
      }
      if map.get("staleLockTtlMillis") is Some(v) {
        let n = @wire.expect_int32(v, field="staleLockTtlMillis") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        let ttl = @jsonl_core.StaleLockTtl(n) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(
                @jsonl_wire.encode_open_error(
                  @jsonl_core.JsonlOpenError::IoError(
                    reason=@debug.to_string(err),
                  ),
                ),
              ),
            )
        }
        cfg = cfg.with_stale_lock_ttl(ttl)
      }
      let store = @eventing_jsonl.JsonlStore::open(cfg) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@jsonl_wire.encode_open_error(err)),
          )
      }
      let hid = registry.insert(
        session_id,
        HandleValue::JsonlStore({ store, clock_slot, is_custom_clock, }),
      )
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([("handleId", @pg_wire.encode_uint64(hid))]),
        ),
      )
    }
    OP_JSONL_CLOSE => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err =>
          // Allow idempotent close if already closed on the same session
          match err {
            AlreadyClosed(_) =>
              return send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok_unit(),
              )
            _ => {
              let (code, reason) = handle_lookup_error_to_bridge(err)
              return send_bridge_error(session_id, req_id, code, reason)
            }
          }
      }
      ignore(managed)
      registry.close_handle(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_JSONL_IS_CLOSED =>
      match registry.entries.get(handle_id) {
        None =>
          send_bridge_error(
            session_id,
            req_id,
            @pg_wire.BridgeErrorCode::InvalidHandle,
            "handle \{handle_id} does not exist",
          )
        Some(rec) => {
          if rec.session_id != session_id {
            return send_bridge_error(
              session_id,
              req_id,
              @pg_wire.BridgeErrorCode::InvalidHandle,
              "handle \{handle_id} is not owned by session \{session_id}",
            )
          }
          match rec.value {
            JsonlStore(m) =>
              send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok(
                  Json::boolean(rec.closed || m.store.is_closed()),
                ),
              )
            other =>
              send_bridge_error(
                session_id,
                req_id,
                @pg_wire.BridgeErrorCode::WrongHandleKind,
                "expected JsonlStore for handle \{handle_id}, found \{other.kind_name()}",
              )
          }
        }
      }
    OP_JSONL_APPEND => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="AppendRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      maybe_stamp_clock(map, managed.clock_slot, managed.is_custom_clock) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let expected = @wire.decode_expected_version(
        @wire.require_field(map, "expectedVersion") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_type : @eventing.StreamType? = match map.get("streamType") {
        Some(v) =>
          Some(
            @wire.decode_stream_type(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let raw_events = @wire.expect_array(
        @wire.require_field(map, "events") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
        field="events",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let proposed : Array[@eventing.ProposedEvent] = []
      for item in raw_events {
        let ev = @wire.decode_proposed_event(item, blob_table) catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        proposed.push(ev)
      }
      let res = managed.store
        .event_store()
        .append(
          stream_id,
          expected,
          ReadOnlyArray::from_array(proposed),
          stream_type~,
        ) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      let out_blobs = @wire.BlobTable::new()
      let out_json = @wire.encode_append_result(res, out_blobs)
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(out_json, blobs=out_blobs.to_readonly_array()),
      )
    }
    OP_JSONL_READ_STREAM => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="ReadStreamRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let options : @eventing.ReadStreamOptions? = match map.get("options") {
        Some(v) =>
          Some(
            @wire.decode_read_stream_options(v) catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
          )
        None => None
      }
      let events = managed.store.event_store().read_stream(stream_id, options?) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for ev in events {
        encoded.push(@wire.encode_stored_event(ev, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          Json::array(encoded),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_JSONL_READ_ALL => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let options = @wire.decode_read_all_options(root) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let events = managed.store.event_store().read_all(options~) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for ev in events {
        encoded.push(@wire.encode_stored_event(ev, out_blobs))
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          Json::array(encoded),
          blobs=out_blobs.to_readonly_array(),
        ),
      )
    }
    OP_JSONL_STREAM_VERSION => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="StreamVersionRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let version = managed.store.event_store().stream_version(stream_id) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      match version {
        Some(v) =>
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(@wire.encode_int64(v.to_int64())),
          )
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_JSONL_CHECKPOINT_LOAD => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="CheckpointLoadRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let name = @wire.decode_projection_name(
        @wire.require_field(map, "projectionName") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let pos = managed.store.checkpoint_store().load(name) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      match pos {
        Some(p) =>
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(@wire.encode_int64(p.to_int64())),
          )
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_JSONL_CHECKPOINT_SAVE => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="CheckpointSaveRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      maybe_stamp_clock(map, managed.clock_slot, managed.is_custom_clock) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let name = @wire.decode_projection_name(
        @wire.require_field(map, "projectionName") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let pos = @wire.decode_global_position(
        @wire.require_field(map, "globalPosition") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      managed.store.checkpoint_store().save(name, pos) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_JSONL_SNAPSHOT_LOAD => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="SnapshotLoadRequest") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let stream_id = @wire.decode_stream_id(
        @wire.require_field(map, "streamId") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        },
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let snap = managed.store.snapshot_store().load(stream_id) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(@wire.encode_event_store_error(err)),
            )
        }
      match snap {
        Some(s) => {
          let out_blobs = @wire.BlobTable::new()
          let encoded = @wire.encode_snapshot(s, out_blobs)
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
          )
        }
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_JSONL_SNAPSHOT_SAVE => {
      let managed = registry.get_jsonl(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let blob_table = @wire.BlobTable::from_blobs(blobs)
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let snap = @wire.decode_snapshot(root, blob_table) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      managed.store.snapshot_store().save(snap) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    _ =>
      send_bridge_error(
        session_id,
        req_id,
        @pg_wire.BridgeErrorCode::Internal,
        "unknown JSONL op code \{op}",
      )
  }
}
