///|
let kind_jsonl_store : String = "JsonlStore"

///|
priv struct ManagedJsonlStore {
  store : @eventing_jsonl.JsonlStore
  clock_slot : Ref[@eventing.Timestamp]
}

///|
fn build_clock(
  mode : String,
  initial_millis_str : String,
) -> (@eventing.Clock, Ref[@eventing.Timestamp]) raise @wire.WireDecodeError {
  match mode {
    "system" => {
      let slot = Ref(@eventing.Timestamp::zero())
      let clock = @eventing.Clock(fn() {
        let raw = js_now_epoch_millis()
        @eventing.Timestamp(if raw < 0L { 0L } else { raw }) catch {
          _ => @eventing.Timestamp::zero()
        }
      })
      (clock, slot)
    }
    "fixed" | "custom" => {
      let millis = @wire.parse_int64_decimal(
        initial_millis_str,
        field="initialMillis",
      )
      let ts = @eventing.Timestamp(millis) catch {
        err =>
          raise @wire.WireDecodeError::InvalidDomainValue(
            field="initialMillis",
            reason=Debug::to_repr(err).to_string(),
          )
      }
      let slot = Ref(ts)
      let clock = @eventing.Clock(fn() { slot.val })
      (clock, slot)
    }
    _ =>
      raise @wire.WireDecodeError::InvalidVariant(context="ClockMode", tag=mode)
  }
}

///|
#export_name("jsonl_parse_primitive")
pub fn jsonl_parse_primitive(
  kind : String,
  input_json : String,
) -> JsBridgeReply {
  let parsed = @wire.parse_json(input_json) catch {
    err => return wire_err_reply(err)
  }
  match kind {
    "jsonlRootDir" => {
      let s = @wire.expect_string(parsed, field="jsonlRootDir") catch {
        err => return wire_err_reply(err)
      }
      let v = @jsonl_core.JsonlRootDir(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@jsonl_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "lockTimeout" => {
      let n = @wire.expect_int32(parsed, field="lockTimeout") catch {
        err => return wire_err_reply(err)
      }
      let v = @jsonl_core.LockTimeout(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@jsonl_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.millis())))
    }
    "staleLockTtl" => {
      let n = @wire.expect_int32(parsed, field="staleLockTtl") catch {
        err => return wire_err_reply(err)
      }
      let v = @jsonl_core.StaleLockTtl(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@jsonl_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.millis())))
    }
    _ =>
      wire_err_reply(
        @wire.WireDecodeError::InvalidVariant(
          context="JsonlPrimitiveKind",
          tag=kind,
        ),
      )
  }
}

///|
#export_name("jsonl_open")
pub fn jsonl_open(config_json : String) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    let root = @wire.parse_json(config_json) catch {
      err => return wire_err_reply(err)
    }
    let map = @wire.expect_object(root, context="JsonlConfig") catch {
      err => return wire_err_reply(err)
    }
    let dir_raw = @wire.expect_string(
      @wire.require_field(map, "rootDir") catch {
        err => return wire_err_reply(err)
      },
      field="rootDir",
    ) catch {
      err => return wire_err_reply(err)
    }
    let root_dir = @jsonl_core.JsonlRootDir(dir_raw) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(
            @jsonl_wire.encode_open_error(
              @jsonl_core.JsonlOpenError::IoError(
                reason=Debug::to_repr(err).to_string(),
              ),
            ),
          ),
        )
    }
    let layout = @jsonl_wire.decode_layout(
      @wire.require_field(map, "layout") catch {
        err => return wire_err_reply(err)
      },
    ) catch {
      err => return wire_err_reply(err)
    }
    let clock_mode = @wire.expect_string(
      @wire.require_field(map, "clockMode") catch {
        err => return wire_err_reply(err)
      },
      field="clockMode",
    ) catch {
      err => return wire_err_reply(err)
    }
    let initial_millis = @wire.expect_string(
      @wire.require_field(map, "initialMillis") catch {
        err => return wire_err_reply(err)
      },
      field="initialMillis",
    ) catch {
      err => return wire_err_reply(err)
    }
    let (clock, clock_slot) = build_clock(clock_mode, initial_millis) catch {
      err => return wire_err_reply(err)
    }
    let mut cfg = @jsonl_core.JsonlConfig::directory(root_dir, clock~, layout~)
    if map.get("syncPolicy") is Some(v) {
      let sp = @jsonl_wire.decode_sync_policy(v) catch {
        err => return wire_err_reply(err)
      }
      cfg = cfg.with_sync_policy(sp)
    }
    if map.get("recoveryPolicy") is Some(v) {
      let rp = @jsonl_wire.decode_recovery_policy(v) catch {
        err => return wire_err_reply(err)
      }
      cfg = cfg.with_recovery_policy(rp)
    }
    if map.get("lockTimeoutMillis") is Some(v) {
      let n = @wire.expect_int32(v, field="lockTimeoutMillis") catch {
        err => return wire_err_reply(err)
      }
      let lt = @jsonl_core.LockTimeout(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(
              @jsonl_wire.encode_open_error(
                @jsonl_core.JsonlOpenError::IoError(
                  reason=Debug::to_repr(err).to_string(),
                ),
              ),
            ),
          )
      }
      cfg = cfg.with_lock_timeout(lt)
    }
    if map.get("staleLockTtlMillis") is Some(v) {
      let n = @wire.expect_int32(v, field="staleLockTtlMillis") catch {
        err => return wire_err_reply(err)
      }
      let ttl = @jsonl_core.StaleLockTtl(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(
              @jsonl_wire.encode_open_error(
                @jsonl_core.JsonlOpenError::IoError(
                  reason=Debug::to_repr(err).to_string(),
                ),
              ),
            ),
          )
      }
      cfg = cfg.with_stale_lock_ttl(ttl)
    }
    let store = @eventing_jsonl.JsonlStore::open(cfg) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@jsonl_wire.encode_open_error(err)),
        )
    }
    let managed : ManagedJsonlStore = { store, clock_slot, }
    reply_with_handle(
      @wire.WireReply::ok_unit(),
      wrap_handle(kind_jsonl_store, managed),
    )
  })
}

///|
#export_name("jsonl_set_clock")
pub fn jsonl_set_clock(handle : JsHandle, millis_str : String) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
    return invalid_handle_reply(kind_jsonl_store)
  }
  let managed : ManagedJsonlStore = managed
  let millis = @wire.parse_int64_decimal(millis_str, field="epochMillis") catch {
    err => return wire_err_reply(err)
  }
  let ts = @eventing.Timestamp(millis) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_timestamp_error(err)))
  }
  managed.clock_slot.val = ts
  reply_of(@wire.WireReply::ok_unit())
}

///|
#export_name("jsonl_append")
pub fn jsonl_append(
  handle : JsHandle,
  request_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let blob_table = decode_js_blobs(blobs) catch {
      err => return wire_err_reply(err)
    }
    let root = @wire.parse_json(request_json) catch {
      err => return wire_err_reply(err)
    }
    let map = @wire.expect_object(root, context="AppendRequest") catch {
      err => return wire_err_reply(err)
    }
    let stream_id = @wire.decode_stream_id(
      @wire.require_field(map, "streamId") catch {
        err => return wire_err_reply(err)
      },
    ) catch {
      err => return wire_err_reply(err)
    }
    let expected = @wire.decode_expected_version(
      @wire.require_field(map, "expectedVersion") catch {
        err => return wire_err_reply(err)
      },
    ) catch {
      err => return wire_err_reply(err)
    }
    let stream_type : @eventing.StreamType? = match map.get("streamType") {
      Some(v) =>
        Some(
          @wire.decode_stream_type(v) catch {
            err => return wire_err_reply(err)
          },
        )
      None => None
    }
    let raw_events = @wire.expect_array(
      @wire.require_field(map, "events") catch {
        err => return wire_err_reply(err)
      },
      field="events",
    ) catch {
      err => return wire_err_reply(err)
    }
    let proposed : Array[@eventing.ProposedEvent] = []
    for item in raw_events {
      let ev = @wire.decode_proposed_event(item, blob_table) catch {
        err => return wire_err_reply(err)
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
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    let out_blobs = @wire.BlobTable::new()
    let out_json = @wire.encode_append_result(res, out_blobs)
    reply_of(@wire.WireReply::ok(out_json, blobs=out_blobs.to_readonly_array()))
  })
}

///|
#export_name("jsonl_read_stream")
pub fn jsonl_read_stream(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let root = @wire.parse_json(request_json) catch {
      err => return wire_err_reply(err)
    }
    let map = @wire.expect_object(root, context="ReadStreamRequest") catch {
      err => return wire_err_reply(err)
    }
    let stream_id = @wire.decode_stream_id(
      @wire.require_field(map, "streamId") catch {
        err => return wire_err_reply(err)
      },
    ) catch {
      err => return wire_err_reply(err)
    }
    let options : @eventing.ReadStreamOptions? = match map.get("options") {
      Some(v) =>
        Some(
          @wire.decode_read_stream_options(v) catch {
            err => return wire_err_reply(err)
          },
        )
      None => None
    }
    let events = managed.store.event_store().read_stream(stream_id, options?) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    let out_blobs = @wire.BlobTable::new()
    let encoded : Array[Json] = []
    for ev in events {
      encoded.push(@wire.encode_stored_event(ev, out_blobs))
    }
    reply_of(
      @wire.WireReply::ok(
        Json::array(encoded),
        blobs=out_blobs.to_readonly_array(),
      ),
    )
  })
}

///|
#export_name("jsonl_read_all")
pub fn jsonl_read_all(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let root = @wire.parse_json(request_json) catch {
      err => return wire_err_reply(err)
    }
    let options = @wire.decode_read_all_options(root) catch {
      err => return wire_err_reply(err)
    }
    let events = managed.store.event_store().read_all(options~) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    let out_blobs = @wire.BlobTable::new()
    let encoded : Array[Json] = []
    for ev in events {
      encoded.push(@wire.encode_stored_event(ev, out_blobs))
    }
    reply_of(
      @wire.WireReply::ok(
        Json::array(encoded),
        blobs=out_blobs.to_readonly_array(),
      ),
    )
  })
}

///|
#export_name("jsonl_stream_version")
pub fn jsonl_stream_version(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let stream_id = @eventing.StreamId(stream_id_str) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(
            @wire.tag_value(
              "invalidStream",
              @wire.obj([
                ("streamId", Json::string(stream_id_str)),
                ("reason", Json::string(Debug::to_repr(err).to_string())),
              ]),
            ),
          ),
        )
    }
    let version = managed.store.event_store().stream_version(stream_id) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    match version {
      Some(v) => reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
      None => reply_of(@wire.WireReply::ok_unit())
    }
  })
}

///|
#export_name("jsonl_checkpoint_load")
pub fn jsonl_checkpoint_load(
  handle : JsHandle,
  projection_name_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let name = @eventing.ProjectionName(projection_name_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="projectionName",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let pos = managed.store.checkpoint_store().load(name) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    match pos {
      Some(p) => reply_of(@wire.WireReply::ok(@wire.encode_int64(p.to_int64())))
      None => reply_of(@wire.WireReply::ok_unit())
    }
  })
}

///|
#export_name("jsonl_checkpoint_save")
pub fn jsonl_checkpoint_save(
  handle : JsHandle,
  projection_name_str : String,
  position_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let name = @eventing.ProjectionName(projection_name_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="projectionName",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let pos_n = @wire.parse_int64_decimal(position_str, field="globalPosition") catch {
      err => return wire_err_reply(err)
    }
    let pos = @eventing.GlobalPosition(pos_n) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="globalPosition",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    managed.store.checkpoint_store().save(name, pos) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("jsonl_snapshot_load")
pub fn jsonl_snapshot_load(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let stream_id = @eventing.StreamId(stream_id_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="streamId",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let snap = managed.store.snapshot_store().load(stream_id) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
    match snap {
      Some(s) => {
        let out_blobs = @wire.BlobTable::new()
        let encoded = @wire.encode_snapshot(s, out_blobs)
        reply_of(
          @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
        )
      }
      None => reply_of(@wire.WireReply::ok_unit())
    }
  })
}

///|
#export_name("jsonl_snapshot_save")
pub fn jsonl_snapshot_save(
  handle : JsHandle,
  snapshot_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    let blob_table = decode_js_blobs(blobs) catch {
      err => return wire_err_reply(err)
    }
    let root = @wire.parse_json(snapshot_json) catch {
      err => return wire_err_reply(err)
    }
    let snap = @wire.decode_snapshot(root, blob_table) catch {
      err => return wire_err_reply(err)
    }
    managed.store.snapshot_store().save(snap) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("jsonl_close")
pub fn jsonl_close(handle : JsHandle) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
      return invalid_handle_reply(kind_jsonl_store)
    }
    let managed : ManagedJsonlStore = managed
    managed.store.close()
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("jsonl_is_closed")
pub fn jsonl_is_closed(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_jsonl_store) is Some(managed) else {
    return invalid_handle_reply(kind_jsonl_store)
  }
  let managed : ManagedJsonlStore = managed
  reply_of(@wire.WireReply::ok(Json::boolean(managed.store.is_closed())))
}
