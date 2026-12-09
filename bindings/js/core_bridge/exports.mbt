///|
let kind_in_memory_event_store : String = "InMemoryEventStore"

///|
let kind_in_memory_checkpoint_store : String = "InMemoryCheckpointStore"

///|
let kind_in_memory_snapshot_store : String = "InMemorySnapshotStore"

///|
priv struct ManagedInMemoryEventStore {
  store : @memory.InMemoryEventStore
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
/// Return the workspace `@eventing.version()` string without hardcoding.
#export_name("version")
pub fn version() -> String {
  @eventing.version()
}

///|
/// Parse and validate any of the 15 core primitives from a JSON-encoded input string.
/// `kind` names the primitive in camelCase (e.g., `"streamId"`, `"streamVersion"`, `"batchSize"`).
#export_name("parse_primitive")
pub fn parse_primitive(kind : String, input_json : String) -> JsBridgeReply {
  let parsed = @wire.parse_json(input_json) catch {
    err => return wire_err_reply(err)
  }
  match kind {
    "streamId" => {
      let s = @wire.expect_string(parsed, field="streamId") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.StreamId(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_stream_id_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "streamType" => {
      let s = @wire.expect_string(parsed, field="streamType") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.StreamType(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_stream_type_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "eventId" => {
      let s = @wire.expect_string(parsed, field="eventId") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.EventId(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_id_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "eventType" => {
      let s = @wire.expect_string(parsed, field="eventType") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.EventType(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_event_type_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "contentType" => {
      let s = @wire.expect_string(parsed, field="contentType") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.ContentType(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_content_type_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "correlationId" => {
      let s = @wire.expect_string(parsed, field="correlationId") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.CorrelationId(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_correlation_id_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "causationId" => {
      let s = @wire.expect_string(parsed, field="causationId") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.CausationId(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_causation_id_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "projectionName" => {
      let s = @wire.expect_string(parsed, field="projectionName") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.ProjectionName(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_projection_name_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "streamVersion" => {
      let n = @wire.expect_int64(parsed, field="streamVersion") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.StreamVersion(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_stream_version_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
    }
    "globalPosition" => {
      let n = @wire.expect_int64(parsed, field="globalPosition") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.GlobalPosition(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_global_position_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
    }
    "snapshotVersion" => {
      let n = @wire.expect_int64(parsed, field="snapshotVersion") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.SnapshotVersion(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_snapshot_version_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
    }
    "schemaVersion" => {
      let n = @wire.expect_int32(parsed, field="schemaVersion") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.SchemaVersion(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_schema_version_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.to_int())))
    }
    "batchSize" => {
      let n = @wire.expect_int32(parsed, field="batchSize") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.BatchSize(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_batch_size_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.to_int())))
    }
    "retryPolicy" => {
      let n = @wire.expect_int32(parsed, field="maxAttempts") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.RetryPolicy(max_attempts=n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_retry_policy_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.max_attempts())))
    }
    "timestamp" => {
      let n = @wire.expect_int64(parsed, field="timestamp") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing.Timestamp(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@wire.encode_timestamp_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int64(v.epoch_millis())))
    }
    _ =>
      wire_err_reply(
        @wire.WireDecodeError::InvalidVariant(context="PrimitiveKind", tag=kind),
      )
  }
}

///|
/// Add `deltaMillis` (decimal Int64 string) to a `Timestamp` (decimal Int64 string).
#export_name("timestamp_add_millis")
pub fn timestamp_add_millis(
  base_millis_str : String,
  delta_millis_str : String,
) -> JsBridgeReply {
  let base_n = @wire.parse_int64_decimal(base_millis_str, field="baseMillis") catch {
    err => return wire_err_reply(err)
  }
  let delta_n = @wire.parse_int64_decimal(delta_millis_str, field="deltaMillis") catch {
    err => return wire_err_reply(err)
  }
  let base = @eventing.Timestamp(base_n) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_timestamp_error(err)))
  }
  let next = base.add_millis(delta_n) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_timestamp_error(err)))
  }
  reply_of(@wire.WireReply::ok(@wire.encode_int64(next.epoch_millis())))
}

///|
/// Evaluate `ExpectedVersion::matches` via MoonBit core.
#export_name("expected_version_matches")
pub fn expected_version_matches(request_json : String) -> JsBridgeReply {
  let root = @wire.parse_json(request_json) catch {
    err => return wire_err_reply(err)
  }
  let map = @wire.expect_object(root, context="ExpectedVersionMatchesRequest") catch {
    err => return wire_err_reply(err)
  }
  let expected = @wire.decode_expected_version(
    @wire.require_field(map, "expected") catch {
      err => return wire_err_reply(err)
    },
  ) catch {
    err => return wire_err_reply(err)
  }
  let actual : @eventing.StreamVersion? = match map.get("actual") {
    Some(v) =>
      Some(
        @wire.decode_stream_version(v) catch {
          err => return wire_err_reply(err)
        },
      )
    None => None
  }
  reply_of(@wire.WireReply::ok(Json::boolean(expected.matches(actual))))
}

///|
/// Evaluate `SnapshotPolicy::should_snapshot` via MoonBit core.
#export_name("snapshot_policy_should_snapshot")
pub fn snapshot_policy_should_snapshot(request_json : String) -> JsBridgeReply {
  let root = @wire.parse_json(request_json) catch {
    err => return wire_err_reply(err)
  }
  let map = @wire.expect_object(root, context="ShouldSnapshotRequest") catch {
    err => return wire_err_reply(err)
  }
  let policy = @wire.decode_snapshot_policy(
    @wire.require_field(map, "policy") catch {
      err => return wire_err_reply(err)
    },
  ) catch {
    err => return wire_err_reply(err)
  }
  let previous_snapshot_version : @eventing.StreamVersion? = match
    map.get("previousSnapshotVersion") {
    Some(v) =>
      Some(
        @wire.decode_stream_version(v) catch {
          err => return wire_err_reply(err)
        },
      )
    None => None
  }
  let new_version = @wire.decode_stream_version(
    @wire.require_field(map, "newVersion") catch {
      err => return wire_err_reply(err)
    },
  ) catch {
    err => return wire_err_reply(err)
  }
  reply_of(
    @wire.WireReply::ok(
      Json::boolean(
        policy.should_snapshot(previous_snapshot_version~, new_version~),
      ),
    ),
  )
}

///|
/// Create a new `InMemoryEventStore` with a `system`, `fixed`, or `custom` clock slot.
#export_name("in_memory_event_store_new")
pub fn in_memory_event_store_new(
  clock_mode : String,
  initial_millis_str : String,
) -> JsBridgeReply {
  let (clock, clock_slot) = build_clock(clock_mode, initial_millis_str) catch {
    err => return wire_err_reply(err)
  }
  let managed : ManagedInMemoryEventStore = {
    store: @memory.InMemoryEventStore(clock~),
    clock_slot,
  }
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_in_memory_event_store, managed),
  )
}

///|
/// Update the clock slot of a `fixed`/`custom` `InMemoryEventStore` handle.
#export_name("in_memory_event_store_set_clock")
pub fn in_memory_event_store_set_clock(
  handle : JsHandle,
  millis_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_in_memory_event_store)
  }
  let managed : ManagedInMemoryEventStore = managed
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
/// Synchronously append proposed events to an `InMemoryEventStore`.
#export_name("in_memory_event_store_append")
pub fn in_memory_event_store_append(
  handle : JsHandle,
  request_json : String,
  blobs : JsBlobs,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_in_memory_event_store)
  }
  let managed : ManagedInMemoryEventStore = managed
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
  let result = managed.store.append_sync(
    stream_id,
    expected,
    ReadOnlyArray::from_array(proposed),
    stream_type?,
  ) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_event_store_error(err)))
  }
  let out_blobs = @wire.BlobTable::new()
  let out_json = @wire.encode_append_result(result, out_blobs)
  reply_of(@wire.WireReply::ok(out_json, blobs=out_blobs.to_readonly_array()))
}

///|
/// Synchronously read events from one stream in an `InMemoryEventStore`.
#export_name("in_memory_event_store_read_stream")
pub fn in_memory_event_store_read_stream(
  handle : JsHandle,
  request_json : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_in_memory_event_store)
  }
  let managed : ManagedInMemoryEventStore = managed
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
  let events = managed.store.read_stream_sync(stream_id, options?)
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
}

///|
/// Synchronously read events across all streams in an `InMemoryEventStore`.
#export_name("in_memory_event_store_read_all")
pub fn in_memory_event_store_read_all(
  handle : JsHandle,
  request_json : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_in_memory_event_store)
  }
  let managed : ManagedInMemoryEventStore = managed
  let root = @wire.parse_json(request_json) catch {
    err => return wire_err_reply(err)
  }
  let options = @wire.decode_read_all_options(root) catch {
    err => return wire_err_reply(err)
  }
  let events = managed.store.read_all_sync(options~)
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
}

///|
/// Synchronously return the current version of a stream in an `InMemoryEventStore`.
#export_name("in_memory_event_store_stream_version")
pub fn in_memory_event_store_stream_version(
  handle : JsHandle,
  stream_id_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_in_memory_event_store)
  }
  let managed : ManagedInMemoryEventStore = managed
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
  match managed.store.stream_version_sync(stream_id) {
    Some(v) => reply_of(@wire.WireReply::ok(@wire.encode_int64(v.to_int64())))
    None => reply_of(@wire.WireReply::ok_unit())
  }
}

///|
/// Create a new `InMemoryCheckpointStore`.
#export_name("in_memory_checkpoint_store_new")
pub fn in_memory_checkpoint_store_new() -> JsBridgeReply {
  let store = @memory.InMemoryCheckpointStore()
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_in_memory_checkpoint_store, store),
  )
}

///|
/// Load a checkpoint from an `InMemoryCheckpointStore`.
#export_name("in_memory_checkpoint_store_load")
pub fn in_memory_checkpoint_store_load(
  handle : JsHandle,
  projection_name_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_checkpoint_store) is Some(store) else {
    return invalid_handle_reply(kind_in_memory_checkpoint_store)
  }
  let store : @memory.InMemoryCheckpointStore = store
  let name = @eventing.ProjectionName(projection_name_str) catch {
    err =>
      return wire_err_reply(
        @wire.WireDecodeError::InvalidDomainValue(
          field="projectionName",
          reason=Debug::to_repr(err).to_string(),
        ),
      )
  }
  match store.load_sync(name) {
    Some(pos) =>
      reply_of(@wire.WireReply::ok(@wire.encode_int64(pos.to_int64())))
    None => reply_of(@wire.WireReply::ok_unit())
  }
}

///|
/// Save a checkpoint to an `InMemoryCheckpointStore`.
#export_name("in_memory_checkpoint_store_save")
pub fn in_memory_checkpoint_store_save(
  handle : JsHandle,
  projection_name_str : String,
  position_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_checkpoint_store) is Some(store) else {
    return invalid_handle_reply(kind_in_memory_checkpoint_store)
  }
  let store : @memory.InMemoryCheckpointStore = store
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
  store.save_sync(name, pos)
  reply_of(@wire.WireReply::ok_unit())
}

///|
/// Create a new `InMemorySnapshotStore`.
#export_name("in_memory_snapshot_store_new")
pub fn in_memory_snapshot_store_new() -> JsBridgeReply {
  let store = @memory.InMemorySnapshotStore()
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_in_memory_snapshot_store, store),
  )
}

///|
/// Load a snapshot from an `InMemorySnapshotStore`.
#export_name("in_memory_snapshot_store_load")
pub fn in_memory_snapshot_store_load(
  handle : JsHandle,
  stream_id_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_snapshot_store) is Some(store) else {
    return invalid_handle_reply(kind_in_memory_snapshot_store)
  }
  let store : @memory.InMemorySnapshotStore = store
  let stream_id = @eventing.StreamId(stream_id_str) catch {
    err =>
      return wire_err_reply(
        @wire.WireDecodeError::InvalidDomainValue(
          field="streamId",
          reason=Debug::to_repr(err).to_string(),
        ),
      )
  }
  match store.load_sync(stream_id) {
    Some(snap) => {
      let out_blobs = @wire.BlobTable::new()
      let encoded = @wire.encode_snapshot(snap, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    }
    None => reply_of(@wire.WireReply::ok_unit())
  }
}

///|
/// Save a snapshot to an `InMemorySnapshotStore`.
#export_name("in_memory_snapshot_store_save")
pub fn in_memory_snapshot_store_save(
  handle : JsHandle,
  snapshot_json : String,
  blobs : JsBlobs,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_in_memory_snapshot_store) is Some(store) else {
    return invalid_handle_reply(kind_in_memory_snapshot_store)
  }
  let store : @memory.InMemorySnapshotStore = store
  let blob_table = decode_js_blobs(blobs) catch {
    err => return wire_err_reply(err)
  }
  let root = @wire.parse_json(snapshot_json) catch {
    err => return wire_err_reply(err)
  }
  let snap = @wire.decode_snapshot(root, blob_table) catch {
    err => return wire_err_reply(err)
  }
  store.save_sync(snap)
  reply_of(@wire.WireReply::ok_unit())
}
