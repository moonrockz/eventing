///|
let kind_sqlite_db : String = "SqliteDatabase"

///|
let kind_sqlite_event_store : String = "SqliteEventStore"

///|
let kind_sqlite_tx : String = "SqliteTransaction"

///|
priv struct ManagedSqliteDatabase {
  db : @eventing_sqlite.SqliteDatabase
  clock_slot : Ref[@eventing.Timestamp]
}

///|
priv struct ManagedSqliteEventStore {
  store : @eventing_sqlite.SqliteEventStore
  clock_slot : Ref[@eventing.Timestamp]
}

///|
priv struct ManagedSqliteTx {
  tx : @eventing_sqlite.SqliteTransaction
  active : Ref[Bool]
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
fn decode_sql_params(
  params_json : String,
  blobs : JsBlobs,
) -> ReadOnlyArray[@moondb.Value] raise @wire.WireDecodeError {
  let blob_table = decode_js_blobs(blobs)
  let parsed = @wire.parse_json(params_json)
  let arr = @wire.expect_array(parsed, field="params")
  let values : Array[@moondb.Value] = []
  for item in arr {
    values.push(@sqlite_wire.decode_value(item, blob_table))
  }
  ReadOnlyArray::from_array(values)
}

///|
#export_name("sqlite_parse_primitive")
pub fn sqlite_parse_primitive(
  kind : String,
  input_json : String,
) -> JsBridgeReply {
  let parsed = @wire.parse_json(input_json) catch {
    err => return wire_err_reply(err)
  }
  match kind {
    "sqliteFilePath" => {
      let s = @wire.expect_string(parsed, field="sqliteFilePath") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing_sqlite.SqliteFilePath(s) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@sqlite_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(Json::string(v.as_string())))
    }
    "busyTimeout" => {
      let n = @wire.expect_int32(parsed, field="busyTimeout") catch {
        err => return wire_err_reply(err)
      }
      let v = @eventing_sqlite.BusyTimeout(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(@sqlite_wire.encode_config_error(err)),
          )
      }
      reply_of(@wire.WireReply::ok(@wire.encode_int32(v.millis())))
    }
    _ =>
      wire_err_reply(
        @wire.WireDecodeError::InvalidVariant(
          context="SqlitePrimitiveKind",
          tag=kind,
        ),
      )
  }
}

///|
#export_name("sqlite_open")
pub fn sqlite_open(config_json : String) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    let root = @wire.parse_json(config_json) catch {
      err => return wire_err_reply(err)
    }
    let map = @wire.expect_object(root, context="SqliteConfig") catch {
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
    let storage_json = @wire.require_field(map, "storage") catch {
      err => return wire_err_reply(err)
    }
    let (storage_tag, storage_payload) = @wire.expect_tagged(
      storage_json,
      context="SqliteStorage",
    ) catch {
      err => return wire_err_reply(err)
    }
    let mut cfg = match storage_tag {
      "memory" => {
        @wire.expect_unit_payload(
          storage_payload,
          context="SqliteStorage.memory",
        ) catch {
          err => return wire_err_reply(err)
        }
        @eventing_sqlite.SqliteConfig::in_memory(clock~)
      }
      "file" => {
        let f_map = @wire.expect_object(
          storage_payload,
          context="SqliteStorage.file",
        ) catch {
          err => return wire_err_reply(err)
        }
        let path_str = @wire.expect_string(
          @wire.require_field(f_map, "path") catch {
            err => return wire_err_reply(err)
          },
          field="path",
        ) catch {
          err => return wire_err_reply(err)
        }
        let path = @eventing_sqlite.SqliteFilePath(path_str) catch {
          err =>
            return reply_of(
              @wire.WireReply::err(
                @wire.tag_value(
                  "driverError",
                  @wire.obj([
                    ("reason", Json::string(Debug::to_repr(err).to_string())),
                  ]),
                ),
              ),
            )
        }
        let journal_mode : @eventing_sqlite.FileJournalMode? = match
          f_map.get("journalMode") {
          Some(v) =>
            Some(
              @sqlite_wire.decode_journal_mode(v) catch {
                err => return wire_err_reply(err)
              },
            )
          None => None
        }
        @eventing_sqlite.SqliteConfig::file(path, clock~, journal_mode?)
      }
      _ =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidVariant(
            context="SqliteStorage",
            tag=storage_tag,
          ),
        )
    }
    if map.get("busyTimeoutMillis") is Some(v) {
      let n = @wire.expect_int32(v, field="busyTimeoutMillis") catch {
        err => return wire_err_reply(err)
      }
      let bt = @eventing_sqlite.BusyTimeout(n) catch {
        err =>
          return reply_of(
            @wire.WireReply::err(
              @wire.tag_value(
                "driverError",
                @wire.obj([
                  ("reason", Json::string(Debug::to_repr(err).to_string())),
                ]),
              ),
            ),
          )
      }
      cfg = cfg.with_busy_timeout(bt)
    }
    let db = @eventing_sqlite.SqliteDatabase::open(cfg) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@sqlite_wire.encode_open_error(err)),
        )
    }
    let managed : ManagedSqliteDatabase = { db, clock_slot, }
    reply_with_handle(
      @wire.WireReply::ok_unit(),
      wrap_handle(kind_sqlite_db, managed),
    )
  })
}

///|
#export_name("sqlite_set_clock")
pub fn sqlite_set_clock(
  handle : JsHandle,
  millis_str : String,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_db)
  }
  let managed : ManagedSqliteDatabase = managed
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
#export_name("sqlite_event_store")
pub fn sqlite_event_store(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_db)
  }
  let managed : ManagedSqliteDatabase = managed
  let es : ManagedSqliteEventStore = {
    store: managed.db.event_store(),
    clock_slot: managed.clock_slot,
  }
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_sqlite_event_store, es),
  )
}

///|
#export_name("sqlite_with_inline_projection")
pub fn sqlite_with_inline_projection(
  handle : JsHandle,
  projection_cb : JsCallback,
) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_sqlite_event_store) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_event_store)
  }
  let managed : ManagedSqliteEventStore = managed
  let proj = @eventing_sqlite.inline_projection((tx, events) => {
    let active = Ref(true)
    let tx_handle = wrap_handle(kind_sqlite_tx, ManagedSqliteTx::{ tx, active, })
    defer {
      active.val = false
    }
    let out_blobs = @wire.BlobTable::new()
    let encoded_events : Array[Json] = []
    for ev in events {
      encoded_events.push(@wire.encode_stored_event(ev, out_blobs))
    }
    let outcome = js_invoke_tx_projection(
      projection_cb,
      tx_handle,
      Json::array(encoded_events).stringify(),
      to_fixed_blobs(out_blobs.to_readonly_array()),
    )
    if !js_outcome_ok(outcome) {
      raise @eventing.EventStoreError::StorageError(
        reason=js_outcome_error(outcome),
      )
    }
    let raw_json = @wire.parse_json(js_outcome_json(outcome)) catch {
      err => raise @eventing.EventStoreError::StorageError(reason=err.message())
    }
    let map = @wire.expect_object(raw_json, context="SqliteProjectionResult") catch {
      err => raise @eventing.EventStoreError::StorageError(reason=err.message())
    }
    if map.get("err") is Some(err_json) {
      let store_err = @wire.decode_event_store_error(err_json) catch {
        err =>
          raise @eventing.EventStoreError::StorageError(reason=err.message())
      }
      raise store_err
    }
  })
  let next_es : ManagedSqliteEventStore = {
    store: managed.store.with_inline_projection(proj),
    clock_slot: managed.clock_slot,
  }
  reply_with_handle(
    @wire.WireReply::ok_unit(),
    wrap_handle(kind_sqlite_event_store, next_es),
  )
}

///|
#export_name("sqlite_tx_execute")
pub fn sqlite_tx_execute(
  tx_handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> JsBridgeReply {
  guard unwrap_handle(tx_handle, kind_sqlite_tx) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_tx)
  }
  let managed : ManagedSqliteTx = managed
  if !managed.active.val {
    return reply_of(
      @wire.WireReply::err(
        @wire.tag_value(
          "storageError",
          @wire.obj([
            (
              "reason",
              Json::string("SQLite transaction handle is no longer active"),
            ),
          ]),
        ),
      ),
    )
  }
  let params = decode_sql_params(params_json, blobs) catch {
    err => return wire_err_reply(err)
  }
  let count = managed.tx.execute(sql, params) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_event_store_error(err)))
  }
  reply_of(@wire.WireReply::ok(@wire.encode_int64(count)))
}

///|
#export_name("sqlite_tx_query")
pub fn sqlite_tx_query(
  tx_handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> JsBridgeReply {
  guard unwrap_handle(tx_handle, kind_sqlite_tx) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_tx)
  }
  let managed : ManagedSqliteTx = managed
  if !managed.active.val {
    return reply_of(
      @wire.WireReply::err(
        @wire.tag_value(
          "storageError",
          @wire.obj([
            (
              "reason",
              Json::string("SQLite transaction handle is no longer active"),
            ),
          ]),
        ),
      ),
    )
  }
  let params = decode_sql_params(params_json, blobs) catch {
    err => return wire_err_reply(err)
  }
  let rows = managed.tx.query(sql, params) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_event_store_error(err)))
  }
  let out_blobs = @wire.BlobTable::new()
  let encoded : Array[Json] = []
  for row in rows {
    encoded.push(@sqlite_wire.encode_row(row, out_blobs))
  }
  reply_of(
    @wire.WireReply::ok(
      Json::array(encoded),
      blobs=out_blobs.to_readonly_array(),
    ),
  )
}

///|
#export_name("sqlite_tx_query_one")
pub fn sqlite_tx_query_one(
  tx_handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> JsBridgeReply {
  guard unwrap_handle(tx_handle, kind_sqlite_tx) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_tx)
  }
  let managed : ManagedSqliteTx = managed
  if !managed.active.val {
    return reply_of(
      @wire.WireReply::err(
        @wire.tag_value(
          "storageError",
          @wire.obj([
            (
              "reason",
              Json::string("SQLite transaction handle is no longer active"),
            ),
          ]),
        ),
      ),
    )
  }
  let params = decode_sql_params(params_json, blobs) catch {
    err => return wire_err_reply(err)
  }
  let row_opt = managed.tx.query_one(sql, params) catch {
    err =>
      return reply_of(@wire.WireReply::err(@wire.encode_event_store_error(err)))
  }
  match row_opt {
    Some(row) => {
      let out_blobs = @wire.BlobTable::new()
      let encoded = @sqlite_wire.encode_row(row, out_blobs)
      reply_of(
        @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
      )
    }
    None => reply_of(@wire.WireReply::ok_unit())
  }
}

///|
#export_name("sqlite_append")
pub fn sqlite_append(
  handle : JsHandle,
  request_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_event_store) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_event_store)
    }
    let managed : ManagedSqliteEventStore = managed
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
    let res = @eventing.EventStore::append(
      managed.store,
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
#export_name("sqlite_read_stream")
pub fn sqlite_read_stream(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_event_store) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_event_store)
    }
    let managed : ManagedSqliteEventStore = managed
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
    let options = match map.get("options") {
      Some(v) =>
        @wire.decode_read_stream_options(v) catch {
          err => return wire_err_reply(err)
        }
      None => @eventing.ReadStreamOptions::default()
    }
    let events = @eventing.EventStore::read_stream(
      managed.store,
      stream_id,
      options~,
    ) catch {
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
#export_name("sqlite_read_all")
pub fn sqlite_read_all(
  handle : JsHandle,
  request_json : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_event_store) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_event_store)
    }
    let managed : ManagedSqliteEventStore = managed
    let root = @wire.parse_json(request_json) catch {
      err => return wire_err_reply(err)
    }
    let options = @wire.decode_read_all_options(root) catch {
      err => return wire_err_reply(err)
    }
    let events = @eventing.EventStore::read_all(managed.store, options~) catch {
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
#export_name("sqlite_stream_version")
pub fn sqlite_stream_version(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_event_store) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_event_store)
    }
    let managed : ManagedSqliteEventStore = managed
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
    let version = @eventing.EventStore::stream_version(managed.store, stream_id) catch {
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
#export_name("sqlite_checkpoint_load")
pub fn sqlite_checkpoint_load(
  handle : JsHandle,
  projection_name_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let name = @eventing.ProjectionName(projection_name_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="projectionName",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let pos = @eventing.CheckpointStore::load(
      managed.db.checkpoint_store(),
      name,
    ) catch {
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
#export_name("sqlite_checkpoint_save")
pub fn sqlite_checkpoint_save(
  handle : JsHandle,
  projection_name_str : String,
  position_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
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
    @eventing.CheckpointStore::save(managed.db.checkpoint_store(), name, pos) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("sqlite_snapshot_load")
pub fn sqlite_snapshot_load(
  handle : JsHandle,
  stream_id_str : String,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let stream_id = @eventing.StreamId(stream_id_str) catch {
      err =>
        return wire_err_reply(
          @wire.WireDecodeError::InvalidDomainValue(
            field="streamId",
            reason=Debug::to_repr(err).to_string(),
          ),
        )
    }
    let snap = @eventing.SnapshotStore::load(
      managed.db.snapshot_store(),
      stream_id,
    ) catch {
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
#export_name("sqlite_snapshot_save")
pub fn sqlite_snapshot_save(
  handle : JsHandle,
  snapshot_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let blob_table = decode_js_blobs(blobs) catch {
      err => return wire_err_reply(err)
    }
    let root = @wire.parse_json(snapshot_json) catch {
      err => return wire_err_reply(err)
    }
    let snap = @wire.decode_snapshot(root, blob_table) catch {
      err => return wire_err_reply(err)
    }
    @eventing.SnapshotStore::save(managed.db.snapshot_store(), snap) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("sqlite_execute")
pub fn sqlite_execute(
  handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let params = decode_sql_params(params_json, blobs) catch {
      err => return wire_err_reply(err)
    }
    let count = managed.db.execute(sql, params) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    reply_of(@wire.WireReply::ok(@wire.encode_int64(count)))
  })
}

///|
#export_name("sqlite_query")
pub fn sqlite_query(
  handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let params = decode_sql_params(params_json, blobs) catch {
      err => return wire_err_reply(err)
    }
    let rows = managed.db.query(sql, params) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    let out_blobs = @wire.BlobTable::new()
    let encoded : Array[Json] = []
    for row in rows {
      encoded.push(@sqlite_wire.encode_row(row, out_blobs))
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
#export_name("sqlite_query_one")
pub fn sqlite_query_one(
  handle : JsHandle,
  sql : String,
  params_json : String,
  blobs : JsBlobs,
) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    let params = decode_sql_params(params_json, blobs) catch {
      err => return wire_err_reply(err)
    }
    let row_opt = managed.db.query_one(sql, params) catch {
      err =>
        return reply_of(
          @wire.WireReply::err(@wire.encode_event_store_error(err)),
        )
    }
    match row_opt {
      Some(row) => {
        let out_blobs = @wire.BlobTable::new()
        let encoded = @sqlite_wire.encode_row(row, out_blobs)
        reply_of(
          @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
        )
      }
      None => reply_of(@wire.WireReply::ok_unit())
    }
  })
}

///|
#export_name("sqlite_close")
pub fn sqlite_close(handle : JsHandle) -> @js_async.Promise[JsBridgeReply] {
  @js_async.Promise::from_async(async fn() {
    guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
      return invalid_handle_reply(kind_sqlite_db)
    }
    let managed : ManagedSqliteDatabase = managed
    managed.db.close()
    reply_of(@wire.WireReply::ok_unit())
  })
}

///|
#export_name("sqlite_is_closed")
pub fn sqlite_is_closed(handle : JsHandle) -> JsBridgeReply {
  guard unwrap_handle(handle, kind_sqlite_db) is Some(managed) else {
    return invalid_handle_reply(kind_sqlite_db)
  }
  let managed : ManagedSqliteDatabase = managed
  reply_of(@wire.WireReply::ok(Json::boolean(managed.db.is_closed())))
}
