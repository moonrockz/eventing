///|
let kind_indexeddb_store : String = "IndexedDbStore"

///|
let kind_idb_subscription : String = "IdbSubscription"

///|
priv struct ManagedIndexedDbStore {
  store : @idb.IndexedDbStore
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
/// Validate IndexedDB config primitives (`indexedDbName`, `objectStoreName`, `indexedDbSchemaVersion`, `broadcastChannelName`).
#export_name("idb_parse_primitive")
pub fn idb_parse_primitive(kind : String, input_json : String) -> JsBridgeReply {
  let parsed = @wire.parse_json(input_json) catch {
    err => return wire_err_reply(err)
  }
  match kind {
    "indexedDbName" => {
      let s = @wire.expect_string(parsed, field="indexedDbName") catch {
        err => return wire_err_reply(err)
      }
      let v = @idb_core.IndexedDbName(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@idb_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "objectStoreName" => {
      let s = @wire.expect_string(parsed, field="objectStoreName") catch {
        err => return wire_err_reply(err)
      }
      let v = @idb_core.ObjectStoreName(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@idb_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "indexedDbSchemaVersion" => {
      let n = @wire.expect_int64(parsed, field="indexedDbSchemaVersion") catch {
        err => return wire_err_reply(err)
      }
      let v = @idb_core.IndexedDbSchemaVersion(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@idb_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
    }
    "broadcastChannelName" => {
      let s = @wire.expect_string(parsed, field="broadcastChannelName") catch {
        err => return wire_err_reply(err)
      }
      let v = @idb_core.BroadcastChannelName(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@idb_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    _ =>
      wire_err_reply(
        @wire.WireDecodeError::InvalidVariant(
          context="IdbPrimitiveKind",
          tag=kind,
        ),
      )
  }
}

///|
/// Open an `IndexedDbStore` with typed configuration JSON and environment object.
#export_name("idb_open")
pub fn idb_open(
  config_json : String,
  env_spec : JsEnvSpec,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    let root = @wire.parse_json(config_json) catch {
      err => return wire_err_reply(err)
    }
    let map = @wire.expect_object(root, context="IndexedDbConfig") catch {
      err => return wire_err_reply(err)
    }
    let db_raw = @wire.expect_string(
      @wire.require_field(map, "database") catch {
        err => return wire_err_reply(err)
      },
      field="database",
    ) catch {
      err => return wire_err_reply(err)
    }
    let database = @idb_core.IndexedDbName(db_raw) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(
            @idb_wire.encode_open_error(
              @idb_core.IndexedDbOpenError::StorageError(
                reason=Debug::to_repr(err).to_string(),
              ),
            ),
          ),
        )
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
    let schema_version : @idb_core.IndexedDbSchemaVersion? = match
      map.get("schemaVersion") {
      Some(v) => {
        let n = @wire.expect_int64(v, field="schemaVersion") catch {
          err => return wire_err_reply(err)
        }
        let sv = @idb_core.IndexedDbSchemaVersion(n) catch {
          err =>
            return reply_of(
              @wire.WireReply::err(
                @idb_wire.encode_open_error(
                  @idb_core.IndexedDbOpenError::StorageError(
                    reason=Debug::to_repr(err).to_string(),
                  ),
                ),
              ),
            )
        }
        Some(sv)
      }
      None => None
    }
    let durability : @idb_core.IdbDurability? = match map.get("durability") {
      Some(v) =>
        Some(
          @idb_wire.decode_durability(v) catch {
            err => return wire_err_reply(err)
          },
        )
      None => None
    }
    let projection_stores : Array[@idb_core.ProjectionStoreSpec] = []
    if map.get("projectionStores") is Some(raw_stores) {
      let arr = @wire.expect_array(raw_stores, field="projectionStores") catch {
        err => return wire_err_reply(err)
      }
      for item in arr {
        let name_str = @wire.expect_string(item, field="projectionStores[]") catch {
          err => return wire_err_reply(err)
        }
        let name = @idb_core.ObjectStoreName(name_str) catch {
          err =>
            return reply_of(
              @wire.WireReply::err(
                @idb_wire.encode_open_error(
                  @idb_core.IndexedDbOpenError::StorageError(
                    reason=Debug::to_repr(err).to_string(),
                  ),
                ),
              ),
            )
        }
        projection_stores.push(@idb_core.ProjectionStoreSpec(name))
      }
    }
    let broadcast_channel : @idb_core.BroadcastChannelName? = match
      map.get("broadcastChannel") {
      Some(v) => {
        let s = @wire.expect_string(v, field="broadcastChannel") catch {
          err => return wire_err_reply(err)
        }
        let bc = @idb_core.BroadcastChannelName(s) catch {
          err =>
            return reply_of(
              @wire.WireReply::err(
                @idb_wire.encode_open_error(
                  @idb_core.IndexedDbOpenError::StorageError(
                    reason=Debug::to_repr(err).to_string(),
                  ),
                ),
              ),
            )
        }
        Some(bc)
      }
      None => None
    }
    let config = @idb_core.IndexedDbConfig(
      database~,
      clock~,
      schema_version?,
      durability?,
      projection_stores=ReadOnlyArray::from_array(projection_stores),
      broadcast_channel~,
    ) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(
            @idb_wire.encode_open_error(
              @idb_core.IndexedDbOpenError::StorageError(
                reason=Debug::to_repr(err).to_string(),
              ),
            ),
          ),
        )
    }
    let env = js_resolve_env(env_spec)
    let store = @idb.IndexedDbStore::open(config, env~) catch {
      err =>
        return reply_of(@wire.WireReply::err(@idb_wire.encode_open_error(err)))
    }
    let managed : ManagedIndexedDbStore = { store, clock_slot, }
    reply_with_handle(
      @wire.WireReply::ok_unit(),
      wrap_handle(kind_indexeddb_store, managed),
    )
  })
}

///|
#export_name("idb_set_clock")
pub fn idb_set_clock(handle : JsHandle, millis_str : String) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_append")
pub fn idb_append(
  handle : JsHandle,
  request_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_read_stream")
pub fn idb_read_stream(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_read_all")
pub fn idb_read_all(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_stream_version")
pub fn idb_stream_version(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_checkpoint_load")
pub fn idb_checkpoint_load(
  handle : JsHandle,
  projection_name_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_checkpoint_save")
pub fn idb_checkpoint_save(
  handle : JsHandle,
  projection_name_str : String,
  position_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_snapshot_load")
pub fn idb_snapshot_load(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
#export_name("idb_snapshot_save")
pub fn idb_snapshot_save(
  handle : JsHandle,
  snapshot_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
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
/// Attach a synchronous inline projection to an `IndexedDbStore`, returning a new store handle.
#export_name("idb_with_inline_projection")
pub fn idb_with_inline_projection(
  handle : JsHandle,
  keys_to_read_cb : JsCallback,
  project_cb : JsCallback,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  let pending_keys_error : Ref[String?] = Ref(None)
  let requested_keys : Ref[ReadOnlyArray[@idb_core.IdbProjectionKey]] = Ref([])

  let proj = @idb_core.IndexedDbInlineProjectionFn(
    keys_to_read=fn(events) {
      pending_keys_error.val = None
      requested_keys.val = []
      let out_blobs = @wire.BlobTable::new()
      let encoded_events : Array[Json] = []
      for ev in events {
        encoded_events.push(@wire.encode_stored_event(ev, out_blobs))
      }
      let outcome = js_invoke_sync_callback(
        keys_to_read_cb,
        Json::array(encoded_events).stringify(),
        to_fixed_blobs(out_blobs.to_readonly_array()),
      )
      if !js_outcome_ok(outcome) {
        pending_keys_error.val = Some(js_outcome_error(outcome))
        return []
      }
      let raw_json = @wire.parse_json(js_outcome_json(outcome)) catch {
        err => {
          pending_keys_error.val = Some(err.message())
          return []
        }
      }
      let arr = @wire.expect_array(raw_json, field="keysToRead") catch {
        err => {
          pending_keys_error.val = Some(err.message())
          return []
        }
      }
      let keys : Array[@idb_core.IdbProjectionKey] = []
      for item in arr {
        let key = @idb_wire.decode_projection_key(item) catch {
          err => {
            pending_keys_error.val = Some(err.message())
            return []
          }
        }
        keys.push(key)
      }
      let ro = ReadOnlyArray::from_array(keys)
      requested_keys.val = ro
      ro
    },
    project=fn(events, snapshot) raise @eventing.EventStoreError {
      if pending_keys_error.val is Some(err_msg) {
        pending_keys_error.val = None
        raise @eventing.EventStoreError::StorageError(reason=err_msg)
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded_events : Array[Json] = []
      for ev in events {
        encoded_events.push(@wire.encode_stored_event(ev, out_blobs))
      }
      let snapshot_entries : Array[Json] = []
      for key in requested_keys.val {
        let val_json = match snapshot.get(key) {
          Some(v) => @idb_wire.encode_projection_value(v, out_blobs)
          None => Json::null()
        }
        snapshot_entries.push(
          @wire.obj([
            ("store", Json::string(key.store().as_string())),
            ("key", Json::string(key.key())),
            ("value", val_json),
          ]),
        )
      }
      let payload = @wire.obj([
        ("events", Json::array(encoded_events)),
        ("snapshot", Json::array(snapshot_entries)),
      ])
      let outcome = js_invoke_sync_callback(
        project_cb,
        payload.stringify(),
        to_fixed_blobs(out_blobs.to_readonly_array()),
      )
      if !js_outcome_ok(outcome) {
        raise @eventing.EventStoreError::StorageError(
          reason=js_outcome_error(outcome),
        )
      }
      let raw_json = @wire.parse_json(js_outcome_json(outcome)) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      let res_map = @wire.expect_object(raw_json, context="ProjectionResult") catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      if res_map.get("err") is Some(err_json) {
        let store_err = @wire.decode_event_store_error(err_json) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(reason=err.message())
        }
        raise store_err
      }
      let ok_val = @wire.require_field(res_map, "ok") catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      let ops_arr = @wire.expect_array(ok_val, field="ok") catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      let in_blobs = decode_js_blobs(js_outcome_blobs(outcome)) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      let ops : Array[@idb_core.IdbProjectionOp] = []
      for item in ops_arr {
        let op = @idb_wire.decode_projection_op(item, in_blobs) catch {
          err =>
            raise @eventing.EventStoreError::StorageError(reason=err.message())
        }
        ops.push(op)
      }
      ReadOnlyArray::from_array(ops)
    },
  )
  let next_store = managed.store.with_inline_projection(proj)
  let next_managed : ManagedIndexedDbStore = {
    store: next_store,
    clock_slot: managed.clock_slot,
  }
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_indexeddb_store, next_managed),
  )
}

///|
#export_name("idb_read_projection")
pub fn idb_read_projection(
  handle : JsHandle,
  store_name_str : String,
  key : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
      return invalid_handle_reply(kind_indexeddb_store)
    }
    let managed : ManagedIndexedDbStore = managed
    let store_name = @idb_core.ObjectStoreName(store_name_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="store",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let value = managed.store.read_projection(store_name, key) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    match value {
      Some(v) => {
        let out_blobs = @wire.BlobTable::new()
        let encoded = @idb_wire.encode_projection_value(v, out_blobs)
        reply_of(
          @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
        )
      }
      None => reply_of(@wire.WireReply::ok_unit())
    }
  })
}

///|
#export_name("idb_subscribe")
pub fn idb_subscribe(handle : JsHandle, listener : JsCallback) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  let sub = managed.store.subscribe(fn(note) {
    js_invoke_listener(
      listener,
      @idb_wire.encode_commit_notification(note).stringify(),
    )
  })
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_idb_subscription, sub),
  )
}

///|
#export_name("idb_unsubscribe")
pub fn idb_unsubscribe(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_idb_subscription) is Some(sub) else {
    return invalid_handle_reply(kind_idb_subscription)
  }
  let sub : @idb.IdbSubscription = sub
  sub.unsubscribe()
  reply_of(@wire.WireReply::ok_unit())
}

///|
#export_name("idb_close")
pub fn idb_close(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  managed.store.close()
  reply_of(@wire.WireReply::ok_unit())
}

///|
#export_name("idb_is_closed")
pub fn idb_is_closed(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  reply_of(@wire.WireReply::ok(Json::boolean(managed.store.is_closed())))
}

///|
#export_name("idb_close_reason")
pub fn idb_close_reason(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  match managed.store.close_reason() {
    Some(r) => reply_of(@wire.WireReply::ok(@idb_wire.encode_close_reason(r)))
    None => reply_of(@wire.WireReply::ok_unit())
  }
}

///|
#export_name("idb_is_broadcast_available")
pub fn idb_is_broadcast_available(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_indexeddb_store) is Some(managed) else {
    return invalid_handle_reply(kind_indexeddb_store)
  }
  let managed : ManagedIndexedDbStore = managed
  reply_of(
    @wire.WireReply::ok(Json::boolean(managed.store.is_broadcast_available())),
  )
}
