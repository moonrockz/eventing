///|
/// Opaque handle to a Web Platform `{ indexedDB, IDBKeyRange }` environment.
/// Defaults to `IdbEnvironment::global()` (`globalThis.indexedDB` / `globalThis.IDBKeyRange`),
/// and accepts test-injected `IDBFactory` handles without introducing Node.js globals or
/// `process.env` reads into the published package.
#external
pub type IdbEnvironment

///|
/// Returns the runtime's `globalThis` IndexedDB environment (`globalThis.indexedDB` + `globalThis.IDBKeyRange`).
pub extern "js" fn IdbEnvironment::global() -> IdbEnvironment =
  #|() => ({
  #|  indexedDB: typeof globalThis !== "undefined" ? globalThis.indexedDB : null,
  #|  IDBKeyRange: typeof globalThis !== "undefined" ? globalThis.IDBKeyRange : null,
  #|})

///|
/// Returns an `IdbEnvironment` with no `IDBFactory` (useful for testing `IndexedDbOpenError::Unavailable`).
pub extern "js" fn IdbEnvironment::unavailable() -> IdbEnvironment =
  #|() => ({ indexedDB: null, IDBKeyRange: null })

///|
#external
priv type JsIdbDatabase

///|
#external
priv type JsOpenReply

///|
#external
priv type JsTxReply

///|
#external
priv type JsRequestList

///|
#external
priv type JsResponseList

///|
#external
priv type JsStepDirective

///|
#external
priv type JsValue

///|
extern "js" fn JsOpenReply::ok(self : JsOpenReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsOpenReply::kind(self : JsOpenReply) -> String =
  #|(r) => r.kind || "storage"

///|
extern "js" fn JsOpenReply::reason(self : JsOpenReply) -> String =
  #|(r) => r.reason || ""

///|
extern "js" fn JsOpenReply::store_name(self : JsOpenReply) -> String =
  #|(r) => r.storeName || ""

///|
extern "js" fn JsOpenReply::found_schema(self : JsOpenReply) -> Int32 =
  #|(r) => (r.found | 0)

///|
extern "js" fn JsOpenReply::max_supported(self : JsOpenReply) -> Int32 =
  #|(r) => (r.maxSupported | 0)

///|
extern "js" fn JsOpenReply::existing_version(self : JsOpenReply) -> Double =
  #|(r) => Number(r.existingVersion || 0)

///|
extern "js" fn JsOpenReply::db(self : JsOpenReply) -> JsIdbDatabase =
  #|(r) => r.db

///|
extern "js" fn js_close_db(db : JsIdbDatabase) -> Unit =
  #|(db) => {
  #|  try { db.close(); } catch (_) {}
  #|}

///|
extern "js" fn js_open_idb(
  env : IdbEnvironment,
  db_name : String,
  schema_version : Double,
  projection_stores : FixedArray[String],
  max_supported_format : Int32,
  on_versionchange : () -> Unit,
  on_abnormal_close : () -> Unit,
) -> @js_async.Promise[JsOpenReply] =
  #|(env, dbName, schemaVersion, projStores, maxSupported, onVersionChange, onAbnormalClose) =>
  #|  new Promise((resolve) => {
  #|    if (!env || !env.indexedDB || typeof env.indexedDB.open !== "function") {
  #|      resolve({
  #|        ok: false,
  #|        kind: "unavailable",
  #|        reason: "IndexedDB (IDBFactory) is not available in this runtime",
  #|      });
  #|      return;
  #|    }
  #|    let settled = false;
  #|    let upgraded = false;
  #|    let upgradeError = null;
  #|    const finish = (reply) => {
  #|      if (!settled) {
  #|        settled = true;
  #|        resolve(reply);
  #|      }
  #|    };
  #|    const createStores = (db, tx, writeMeta) => {
  #|      if (!db.objectStoreNames.contains("eventing_meta")) {
  #|        db.createObjectStore("eventing_meta");
  #|      }
  #|      if (!db.objectStoreNames.contains("eventing_events")) {
  #|        const events = db.createObjectStore("eventing_events", { keyPath: "global_pos_key" });
  #|        events.createIndex("by_stream_version", ["stream_id", "stream_version_key"], { unique: true });
  #|        events.createIndex("by_event_id", "event_id", { unique: true });
  #|        events.createIndex("by_stream_type_pos", ["stream_type", "global_pos_key"], { unique: false });
  #|      }
  #|      if (!db.objectStoreNames.contains("eventing_checkpoints")) {
  #|        db.createObjectStore("eventing_checkpoints");
  #|      }
  #|      if (!db.objectStoreNames.contains("eventing_snapshots")) {
  #|        db.createObjectStore("eventing_snapshots");
  #|      }
  #|      for (let i = 0; i < projStores.length; i += 1) {
  #|        const name = projStores[i];
  #|        if (!db.objectStoreNames.contains(name)) {
  #|          db.createObjectStore(name);
  #|        }
  #|      }
  #|      if (writeMeta) {
  #|        tx.objectStore("eventing_meta").put({ schema_format_version: maxSupported }, "schema");
  #|      }
  #|    };
  #|    let req;
  #|    try {
  #|      req = env.indexedDB.open(dbName, schemaVersion);
  #|    } catch (e) {
  #|      finish({ ok: false, kind: "unavailable", reason: String(e) });
  #|      return;
  #|    }
  #|    req.onblocked = () => {
  #|      finish({
  #|        ok: false,
  #|        kind: "blocked",
  #|        reason: "IndexedDB open blocked by another open connection",
  #|      });
  #|    };
  #|    req.onupgradeneeded = (event) => {
  #|      upgraded = true;
  #|      const db = req.result;
  #|      const tx = req.transaction;
  #|      try {
  #|        if (db.objectStoreNames.contains("eventing_meta")) {
  #|          const metaReq = tx.objectStore("eventing_meta").get("schema");
  #|          metaReq.onsuccess = () => {
  #|            const meta = metaReq.result;
  #|            if (
  #|              !meta ||
  #|              typeof meta.schema_format_version !== "number" ||
  #|              !Number.isInteger(meta.schema_format_version) ||
  #|              meta.schema_format_version < 1
  #|            ) {
  #|              upgradeError = {
  #|                ok: false,
  #|                kind: "missing_eventing_stores",
  #|                reason: "eventing_meta schema metadata record is missing or malformed",
  #|              };
  #|              try { tx.abort(); } catch (_) {}
  #|              return;
  #|            }
  #|            if (meta.schema_format_version > maxSupported) {
  #|              upgradeError = {
  #|                ok: false,
  #|                kind: "unsupported_schema",
  #|                found: meta.schema_format_version,
  #|                maxSupported,
  #|              };
  #|              try { tx.abort(); } catch (_) {}
  #|              return;
  #|            }
  #|            try {
  #|              createStores(db, tx, false);
  #|            } catch (e) {
  #|              upgradeError = { ok: false, kind: "upgrade_aborted", reason: String(e) };
  #|              try { tx.abort(); } catch (_) {}
  #|            }
  #|          };
  #|          metaReq.onerror = () => {
  #|            upgradeError = { ok: false, kind: "upgrade_aborted", reason: String(metaReq.error) };
  #|            try { tx.abort(); } catch (_) {}
  #|          };
  #|        } else if (
  #|          event &&
  #|          event.oldVersion > 0 &&
  #|          !db.objectStoreNames.contains("eventing_events") &&
  #|          db.objectStoreNames.length > 0
  #|        ) {
  #|          upgradeError = {
  #|            ok: false,
  #|            kind: "missing_eventing_stores",
  #|            reason: "existing database does not contain eventing internal object stores",
  #|          };
  #|          try { tx.abort(); } catch (_) {}
  #|        } else {
  #|          createStores(db, tx, true);
  #|        }
  #|      } catch (e) {
  #|        upgradeError = { ok: false, kind: "upgrade_aborted", reason: String(e) };
  #|        try { tx.abort(); } catch (_) {}
  #|      }
  #|    };
  #|    req.onerror = () => {
  #|      if (settled) return;
  #|      if (upgradeError) {
  #|        finish(upgradeError);
  #|        return;
  #|      }
  #|      const err = req.error;
  #|      if (err && err.name === "VersionError") {
  #|        try {
  #|          const probe = env.indexedDB.open(dbName);
  #|          probe.onsuccess = () => {
  #|            const existing = probe.result.version;
  #|            try { probe.result.close(); } catch (_) {}
  #|            finish({ ok: false, kind: "version_too_low", existingVersion: existing, reason: String(err) });
  #|          };
  #|          probe.onerror = () => {
  #|            finish({ ok: false, kind: "version_too_low", existingVersion: 0, reason: String(err) });
  #|          };
  #|        } catch (_) {
  #|          finish({ ok: false, kind: "version_too_low", existingVersion: 0, reason: String(err) });
  #|        }
  #|        return;
  #|      }
  #|      if (err && err.name === "AbortError") {
  #|        finish({ ok: false, kind: "upgrade_aborted", reason: String(err) });
  #|        return;
  #|      }
  #|      finish({ ok: false, kind: "storage", reason: err ? String(err) : "IndexedDB open failed" });
  #|    };
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      if (settled) {
  #|        try { db.close(); } catch (_) {}
  #|        return;
  #|      }
  #|      const required = [
  #|        "eventing_meta",
  #|        "eventing_events",
  #|        "eventing_checkpoints",
  #|        "eventing_snapshots",
  #|      ];
  #|      for (let i = 0; i < required.length; i += 1) {
  #|        if (!db.objectStoreNames.contains(required[i])) {
  #|          try { db.close(); } catch (_) {}
  #|          finish({
  #|            ok: false,
  #|            kind: "missing_eventing_stores",
  #|            reason: "missing required internal object store: " + required[i],
  #|          });
  #|          return;
  #|        }
  #|      }
  #|      for (let i = 0; i < projStores.length; i += 1) {
  #|        if (!db.objectStoreNames.contains(projStores[i])) {
  #|          try { db.close(); } catch (_) {}
  #|          finish({
  #|            ok: false,
  #|            kind: "missing_projection_store",
  #|            storeName: projStores[i],
  #|          });
  #|          return;
  #|        }
  #|      }
  #|      const attachAndResolve = () => {
  #|        db.onversionchange = () => {
  #|          try { db.close(); } catch (_) {}
  #|          onVersionChange();
  #|        };
  #|        db.onclose = () => {
  #|          onAbnormalClose();
  #|        };
  #|        finish({ ok: true, db });
  #|      };
  #|      if (upgraded) {
  #|        attachAndResolve();
  #|        return;
  #|      }
  #|      try {
  #|        const tx = db.transaction(["eventing_meta"], "readonly");
  #|        const metaReq = tx.objectStore("eventing_meta").get("schema");
  #|        let metaResult = null;
  #|        metaReq.onsuccess = () => { metaResult = metaReq.result; };
  #|        tx.oncomplete = () => {
  #|          if (!metaResult || typeof metaResult.schema_format_version !== "number") {
  #|            try { db.close(); } catch (_) {}
  #|            finish({
  #|              ok: false,
  #|              kind: "missing_eventing_stores",
  #|              reason: "eventing_meta is missing the schema metadata record",
  #|            });
  #|            return;
  #|          }
  #|          if (metaResult.schema_format_version > maxSupported) {
  #|            try { db.close(); } catch (_) {}
  #|            finish({
  #|              ok: false,
  #|              kind: "unsupported_schema",
  #|              found: metaResult.schema_format_version,
  #|              maxSupported,
  #|            });
  #|            return;
  #|          }
  #|          attachAndResolve();
  #|        };
  #|        tx.onabort = () => {
  #|          try { db.close(); } catch (_) {}
  #|          finish({ ok: false, kind: "storage", reason: tx.error ? String(tx.error) : "meta check aborted" });
  #|        };
  #|      } catch (e) {
  #|        try { db.close(); } catch (_) {}
  #|        finish({ ok: false, kind: "storage", reason: String(e) });
  #|      }
  #|    };
  #|  })

///|
extern "js" fn js_key_str(s : String) -> JsValue =
  #|(s) => s

///|
extern "js" fn js_key_bin(b : Bytes) -> JsValue =
  #|(b) => new Uint8Array(b)

///|
extern "js" fn js_key_str_bin(s : String, b : Bytes) -> JsValue =
  #|(s, b) => [s, new Uint8Array(b)]

///|
fn encode_js_key(key : @core.IdbTxKey) -> JsValue {
  match key {
    @core.IdbTxKey::Str(s) => js_key_str(s)
    @core.IdbTxKey::Bin(b) => js_key_bin(b)
    @core.IdbTxKey::StrBin(s, b) => js_key_str_bin(s, b)
  }
}

///|
extern "js" fn js_range_all() -> JsValue =
  #|() => ({ kind: "all" })

///|
extern "js" fn js_range_only(k : JsValue) -> JsValue =
  #|(k) => ({ kind: "only", key: k })

///|
extern "js" fn js_range_lower(k : JsValue, open : Bool) -> JsValue =
  #|(k, open) => ({ kind: "lower", key: k, open })

///|
extern "js" fn js_range_upper(k : JsValue, open : Bool) -> JsValue =
  #|(k, open) => ({ kind: "upper", key: k, open })

///|
extern "js" fn js_range_bound(
  lower : JsValue,
  upper : JsValue,
  lower_open : Bool,
  upper_open : Bool,
) -> JsValue =
  #|(lower, upper, lowerOpen, upperOpen) => ({
  #|  kind: "bound",
  #|  lower,
  #|  upper,
  #|  lowerOpen,
  #|  upperOpen,
  #|})

///|
fn encode_js_range(range : @core.IdbKeyRange) -> JsValue {
  match range {
    @core.IdbKeyRange::All => js_range_all()
    @core.IdbKeyRange::Only(k) => js_range_only(encode_js_key(k))
    @core.IdbKeyRange::LowerBound(key~, open~) =>
      js_range_lower(encode_js_key(key), open)
    @core.IdbKeyRange::UpperBound(key~, open~) =>
      js_range_upper(encode_js_key(key), open)
    @core.IdbKeyRange::Bound(lower~, upper~, lower_open~, upper_open~) =>
      js_range_bound(
        encode_js_key(lower),
        encode_js_key(upper),
        lower_open,
        upper_open,
      )
  }
}

///|
extern "js" fn js_payload_json(raw : String) -> JsValue =
  #|(raw) => ({ json: raw })

///|
extern "js" fn js_payload_binary(
  content_type : String,
  bytes : Bytes,
) -> JsValue =
  #|(ct, b) => ({ binary: { content_type: ct, bytes: new Uint8Array(b) } })

///|
fn encode_js_payload(dto : @core.IdbPayloadDto) -> JsValue {
  match dto {
    @core.IdbPayloadDto::Json(raw) => js_payload_json(raw)
    @core.IdbPayloadDto::Binary(content_type~, bytes~) =>
      js_payload_binary(content_type, bytes)
  }
}

///|
extern "js" fn js_make_metadata(
  has_corr : Bool,
  corr : String,
  has_caus : Bool,
  caus : String,
  keys : FixedArray[String],
  vals : FixedArray[String],
) -> JsValue =
  #|(hasCorr, corr, hasCaus, caus, keys, vals) => {
  #|  const custom = [];
  #|  for (let i = 0; i < keys.length; i += 1) {
  #|    custom.push([keys[i], vals[i]]);
  #|  }
  #|  const meta = { custom };
  #|  if (hasCorr) meta.correlation_id = corr;
  #|  if (hasCaus) meta.causation_id = caus;
  #|  return meta;
  #|}

///|
fn encode_js_metadata(meta : @core.IdbMetadataDto) -> JsValue {
  let len = meta.custom.length()
  let keys = FixedArray::make(len, "")
  let vals = FixedArray::make(len, "")
  for i in 0..<len {
    keys[i] = meta.custom[i].0
    vals[i] = meta.custom[i].1
  }
  let (has_corr, corr) = match meta.correlation_id {
    Some(s) => (true, s)
    None => (false, "")
  }
  let (has_caus, caus) = match meta.causation_id {
    Some(s) => (true, s)
    None => (false, "")
  }
  js_make_metadata(has_corr, corr, has_caus, caus, keys, vals)
}

///|
extern "js" fn js_make_event_record(
  global_pos_key : Bytes,
  global_position : String,
  stream_id : String,
  has_stream_type : Bool,
  stream_type : String,
  stream_version_key : Bytes,
  stream_version : String,
  event_id : String,
  event_type : String,
  schema_version : Int32,
  recorded_at : String,
  metadata : JsValue,
  payload : JsValue,
) -> JsValue =
  #|(gpk, gp, sid, hasSt, st, svk, sv, eid, et, schVer, recAt, meta, payload) => {
  #|  const obj = {
  #|    global_pos_key: new Uint8Array(gpk),
  #|    global_position: gp,
  #|    stream_id: sid,
  #|    stream_version_key: new Uint8Array(svk),
  #|    stream_version: sv,
  #|    event_id: eid,
  #|    event_type: et,
  #|    schema_version: schVer,
  #|    recorded_at: recAt,
  #|    metadata: meta,
  #|    payload,
  #|  };
  #|  if (hasSt) obj.stream_type = st;
  #|  return obj;
  #|}

///|
extern "js" fn js_make_checkpoint_record(position : String) -> JsValue =
  #|(position) => ({ position })

///|
extern "js" fn js_make_snapshot_record(
  stream_version : String,
  schema_version : Int32,
  recorded_at : String,
  payload : JsValue,
) -> JsValue =
  #|(sv, schVer, recAt, payload) => ({
  #|  stream_version: sv,
  #|  schema_version: schVer,
  #|  recorded_at: recAt,
  #|  payload,
  #|})

///|
extern "js" fn js_make_projection_json(raw : String) -> JsValue =
  #|(raw) => ({ json: raw })

///|
extern "js" fn js_make_projection_binary(bytes : Bytes) -> JsValue =
  #|(b) => ({ binary: new Uint8Array(b) })

///|
extern "js" fn js_make_schema_meta(version : Int32) -> JsValue =
  #|(v) => ({ schema_format_version: v })

///|
fn encode_js_record(rec : @core.IdbRecord) -> JsValue {
  match rec {
    @core.IdbRecord::Event(ev) => {
      let (has_st, st) = match ev.stream_type {
        Some(s) => (true, s)
        None => (false, "")
      }
      js_make_event_record(
        ev.global_pos_key,
        ev.global_position,
        ev.stream_id,
        has_st,
        st,
        ev.stream_version_key,
        ev.stream_version,
        ev.event_id,
        ev.event_type,
        ev.schema_version,
        ev.recorded_at,
        encode_js_metadata(ev.metadata),
        encode_js_payload(ev.payload),
      )
    }
    @core.IdbRecord::Checkpoint(cp) => js_make_checkpoint_record(cp.position)
    @core.IdbRecord::Snapshot(sn) =>
      js_make_snapshot_record(
        sn.stream_version,
        sn.schema_version,
        sn.recorded_at,
        encode_js_payload(sn.payload),
      )
    @core.IdbRecord::Projection(@core.IdbProjectionValue::Json(v)) =>
      js_make_projection_json(v.stringify())
    @core.IdbRecord::Projection(@core.IdbProjectionValue::Binary(b)) =>
      js_make_projection_binary(b)
    @core.IdbRecord::SchemaMeta(v) => js_make_schema_meta(v)
  }
}

///|
extern "js" fn js_req_list_new() -> JsRequestList =
  #|() => []

///|
extern "js" fn js_req_push_get(
  list : JsRequestList,
  store : String,
  key : JsValue,
) -> Unit =
  #|(list, store, key) => { list.push({ op: "get", store, key }); }

///|
extern "js" fn js_req_push_get_by_index(
  list : JsRequestList,
  store : String,
  index : String,
  key : JsValue,
) -> Unit =
  #|(list, store, index, key) => { list.push({ op: "get_by_index", store, index, key }); }

///|
extern "js" fn js_req_push_cursor(
  list : JsRequestList,
  store : String,
  has_index : Bool,
  index : String,
  range : JsValue,
  dir : String,
  has_limit : Bool,
  limit : Int32,
) -> Unit =
  #|(list, store, hasIndex, index, range, dir, hasLimit, limit) => {
  #|  list.push({
  #|    op: "cursor",
  #|    store,
  #|    index: hasIndex ? index : null,
  #|    range,
  #|    dir,
  #|    limit: hasLimit ? limit : null,
  #|  });
  #|}

///|
extern "js" fn js_req_push_put(
  list : JsRequestList,
  store : String,
  has_key : Bool,
  key : JsValue,
  value : JsValue,
  stream_id : String,
  event_id : String,
) -> Unit =
  #|(list, store, hasKey, key, value, streamId, eventId) => {
  #|  list.push({
  #|    op: "put",
  #|    store,
  #|    hasKey,
  #|    key: hasKey ? key : undefined,
  #|    value,
  #|    streamId,
  #|    eventId,
  #|  });
  #|}

///|
extern "js" fn js_req_push_delete(
  list : JsRequestList,
  store : String,
  key : JsValue,
) -> Unit =
  #|(list, store, key) => { list.push({ op: "delete", store, key }); }

///|
fn encode_js_requests(
  requests : ReadOnlyArray[@core.IdbTxRequest],
) -> JsRequestList {
  let list = js_req_list_new()
  for req in requests {
    match req {
      @core.IdbTxRequest::Get(store~, key~) =>
        js_req_push_get(list, store, encode_js_key(key))
      @core.IdbTxRequest::GetByIndex(store~, index~, key~) =>
        js_req_push_get_by_index(list, store, index, encode_js_key(key))
      @core.IdbTxRequest::ReadCursor(store~, index~, range~, direction~, limit~) => {
        let (has_idx, idx) = match index {
          Some(i) => (true, i)
          None => (false, "")
        }
        let dir = match direction {
          @core.IdbCursorDirection::Next => "next"
          @core.IdbCursorDirection::Prev => "prev"
        }
        let (has_lim, lim) = match limit {
          Some(n) => (true, n)
          None => (false, 0)
        }
        js_req_push_cursor(
          list,
          store,
          has_idx,
          idx,
          encode_js_range(range),
          dir,
          has_lim,
          lim,
        )
      }
      @core.IdbTxRequest::Put(store~, key~, value~) => {
        let (has_k, k_val) = match key {
          Some(k) => (true, encode_js_key(k))
          None => (false, js_key_str(""))
        }
        let (sid, eid) = match value {
          @core.IdbRecord::Event(ev) => (ev.stream_id, ev.event_id)
          _ => ("", "")
        }
        js_req_push_put(
          list,
          store,
          has_k,
          k_val,
          encode_js_record(value),
          sid,
          eid,
        )
      }
      @core.IdbTxRequest::Delete(store~, key~) =>
        js_req_push_delete(list, store, encode_js_key(key))
    }
  }
  list
}

///|
extern "js" fn js_directive_complete() -> JsStepDirective =
  #|() => ({ kind: "complete" })

///|
extern "js" fn js_directive_abort() -> JsStepDirective =
  #|() => ({ kind: "abort" })

///|
extern "js" fn js_directive_batch(requests : JsRequestList) -> JsStepDirective =
  #|(requests) => ({ kind: "batch", requests })

///|
extern "js" fn js_resp_len(resps : JsResponseList) -> Int32 =
  #|(r) => r.length

///|
extern "js" fn js_resp_kind(resps : JsResponseList, i : Int32) -> String =
  #|(r, i) => r[i].kind

///|
extern "js" fn js_resp_store(resps : JsResponseList, i : Int32) -> String =
  #|(r, i) => r[i].store

///|
extern "js" fn js_resp_has_value(resps : JsResponseList, i : Int32) -> Bool =
  #|(r, i) => r[i].value !== undefined && r[i].value !== null

///|
extern "js" fn js_resp_value(resps : JsResponseList, i : Int32) -> JsValue =
  #|(r, i) => r[i].value

///|
extern "js" fn js_resp_records_len(resps : JsResponseList, i : Int32) -> Int32 =
  #|(r, i) => r[i].records.length

///|
extern "js" fn js_resp_record_at(
  resps : JsResponseList,
  i : Int32,
  j : Int32,
) -> JsValue =
  #|(r, i, j) => r[i].records[j]

///|
extern "js" fn js_field_str(obj : JsValue, key : String) -> String =
  #|(o, k) => (o && typeof o[k] === "string" ? o[k] : "")

///|
extern "js" fn js_field_has_str(obj : JsValue, key : String) -> Bool =
  #|(o, k) => !!(o && typeof o[k] === "string")

///|
extern "js" fn js_field_int32(obj : JsValue, key : String) -> Int32 =
  #|(o, k) => (o && typeof o[k] === "number" ? (o[k] | 0) : 0)

///|
extern "js" fn js_field_bytes(obj : JsValue, key : String) -> Bytes =
  #|(o, k) => {
  #|  const v = o ? o[k] : null;
  #|  if (v instanceof Uint8Array) return new Uint8Array(v);
  #|  if (v instanceof ArrayBuffer) return new Uint8Array(v);
  #|  if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
  #|  return new Uint8Array(0);
  #|}

///|
extern "js" fn js_field_obj(obj : JsValue, key : String) -> JsValue =
  #|(o, k) => (o ? o[k] : null)

///|
extern "js" fn js_has_field(obj : JsValue, key : String) -> Bool =
  #|(o, k) => !!(o && Object.prototype.hasOwnProperty.call(o, k) && o[k] !== undefined && o[k] !== null)

///|
fn decode_js_payload(
  raw : JsValue,
) -> @core.IdbPayloadDto raise @eventing.EventStoreError {
  if js_has_field(raw, "json") {
    @core.IdbPayloadDto::Json(js_field_str(raw, "json"))
  } else if js_has_field(raw, "binary") {
    let bin = js_field_obj(raw, "binary")
    @core.IdbPayloadDto::Binary(
      content_type=js_field_str(bin, "content_type"),
      bytes=js_field_bytes(bin, "bytes"),
    )
  } else {
    raise @eventing.EventStoreError::StorageError(
      reason="corrupt IndexedDB payload DTO: missing 'json' or 'binary' tag",
    )
  }
}

///|
extern "js" fn js_custom_entry_keys(obj : JsValue) -> FixedArray[String] =
  #|(o) => {
  #|  if (Array.isArray(o)) {
  #|    return o.filter((e) => Array.isArray(e) && typeof e[0] === "string").map((e) => e[0]);
  #|  }
  #|  if (o && typeof o === "object") return Object.keys(o);
  #|  return [];
  #|}

///|
extern "js" fn js_custom_entry_vals(obj : JsValue) -> FixedArray[String] =
  #|(o) => {
  #|  if (Array.isArray(o)) {
  #|    return o.filter((e) => Array.isArray(e) && typeof e[0] === "string").map((e) => (typeof e[1] === "string" ? e[1] : ""));
  #|  }
  #|  if (o && typeof o === "object") {
  #|    return Object.keys(o).map((k) => (typeof o[k] === "string" ? o[k] : ""));
  #|  }
  #|  return [];
  #|}

///|
fn decode_js_metadata(raw : JsValue) -> @core.IdbMetadataDto {
  let corr = if js_field_has_str(raw, "correlation_id") {
    Some(js_field_str(raw, "correlation_id"))
  } else {
    None
  }
  let caus = if js_field_has_str(raw, "causation_id") {
    Some(js_field_str(raw, "causation_id"))
  } else {
    None
  }
  let custom_obj = js_field_obj(raw, "custom")
  let keys = js_custom_entry_keys(custom_obj)
  let vals = js_custom_entry_vals(custom_obj)
  let pairs : Array[(String, String)] = []
  for i in 0..<keys.length() {
    pairs.push((keys[i], vals[i]))
  }
  {
    correlation_id: corr,
    causation_id: caus,
    custom: ReadOnlyArray::from_array(pairs),
  }
}

///|
fn decode_js_record(
  store : String,
  raw : JsValue,
) -> @core.IdbRecord raise @eventing.EventStoreError {
  if store == @core.events_store_name {
    let st = if js_field_has_str(raw, "stream_type") {
      Some(js_field_str(raw, "stream_type"))
    } else {
      None
    }
    @core.IdbRecord::Event({
      global_pos_key: js_field_bytes(raw, "global_pos_key"),
      global_position: js_field_str(raw, "global_position"),
      stream_id: js_field_str(raw, "stream_id"),
      stream_type: st,
      stream_version_key: js_field_bytes(raw, "stream_version_key"),
      stream_version: js_field_str(raw, "stream_version"),
      event_id: js_field_str(raw, "event_id"),
      event_type: js_field_str(raw, "event_type"),
      schema_version: js_field_int32(raw, "schema_version"),
      recorded_at: js_field_str(raw, "recorded_at"),
      metadata: decode_js_metadata(js_field_obj(raw, "metadata")),
      payload: decode_js_payload(js_field_obj(raw, "payload")),
    })
  } else if store == @core.checkpoints_store_name {
    @core.IdbRecord::Checkpoint({ position: js_field_str(raw, "position"), })
  } else if store == @core.snapshots_store_name {
    @core.IdbRecord::Snapshot({
      stream_version: js_field_str(raw, "stream_version"),
      schema_version: js_field_int32(raw, "schema_version"),
      recorded_at: js_field_str(raw, "recorded_at"),
      payload: decode_js_payload(js_field_obj(raw, "payload")),
    })
  } else if store == @core.meta_store_name {
    @core.IdbRecord::SchemaMeta(js_field_int32(raw, "schema_format_version"))
  } else if js_has_field(raw, "json") {
    let parsed = @json.parse(js_field_str(raw, "json")) catch {
      err =>
        raise @eventing.EventStoreError::StorageError(
          reason="corrupt JSON in projection store '\{store}': \{@debug.to_string(err)}",
        )
    }
    @core.IdbRecord::Projection(@core.IdbProjectionValue::Json(parsed))
  } else if js_has_field(raw, "binary") {
    @core.IdbRecord::Projection(
      @core.IdbProjectionValue::Binary(js_field_bytes(raw, "binary")),
    )
  } else {
    raise @eventing.EventStoreError::StorageError(
      reason="corrupt record in projection store '\{store}': missing 'json' or 'binary' tag",
    )
  }
}

///|
fn decode_js_responses(
  resps : JsResponseList,
) -> ReadOnlyArray[@core.IdbTxResponse] raise @eventing.EventStoreError {
  let len = js_resp_len(resps)
  let out : Array[@core.IdbTxResponse] = []
  for i in 0..<len {
    let kind = js_resp_kind(resps, i)
    let store = js_resp_store(resps, i)
    if kind == "record" {
      if js_resp_has_value(resps, i) {
        out.push(
          @core.IdbTxResponse::Record(
            Some(decode_js_record(store, js_resp_value(resps, i))),
          ),
        )
      } else {
        out.push(@core.IdbTxResponse::Record(None))
      }
    } else if kind == "records" {
      let rlen = js_resp_records_len(resps, i)
      let items : Array[@core.IdbRecord] = []
      for j in 0..<rlen {
        items.push(decode_js_record(store, js_resp_record_at(resps, i, j)))
      }
      out.push(@core.IdbTxResponse::Records(ReadOnlyArray::from_array(items)))
    } else {
      out.push(@core.IdbTxResponse::Written)
    }
  }
  ReadOnlyArray::from_array(out)
}

///|
extern "js" fn JsTxReply::ok(self : JsTxReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsTxReply::kind(self : JsTxReply) -> String =
  #|(r) => r.kind || "storage"

///|
extern "js" fn JsTxReply::reason(self : JsTxReply) -> String =
  #|(r) => r.reason || ""

///|
extern "js" fn JsTxReply::stream_id(self : JsTxReply) -> String =
  #|(r) => r.streamId || ""

///|
extern "js" fn JsTxReply::event_id(self : JsTxReply) -> String =
  #|(r) => r.eventId || ""

///|
extern "js" fn js_run_tx(
  env : IdbEnvironment,
  db : JsIdbDatabase,
  stores : FixedArray[String],
  mode : String,
  durability : String,
  start_step : () -> JsStepDirective,
  next_step : (JsResponseList) -> JsStepDirective,
) -> @js_async.Promise[JsTxReply] =
  #|(env, db, stores, mode, durability, startStep, nextStep) =>
  #|  new Promise((resolve) => {
  #|    let settled = false;
  #|    let abortedByProgram = false;
  #|    let requestError = null;
  #|    const finish = (reply) => {
  #|      if (!settled) {
  #|        settled = true;
  #|        resolve(reply);
  #|      }
  #|    };
  #|    const kr = (env && env.IDBKeyRange) || (typeof globalThis !== "undefined" ? globalThis.IDBKeyRange : null);
  #|    const buildRange = (spec) => {
  #|      if (!spec || spec.kind === "all") return null;
  #|      if (!kr) throw new Error("IDBKeyRange is not available");
  #|      if (spec.kind === "only") return kr.only(spec.key);
  #|      if (spec.kind === "lower") return kr.lowerBound(spec.key, !!spec.open);
  #|      if (spec.kind === "upper") return kr.upperBound(spec.key, !!spec.open);
  #|      if (spec.kind === "bound") return kr.bound(spec.lower, spec.upper, !!spec.lowerOpen, !!spec.upperOpen);
  #|      return null;
  #|    };
  #|    const classifyError = (err, streamId, eventId) => {
  #|      if (err && err.name === "ConstraintError" && streamId && eventId) {
  #|        const msg = String(err.message || err).toLowerCase();
  #|        if (msg.includes("by_event_id") || msg.includes("event_id")) {
  #|          return "constraint";
  #|        }
  #|      }
  #|      return "storage";
  #|    };
  #|    let tx;
  #|    try {
  #|      if (mode === "readwrite") {
  #|        tx = db.transaction(stores, mode, { durability });
  #|      } else {
  #|        tx = db.transaction(stores, mode);
  #|      }
  #|    } catch (e) {
  #|      finish({ ok: false, kind: "storage", reason: String(e) });
  #|      return;
  #|    }
  #|    tx.oncomplete = () => {
  #|      finish({ ok: true });
  #|    };
  #|    tx.onabort = () => {
  #|      if (abortedByProgram) {
  #|        finish({ ok: false, kind: "program_abort" });
  #|      } else if (requestError) {
  #|        finish(requestError);
  #|      } else {
  #|        const err = tx.error;
  #|        finish({
  #|          ok: false,
  #|          kind: classifyError(err),
  #|          reason: err ? String(err) : "IndexedDB transaction aborted",
  #|        });
  #|      }
  #|    };
  #|    tx.onerror = () => {
  #|      if (!requestError && tx.error) {
  #|        requestError = {
  #|          ok: false,
  #|          kind: classifyError(tx.error),
  #|          reason: String(tx.error),
  #|        };
  #|      }
  #|    };
  #|    const runStep = (directive) => {
  #|      if (!directive || directive.kind === "complete") {
  #|        return;
  #|      }
  #|      if (directive.kind === "abort") {
  #|        abortedByProgram = true;
  #|        try { tx.abort(); } catch (_) { finish({ ok: false, kind: "program_abort" }); }
  #|        return;
  #|      }
  #|      const reqs = directive.requests;
  #|      if (!reqs || reqs.length === 0) {
  #|        runStep(nextStep([]));
  #|        return;
  #|      }
  #|      const results = new Array(reqs.length);
  #|      let remaining = reqs.length;
  #|      let failed = false;
  #|      const onSubDone = (idx, value) => {
  #|        if (failed) return;
  #|        results[idx] = value;
  #|        remaining -= 1;
  #|        if (remaining === 0) {
  #|          try {
  #|            runStep(nextStep(results));
  #|          } catch (e) {
  #|            failed = true;
  #|            requestError = { ok: false, kind: "storage", reason: String(e) };
  #|            try { tx.abort(); } catch (_) { finish(requestError); }
  #|          }
  #|        }
  #|      };
  #|      const onSubFail = (err, streamId, eventId) => {
  #|        if (failed) return;
  #|        failed = true;
  #|        requestError = {
  #|          ok: false,
  #|          kind: classifyError(err, streamId, eventId),
  #|          reason: err ? String(err) : "IndexedDB request failed",
  #|          streamId: streamId || "",
  #|          eventId: eventId || "",
  #|        };
  #|        try { tx.abort(); } catch (_) {}
  #|      };
  #|      for (let i = 0; i < reqs.length; i += 1) {
  #|        if (failed) break;
  #|        const r = reqs[i];
  #|        try {
  #|          const os = tx.objectStore(r.store);
  #|          if (r.op === "get") {
  #|            const idbReq = os.get(r.key);
  #|            idbReq.onsuccess = () => onSubDone(i, { kind: "record", store: r.store, value: idbReq.result });
  #|            idbReq.onerror = (ev) => { ev.preventDefault(); onSubFail(idbReq.error); };
  #|          } else if (r.op === "get_by_index") {
  #|            const idbReq = os.index(r.index).get(r.key);
  #|            idbReq.onsuccess = () => onSubDone(i, { kind: "record", store: r.store, value: idbReq.result });
  #|            idbReq.onerror = (ev) => { ev.preventDefault(); onSubFail(idbReq.error); };
  #|          } else if (r.op === "cursor") {
  #|            if (r.limit !== null && r.limit <= 0) {
  #|              onSubDone(i, { kind: "records", store: r.store, records: [] });
  #|            } else {
  #|              const src = r.index ? os.index(r.index) : os;
  #|              const range = buildRange(r.range);
  #|              const items = [];
  #|              const curReq = src.openCursor(range, r.dir);
  #|              curReq.onsuccess = () => {
  #|                const cursor = curReq.result;
  #|                if (!cursor) {
  #|                  onSubDone(i, { kind: "records", store: r.store, records: items });
  #|                  return;
  #|                }
  #|                items.push(cursor.value);
  #|                if (r.limit !== null && items.length >= r.limit) {
  #|                  onSubDone(i, { kind: "records", store: r.store, records: items });
  #|                  return;
  #|                }
  #|                cursor.continue();
  #|              };
  #|              curReq.onerror = (ev) => { ev.preventDefault(); onSubFail(curReq.error); };
  #|            }
  #|          } else if (r.op === "put") {
  #|            const idbReq = r.hasKey ? os.put(r.value, r.key) : os.put(r.value);
  #|            idbReq.onsuccess = () => onSubDone(i, { kind: "written", store: r.store });
  #|            idbReq.onerror = (ev) => { ev.preventDefault(); onSubFail(idbReq.error, r.streamId, r.eventId); };
  #|          } else if (r.op === "delete") {
  #|            const idbReq = os.delete(r.key);
  #|            idbReq.onsuccess = () => onSubDone(i, { kind: "written", store: r.store });
  #|            idbReq.onerror = (ev) => { ev.preventDefault(); onSubFail(idbReq.error); };
  #|          } else {
  #|            onSubFail(new Error("unknown IdbTxRequest op: " + r.op));
  #|          }
  #|        } catch (e) {
  #|          onSubFail(e, r.streamId, r.eventId);
  #|        }
  #|      }
  #|    };
  #|    try {
  #|      runStep(startStep());
  #|    } catch (e) {
  #|      requestError = { ok: false, kind: "storage", reason: String(e) };
  #|      try { tx.abort(); } catch (_) { finish(requestError); }
  #|    }
  #|  })

///|
/// `js`-target `IdbBackend` interpreting `IdbTxStep` programs inside a single
/// Web Platform `IDBTransaction` callback chain with zero mid-transaction `await`s.
pub struct BrowserIdbBackend {
  priv env : IdbEnvironment
  priv db : JsIdbDatabase
  priv close_reason_ref : Ref[@core.IndexedDbCloseReason?]
}

///|
fn open_reply_to_error(
  reply : JsOpenReply,
  requested_version : @core.IndexedDbSchemaVersion,
) -> @core.IndexedDbOpenError {
  let kind = reply.kind()
  if kind == "unavailable" {
    @core.IndexedDbOpenError::Unavailable(reason=reply.reason())
  } else if kind == "unsupported_schema" {
    @core.IndexedDbOpenError::UnsupportedSchemaVersion(
      found=reply.found_schema(),
      max_supported=reply.max_supported(),
    )
  } else if kind == "version_too_low" {
    @core.IndexedDbOpenError::VersionTooLow(
      requested=requested_version.to_int64(),
      existing=reply.existing_version().to_int64(),
    )
  } else if kind == "blocked" {
    @core.IndexedDbOpenError::Blocked(reason=reply.reason())
  } else if kind == "upgrade_aborted" {
    @core.IndexedDbOpenError::UpgradeAborted(reason=reply.reason())
  } else if kind == "missing_projection_store" {
    let raw_name = reply.store_name()
    let parsed = @core.ObjectStoreName(raw_name) catch {
      _ =>
        return @core.IndexedDbOpenError::StorageError(
          reason="missing projection store '\{raw_name}'",
        )
    }
    @core.IndexedDbOpenError::MissingProjectionStore(name=parsed)
  } else if kind == "missing_eventing_stores" {
    @core.IndexedDbOpenError::MissingEventingStores(reason=reply.reason())
  } else {
    @core.IndexedDbOpenError::StorageError(reason=reply.reason())
  }
}

///|
/// Opens a `BrowserIdbBackend` against `env` using `config`.
pub async fn BrowserIdbBackend::open(
  config : @core.IndexedDbConfig,
  env~ : IdbEnvironment = IdbEnvironment::global(),
  on_external_close~ : () -> Unit = () => (),
) -> BrowserIdbBackend raise @core.IndexedDbOpenError {
  let proj_specs = config.projection_stores()
  let proj_names = FixedArray::make(proj_specs.length(), "")
  for i in 0..<proj_specs.length() {
    proj_names[i] = proj_specs[i].name().as_string()
  }
  let close_reason_ref : Ref[@core.IndexedDbCloseReason?] = Ref(None)
  let on_versionchange = () => {
    if close_reason_ref.val is None {
      close_reason_ref.val = Some(@core.IndexedDbCloseReason::VersionChange)
      on_external_close()
    }
  }
  let on_abnormal_close = () => {
    if close_reason_ref.val is None {
      close_reason_ref.val = Some(@core.IndexedDbCloseReason::Abnormal)
      on_external_close()
    }
  }
  let reply = js_open_idb(
    env,
    config.database().as_string(),
    config.schema_version().to_int64().to_double(),
    proj_names,
    @core.current_schema_format_version,
    on_versionchange,
    on_abnormal_close,
  ).wait() catch {
    err =>
      raise @core.IndexedDbOpenError::StorageError(
        reason="IndexedDB open promise rejected: \{@debug.to_string(err)}",
      )
  }
  if !reply.ok() {
    raise open_reply_to_error(reply, config.schema_version())
  }
  { env, db: reply.db(), close_reason_ref, }
}

///|
pub impl @core.IdbBackend for BrowserIdbBackend with fn is_closed(self) {
  self.close_reason_ref.val is Some(_)
}

///|
pub impl @core.IdbBackend for BrowserIdbBackend with fn close_reason(self) {
  self.close_reason_ref.val
}

///|
pub impl @core.IdbBackend for BrowserIdbBackend with fn close(self) {
  if self.close_reason_ref.val is None {
    self.close_reason_ref.val = Some(@core.IndexedDbCloseReason::Explicit)
    js_close_db(self.db)
  }
}

///|
pub impl @core.IdbBackend for BrowserIdbBackend with fn run_tx(
  self,
  stores~,
  mode~,
  start~,
) {
  if self.close_reason_ref.val is Some(_) {
    raise @eventing.EventStoreError::StorageError(
      reason="IndexedDB store is closed",
    )
  }
  let store_arr = FixedArray::make(stores.length(), "")
  for i in 0..<stores.length() {
    store_arr[i] = stores[i]
  }
  let (mode_str, durability_str) = match mode {
    @core.IdbTxMode::ReadOnly => ("readonly", "default")
    @core.IdbTxMode::ReadWrite(dur) => ("readwrite", dur.as_string())
  }
  let mut current_next : ((ReadOnlyArray[@core.IdbTxResponse]) -> @core.IdbTxStep)? = None
  let mut program_abort_err : @eventing.EventStoreError? = None
  let step_to_directive = fn(step : @core.IdbTxStep) -> JsStepDirective {
    match step {
      @core.IdbTxStep::Complete => {
        current_next = None
        js_directive_complete()
      }
      @core.IdbTxStep::Abort(err) => {
        current_next = None
        program_abort_err = Some(err)
        js_directive_abort()
      }
      @core.IdbTxStep::Batch(requests~, next~) => {
        current_next = Some(next)
        js_directive_batch(encode_js_requests(requests))
      }
    }
  }
  let start_step = fn() -> JsStepDirective { step_to_directive(start()) }
  let next_step = fn(js_resps : JsResponseList) -> JsStepDirective {
    match current_next {
      None => js_directive_complete()
      Some(next_fn) => {
        let decoded = decode_js_responses(js_resps) catch {
          err => {
            program_abort_err = Some(err)
            return js_directive_abort()
          }
        }
        step_to_directive(next_fn(decoded))
      }
    }
  }
  let reply = js_run_tx(
    self.env,
    self.db,
    store_arr,
    mode_str,
    durability_str,
    start_step,
    next_step,
  ).wait() catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="IndexedDB transaction promise rejected: \{@debug.to_string(err)}",
      )
  }
  if reply.ok() {
    return
  }
  if reply.kind() == "program_abort" {
    match program_abort_err {
      Some(err) => raise err
      None =>
        raise @eventing.EventStoreError::StorageError(
          reason="IndexedDB transaction aborted by program",
        )
    }
  }
  if reply.kind() == "constraint" {
    let raw_sid = reply.stream_id()
    let raw_eid = reply.event_id()
    if !raw_sid.is_empty() && !raw_eid.is_empty() {
      let sid = @eventing.StreamId(raw_sid) catch {
        _ =>
          raise @eventing.EventStoreError::StorageError(reason=reply.reason())
      }
      let eid = @eventing.EventId(raw_eid) catch {
        _ =>
          raise @eventing.EventStoreError::StorageError(reason=reply.reason())
      }
      raise @eventing.EventStoreError::DuplicateEventId(
        stream_id=sid,
        event_id=eid,
      )
    }
  }
  raise @eventing.EventStoreError::StorageError(reason=reply.reason())
}
