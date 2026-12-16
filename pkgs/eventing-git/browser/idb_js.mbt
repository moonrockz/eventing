///|
/// Opaque handle to a Web Platform `{ indexedDB, IDBKeyRange }` environment.
/// Defaults to `BrowserIdbEnv::global()` (`globalThis.indexedDB` / `globalThis.IDBKeyRange`),
/// and accepts test-injected `IDBFactory` handles without introducing Node.js imports.
#external
pub type BrowserIdbEnv

///|
/// Return the runtime's `globalThis` IndexedDB environment.
pub extern "js" fn BrowserIdbEnv::global() -> BrowserIdbEnv =
  #|() => ({
  #|  indexedDB: typeof globalThis !== "undefined" ? globalThis.indexedDB : null,
  #|  IDBKeyRange: typeof globalThis !== "undefined" ? globalThis.IDBKeyRange : null,
  #|})

///|
/// Return a `BrowserIdbEnv` with no `IDBFactory` (for testing `BrowserStoreError::Unavailable`).
pub extern "js" fn BrowserIdbEnv::unavailable() -> BrowserIdbEnv =
  #|() => ({ indexedDB: null, IDBKeyRange: null })

///|
#external
priv type JsIdbDatabase

///|
#external
priv type JsOpenReply

///|
#external
priv type JsKvReply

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
extern "js" fn JsOpenReply::found_schema(self : JsOpenReply) -> Int32 =
  #|(r) => (r.found | 0)

///|
extern "js" fn JsOpenReply::max_supported(self : JsOpenReply) -> Int32 =
  #|(r) => (r.maxSupported | 0)

///|
extern "js" fn JsOpenReply::db(self : JsOpenReply) -> JsIdbDatabase =
  #|(r) => r.db

///|
extern "js" fn JsKvReply::ok(self : JsKvReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsKvReply::found(self : JsKvReply) -> Bool =
  #|(r) => !!r.found

///|
extern "js" fn JsKvReply::committed(self : JsKvReply) -> Bool =
  #|(r) => !!r.committed

///|
extern "js" fn JsKvReply::text(self : JsKvReply) -> String =
  #|(r) => typeof r.text === "string" ? r.text : ""

///|
extern "js" fn JsKvReply::code(self : JsKvReply) -> String =
  #|(r) => r.code || "idb_error"

///|
extern "js" fn js_close_idb(db : JsIdbDatabase) -> Unit =
  #|(db) => {
  #|  try { db.close(); } catch (_) {}
  #|}

///|
extern "js" fn js_open_browser_queue_db(
  env : BrowserIdbEnv,
  db_name : String,
  max_supported_format : Int32,
  on_external_close : () -> Unit,
) -> @js_async.Promise[JsOpenReply] =
  #|(env, dbName, maxSupported, onExternalClose) =>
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
  #|    let upgradeError = null;
  #|    const finish = (reply) => {
  #|      if (!settled) {
  #|        settled = true;
  #|        resolve(reply);
  #|      }
  #|    };
  #|    let req;
  #|    try {
  #|      req = env.indexedDB.open(dbName, 1);
  #|    } catch (e) {
  #|      finish({ ok: false, kind: "storage", reason: String(e) });
  #|      return;
  #|    }
  #|    req.onblocked = () => {
  #|      finish({
  #|        ok: false,
  #|        kind: "storage",
  #|        reason: "IndexedDB open blocked by another open connection",
  #|      });
  #|    };
  #|    req.onupgradeneeded = () => {
  #|      try {
  #|        const db = req.result;
  #|        const tx = req.transaction;
  #|        if (!db.objectStoreNames.contains("meta")) {
  #|          db.createObjectStore("meta");
  #|        }
  #|        if (!db.objectStoreNames.contains("queues")) {
  #|          db.createObjectStore("queues");
  #|        }
  #|        if (!db.objectStoreNames.contains("commits")) {
  #|          db.createObjectStore("commits");
  #|        }
  #|        if (!db.objectStoreNames.contains("blobs")) {
  #|          db.createObjectStore("blobs");
  #|        }
  #|        tx.objectStore("meta").put({ format: maxSupported }, "schema");
  #|      } catch (e) {
  #|        upgradeError = e;
  #|        try { req.transaction.abort(); } catch (_) {}
  #|      }
  #|    };
  #|    req.onerror = () => {
  #|      const err = upgradeError || req.error;
  #|      const name = err && err.name ? String(err.name) : "";
  #|      if (name === "VersionError") {
  #|        // Existing DB has a higher IndexedDB schema version than 1.
  #|        finish({
  #|          ok: false,
  #|          kind: "unsupported_schema",
  #|          found: 2,
  #|          maxSupported,
  #|        });
  #|        return;
  #|      }
  #|      finish({
  #|        ok: false,
  #|        kind: "storage",
  #|        reason: err ? String(err) : "IndexedDB open failed",
  #|      });
  #|    };
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      if (settled) {
  #|        try { db.close(); } catch (_) {}
  #|        return;
  #|      }
  #|      const requiredStores = ["meta", "queues", "commits", "blobs"];
  #|      for (const s of requiredStores) {
  #|        if (!db.objectStoreNames.contains(s)) {
  #|          try { db.close(); } catch (_) {}
  #|          finish({
  #|            ok: false,
  #|            kind: "storage",
  #|            reason: `Missing required IndexedDB object store '${s}'`,
  #|          });
  #|          return;
  #|        }
  #|      }
  #|      let tx;
  #|      try {
  #|        tx = db.transaction(["meta"], "readonly");
  #|      } catch (e) {
  #|        try { db.close(); } catch (_) {}
  #|        finish({ ok: false, kind: "storage", reason: String(e) });
  #|        return;
  #|      }
  #|      const metaReq = tx.objectStore("meta").get("schema");
  #|      metaReq.onerror = () => {
  #|        try { db.close(); } catch (_) {}
  #|        finish({
  #|          ok: false,
  #|          kind: "storage",
  #|          reason: metaReq.error ? String(metaReq.error) : "Failed to read schema meta",
  #|        });
  #|      };
  #|      metaReq.onsuccess = () => {
  #|        const meta = metaReq.result;
  #|        const found = meta && typeof meta.format === "number" ? (meta.format | 0) : 0;
  #|        if (found > maxSupported) {
  #|          try { db.close(); } catch (_) {}
  #|          finish({
  #|            ok: false,
  #|            kind: "unsupported_schema",
  #|            found,
  #|            maxSupported,
  #|          });
  #|          return;
  #|        }
  #|        if (found < 1) {
  #|          try { db.close(); } catch (_) {}
  #|          finish({
  #|            ok: false,
  #|            kind: "storage",
  #|            reason: "Corrupt or missing git journal IndexedDB schema metadata",
  #|          });
  #|          return;
  #|        }
  #|        db.onversionchange = () => {
  #|          try { onExternalClose(); } catch (_) {}
  #|          try { db.close(); } catch (_) {}
  #|        };
  #|        db.onclose = () => {
  #|          try { onExternalClose(); } catch (_) {}
  #|        };
  #|        finish({ ok: true, db });
  #|      };
  #|    };
  #|  })

///|
extern "js" fn js_idb_get(
  db : JsIdbDatabase,
  store_name : String,
  key : String,
) -> @js_async.Promise[JsKvReply] =
  #|(db, storeName, key) =>
  #|  new Promise((resolve) => {
  #|    try {
  #|      const tx = db.transaction([storeName], "readonly");
  #|      const req = tx.objectStore(storeName).get(key);
  #|      req.onerror = () => resolve({ ok: false, code: "idb_read" });
  #|      req.onsuccess = () => {
  #|        if (typeof req.result === "string") {
  #|          resolve({ ok: true, found: true, text: req.result });
  #|        } else if (req.result === undefined) {
  #|          resolve({ ok: true, found: false });
  #|        } else {
  #|          resolve({ ok: false, code: "idb_invalid_value" });
  #|        }
  #|      };
  #|      tx.onabort = () => resolve({ ok: false, code: "idb_abort" });
  #|    } catch (_) {
  #|      resolve({ ok: false, code: "idb_read" });
  #|    }
  #|  })

///|
extern "js" fn js_idb_put(
  db : JsIdbDatabase,
  store_name : String,
  key : String,
  value : String,
) -> @js_async.Promise[JsKvReply] =
  #|(db, storeName, key, value) =>
  #|  new Promise((resolve) => {
  #|    let settled = false;
  #|    const finish = (r) => {
  #|      if (!settled) {
  #|        settled = true;
  #|        resolve(r);
  #|      }
  #|    };
  #|    try {
  #|      const tx = db.transaction([storeName], "readwrite");
  #|      tx.oncomplete = () => finish({ ok: true });
  #|      tx.onerror = () => finish({ ok: false, code: "idb_write" });
  #|      tx.onabort = () => finish({ ok: false, code: "idb_abort" });
  #|      tx.objectStore(storeName).put(value, key);
  #|    } catch (_) {
  #|      finish({ ok: false, code: "idb_write" });
  #|    }
  #|  })

///|
/// Execute atomic single-transaction compare-and-swap on the `queues` object store.
extern "js" fn js_idb_cas_queue(
  db : JsIdbDatabase,
  key : String,
  has_expected : Bool,
  expected : String,
  next_raw : String,
) -> @js_async.Promise[JsKvReply] =
  #|(db, key, hasExpected, expected, nextRaw) =>
  #|  new Promise((resolve) => {
  #|    let settled = false;
  #|    let committed = false;
  #|    const finish = (r) => {
  #|      if (!settled) {
  #|        settled = true;
  #|        resolve(r);
  #|      }
  #|    };
  #|    try {
  #|      const tx = db.transaction(["queues"], "readwrite");
  #|      const store = tx.objectStore("queues");
  #|      tx.oncomplete = () => finish({ ok: true, committed });
  #|      tx.onerror = () => finish({ ok: false, code: "idb_cas" });
  #|      tx.onabort = () => finish({ ok: false, code: "idb_abort" });
  #|      const getReq = store.get(key);
  #|      getReq.onerror = () => {
  #|        try { tx.abort(); } catch (_) {}
  #|      };
  #|      getReq.onsuccess = () => {
  #|        const cur = getReq.result;
  #|        const matches = hasExpected
  #|          ? typeof cur === "string" && cur === expected
  #|          : cur === undefined;
  #|        if (!matches) {
  #|          committed = false;
  #|          return;
  #|        }
  #|        committed = true;
  #|        store.put(nextRaw, key);
  #|      };
  #|    } catch (_) {
  #|      finish({ ok: false, code: "idb_cas" });
  #|    }
  #|  })

///|
/// Web Platform IndexedDB implementation of `BrowserQueueDb` (`meta`, `queues`, `commits`, `blobs`).
/// Performs single-transaction atomic CAS on `queues` with zero lockfiles and zero Node.js imports.
pub struct IndexedDbQueueDb {
  priv db : JsIdbDatabase
  priv database : @browser_core.BrowserDbName
  priv closed : Ref[Bool]
}

///|
/// Open or initialize an `IndexedDbQueueDb` for `database` in `env`.
pub async fn IndexedDbQueueDb::open(
  database~ : @browser_core.BrowserDbName,
  env~ : BrowserIdbEnv = BrowserIdbEnv::global(),
) -> IndexedDbQueueDb {
  let closed : Ref[Bool] = Ref(false)
  let reply = @js_async.Promise::wait(
    js_open_browser_queue_db(
      env,
      database.as_string(),
      @browser_core.browser_schema_format_version,
      () => closed.val = true,
    ),
  )
  if !reply.ok() {
    match reply.kind() {
      "unavailable" =>
        raise @browser_core.BrowserStoreError::Unavailable(reply.reason())
      "unsupported_schema" =>
        raise @browser_core.BrowserStoreError::UnsupportedSchemaVersion(
          found=reply.found_schema(),
          max_supported=reply.max_supported(),
        )
      _ => raise @browser_core.BrowserStoreError::StorageError(reply.reason())
    }
  }
  { db: reply.db(), database, closed, }
}

///|
/// Return the validated database name.
pub fn IndexedDbQueueDb::database(
  self : IndexedDbQueueDb,
) -> @browser_core.BrowserDbName {
  self.database
}

///|
fn IndexedDbQueueDb::ensure_open(
  self : IndexedDbQueueDb,
) -> Unit raise @journal.GitError {
  if self.closed.val {
    raise @journal.GitError::CommandFailed("idb_closed", 1)
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn get_queue(
  self,
  local_ref,
) {
  self.ensure_open()
  let reply = @js_async.Promise::wait(js_idb_get(self.db, "queues", local_ref))
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
  if reply.found() {
    Some(reply.text())
  } else {
    None
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn cas_queue_raw(
  self,
  local_ref,
  expected_raw~,
  next_raw~,
) {
  self.ensure_open()
  let (has_expected, expected) = match expected_raw {
    Some(raw) => (true, raw)
    None => (false, "")
  }
  let reply = @js_async.Promise::wait(
    js_idb_cas_queue(self.db, local_ref, has_expected, expected, next_raw),
  )
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
  reply.committed()
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn get_commit(
  self,
  oid,
) {
  self.ensure_open()
  let reply = @js_async.Promise::wait(js_idb_get(self.db, "commits", oid))
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
  if reply.found() {
    Some(reply.text())
  } else {
    None
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn put_commit(
  self,
  oid,
  payload,
) {
  self.ensure_open()
  let reply = @js_async.Promise::wait(
    js_idb_put(self.db, "commits", oid, payload),
  )
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn get_blob(
  self,
  oid,
) {
  self.ensure_open()
  let reply = @js_async.Promise::wait(js_idb_get(self.db, "blobs", oid))
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
  if reply.found() {
    Some(reply.text())
  } else {
    None
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn put_blob(
  self,
  oid,
  content,
) {
  self.ensure_open()
  let reply = @js_async.Promise::wait(
    js_idb_put(self.db, "blobs", oid, content),
  )
  guard reply.ok() else {
    raise @journal.GitError::CommandFailed(reply.code(), 1)
  }
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn is_closed(
  self,
) {
  self.closed.val
}

///|
pub impl @browser_core.BrowserQueueDb for IndexedDbQueueDb with fn close(self) {
  if !self.closed.val {
    self.closed.val = true
    js_close_idb(self.db)
  }
}
