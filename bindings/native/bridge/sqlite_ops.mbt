///|
/// Native bridge operation handlers for `moonrockz/eventing-sqlite` (ops 200..213; inline projection
/// tx ops 220..223 added in Task 2.3).

///|
const OP_SQLITE_OPEN : UInt32 = 200U

///|
const OP_SQLITE_CLOSE : UInt32 = 201U

///|
const OP_SQLITE_IS_CLOSED : UInt32 = 202U

///|
const OP_SQLITE_EXECUTE : UInt32 = 203U

///|
const OP_SQLITE_QUERY : UInt32 = 204U

///|
const OP_SQLITE_QUERY_ONE : UInt32 = 205U

///|
const OP_SQLITE_APPEND : UInt32 = 206U

///|
const OP_SQLITE_READ_STREAM : UInt32 = 207U

///|
const OP_SQLITE_READ_ALL : UInt32 = 208U

///|
const OP_SQLITE_STREAM_VERSION : UInt32 = 209U

///|
const OP_SQLITE_CHECKPOINT_LOAD : UInt32 = 210U

///|
const OP_SQLITE_CHECKPOINT_SAVE : UInt32 = 211U

///|
const OP_SQLITE_SNAPSHOT_LOAD : UInt32 = 212U

///|
const OP_SQLITE_SNAPSHOT_SAVE : UInt32 = 213U

///|
const DEFAULT_CALLBACK_TIMEOUT_MS : Int32 = 30000

///|
fn decode_sqlite_sql_req(
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> (String, ReadOnlyArray[@moondb.Value]) raise @wire.WireDecodeError {
  let blob_table = @wire.BlobTable::from_blobs(blobs)
  let root = @wire.parse_json(json_text)
  let map = @wire.expect_object(root, context="SqliteSqlRequest")
  let sql = @wire.expect_string(@wire.require_field(map, "sql"), field="sql")
  let values : Array[@moondb.Value] = []
  if map.get("params") is Some(v) {
    let arr = @wire.expect_array(v, field="params")
    for item in arr {
      values.push(@sqlite_wire.decode_value(item, blob_table))
    }
  }
  (sql, ReadOnlyArray::from_array(values))
}

///|
async fn handle_sqlite_op(
  registry : HandleRegistry,
  session_id : UInt64,
  req_id : UInt64,
  op : UInt32,
  handle_id : UInt64,
  json_text : String,
  blobs : ReadOnlyArray[Bytes],
) -> Unit {
  match op {
    OP_SQLITE_OPEN => {
      let root = @wire.parse_json(json_text) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let map = @wire.expect_object(root, context="SqliteConfig") catch {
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
      let storage_json = @wire.require_field(map, "storage") catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let (storage_tag, storage_payload) = @wire.expect_tagged(
        storage_json,
        context="SqliteStorage",
      ) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let mut cfg = match storage_tag {
        "memory" => {
          @wire.expect_unit_payload(
            storage_payload,
            context="SqliteStorage.memory",
          ) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
          @eventing_sqlite.SqliteConfig::in_memory(clock~)
        }
        "file" => {
          let f_map = @wire.expect_object(
            storage_payload,
            context="SqliteStorage.file",
          ) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
          let path_str = @wire.expect_string(
            @wire.require_field(f_map, "path") catch {
              err => return send_wire_decode_err(session_id, req_id, err)
            },
            field="path",
          ) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
          let path = @eventing_sqlite.SqliteFilePath(path_str) catch {
            err =>
              return send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::err(
                  @wire.tag_value(
                    "driverError",
                    @wire.obj([("reason", Json::string(@debug.to_string(err)))]),
                  ),
                ),
              )
          }
          let journal_mode : @eventing_sqlite.FileJournalMode? = match
            f_map.get("journalMode") {
            Some(v) =>
              Some(
                @sqlite_wire.decode_journal_mode(v) catch {
                  err => return send_wire_decode_err(session_id, req_id, err)
                },
              )
            None => None
          }
          @eventing_sqlite.SqliteConfig::file(path, clock~, journal_mode?)
        }
        _ =>
          return send_wire_decode_err(
            session_id,
            req_id,
            @wire.WireDecodeError::InvalidVariant(
              context="SqliteStorage",
              tag=storage_tag,
            ),
          )
      }
      if map.get("busyTimeoutMillis") is Some(v) {
        let n = @wire.expect_int32(v, field="busyTimeoutMillis") catch {
          err => return send_wire_decode_err(session_id, req_id, err)
        }
        let bt = @eventing_sqlite.BusyTimeout(n) catch {
          err =>
            return send_wire_reply(
              session_id,
              req_id,
              @wire.WireReply::err(
                @wire.tag_value(
                  "driverError",
                  @wire.obj([("reason", Json::string(@debug.to_string(err)))]),
                ),
              ),
            )
        }
        cfg = cfg.with_busy_timeout(bt)
      }
      let callback_timeout_ms = match map.get("callbackTimeoutMs") {
        Some(v) => {
          let n = @wire.expect_int32(v, field="callbackTimeoutMs") catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
          if n <= 0 {
            return send_wire_decode_err(
              session_id,
              req_id,
              @wire.WireDecodeError::InvalidDomainValue(
                field="callbackTimeoutMs",
                reason="must be positive",
              ),
            )
          }
          n
        }
        None => DEFAULT_CALLBACK_TIMEOUT_MS
      }
      let db = @eventing_sqlite.SqliteDatabase::open(cfg) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@sqlite_wire.encode_open_error(err)),
          )
      }
      let hid = registry.insert(
        session_id,
        HandleValue::SqliteDatabase({
          db,
          clock_slot,
          is_custom_clock,
          callback_timeout_ms,
        }),
      )
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(
          @wire.obj([("handleId", @pg_wire.encode_uint64(hid))]),
        ),
      )
    }
    OP_SQLITE_CLOSE => {
      let _ = registry.get_sqlite(session_id, handle_id) catch {
        err =>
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
      registry.close_handle(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_SQLITE_IS_CLOSED =>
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
            SqliteDatabase(m) =>
              send_wire_reply(
                session_id,
                req_id,
                @wire.WireReply::ok(
                  Json::boolean(rec.closed || m.db.is_closed()),
                ),
              )
            other =>
              send_bridge_error(
                session_id,
                req_id,
                @pg_wire.BridgeErrorCode::WrongHandleKind,
                "expected SqliteDatabase for handle \{handle_id}, found \{other.kind_name()}",
              )
          }
        }
      }
    OP_SQLITE_EXECUTE => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let (sql, params) = decode_sqlite_sql_req(json_text, blobs) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let count = managed.db.execute(sql, params) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(
        session_id,
        req_id,
        @wire.WireReply::ok(@wire.encode_int64(count)),
      )
    }
    OP_SQLITE_QUERY => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let (sql, params) = decode_sqlite_sql_req(json_text, blobs) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let rows = managed.db.query(sql, params) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      let out_blobs = @wire.BlobTable::new()
      let encoded : Array[Json] = []
      for row in rows {
        encoded.push(@sqlite_wire.encode_row(row, out_blobs))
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
    OP_SQLITE_QUERY_ONE => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
        err => {
          let (code, reason) = handle_lookup_error_to_bridge(err)
          return send_bridge_error(session_id, req_id, code, reason)
        }
      }
      let (sql, params) = decode_sqlite_sql_req(json_text, blobs) catch {
        err => return send_wire_decode_err(session_id, req_id, err)
      }
      let row_opt = managed.db.query_one(sql, params) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      match row_opt {
        Some(row) => {
          let out_blobs = @wire.BlobTable::new()
          let encoded = @sqlite_wire.encode_row(row, out_blobs)
          send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::ok(encoded, blobs=out_blobs.to_readonly_array()),
          )
        }
        None => send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
      }
    }
    OP_SQLITE_APPEND => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let _ = managed.callback_timeout_ms
      let res = @eventing.EventStore::append(
        managed.db.event_store(),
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
    OP_SQLITE_READ_STREAM => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let options = match map.get("options") {
        Some(v) =>
          @wire.decode_read_stream_options(v) catch {
            err => return send_wire_decode_err(session_id, req_id, err)
          }
        None => @eventing.ReadStreamOptions::default()
      }
      let events = @eventing.EventStore::read_stream(
        managed.db.event_store(),
        stream_id,
        options~,
      ) catch {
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
    OP_SQLITE_READ_ALL => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let events = @eventing.EventStore::read_all(
        managed.db.event_store(),
        options~,
      ) catch {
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
    OP_SQLITE_STREAM_VERSION => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let version = @eventing.EventStore::stream_version(
        managed.db.event_store(),
        stream_id,
      ) catch {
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
    OP_SQLITE_CHECKPOINT_LOAD => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let pos = @eventing.CheckpointStore::load(
        managed.db.checkpoint_store(),
        name,
      ) catch {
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
    OP_SQLITE_CHECKPOINT_SAVE => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      @eventing.CheckpointStore::save(managed.db.checkpoint_store(), name, pos) catch {
        err =>
          return send_wire_reply(
            session_id,
            req_id,
            @wire.WireReply::err(@wire.encode_event_store_error(err)),
          )
      }
      send_wire_reply(session_id, req_id, @wire.WireReply::ok_unit())
    }
    OP_SQLITE_SNAPSHOT_LOAD => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      let snap = @eventing.SnapshotStore::load(
        managed.db.snapshot_store(),
        stream_id,
      ) catch {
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
    OP_SQLITE_SNAPSHOT_SAVE => {
      let managed = registry.get_sqlite(session_id, handle_id) catch {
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
      @eventing.SnapshotStore::save(managed.db.snapshot_store(), snap) catch {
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
        "unknown SQLite op code \{op}",
      )
  }
}
