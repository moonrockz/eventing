///|
#external
priv type JsFakeReply

///|
extern "js" fn JsFakeReply::ok(self : JsFakeReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsFakeReply::error_msg(self : JsFakeReply) -> String =
  #|(r) => r.error || ""

///|
extern "js" fn JsFakeReply::env(
  self : JsFakeReply,
) -> @indexeddb.IdbEnvironment =
  #|(r) => r.env

///|
extern "js" fn js_create_fake_idb_env() -> @js_async.Promise[JsFakeReply] =
  #|async () => {
  #|  try {
  #|    const dir = typeof process !== "undefined" && process.env ? process.env.EVENTING_FAKE_IDB : "";
  #|    if (!dir) {
  #|      return {
  #|        ok: false,
  #|        error: "EVENTING_FAKE_IDB environment variable is not set; point it to a pinned fake-indexeddb package directory (e.g. ~/.cache/eventing/fake-indexeddb/6.2.9/node_modules/fake-indexeddb)",
  #|      };
  #|    }
  #|    const path = await import("node:path");
  #|    const url = await import("node:url");
  #|    const entry = url.pathToFileURL(path.join(dir, "build/esm/index.js")).href;
  #|    const mod = await import(entry);
  #|    const factory = new mod.IDBFactory();
  #|    return { ok: true, env: { indexedDB: factory, IDBKeyRange: mod.IDBKeyRange } };
  #|  } catch (e) {
  #|    return { ok: false, error: "failed to load fake-indexeddb: " + String(e) };
  #|  }
  #|}

///|
/// Creates a fresh isolated `fake-indexeddb` `IdbEnvironment` loaded from `EVENTING_FAKE_IDB`.
/// Fails loudly with a diagnostic error when `EVENTING_FAKE_IDB` is unset.
pub async fn fresh_fake_idb_env() -> @indexeddb.IdbEnvironment {
  let reply = js_create_fake_idb_env().wait() catch {
    err => fail("fake-indexeddb loader rejected: \{@debug.to_string(err)}")
  }
  if !reply.ok() {
    fail(reply.error_msg())
  }
  reply.env()
}

///|
extern "js" fn js_set_schema_format_version(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
  format_version : Int32,
) -> @js_async.Promise[JsFakeReply] =
  #|(env, dbName, formatVersion) =>
  #|  new Promise((resolve) => {
  #|    const req = env.indexedDB.open(dbName);
  #|    req.onerror = () => resolve({ ok: false, error: String(req.error) });
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      const tx = db.transaction(["eventing_meta"], "readwrite");
  #|      tx.objectStore("eventing_meta").put({ schema_format_version: formatVersion }, "schema");
  #|      tx.oncomplete = () => {
  #|        db.close();
  #|        resolve({ ok: true });
  #|      };
  #|      tx.onabort = () => {
  #|        db.close();
  #|        resolve({ ok: false, error: String(tx.error) });
  #|      };
  #|    };
  #|  })

///|
/// Overwrites `eventing_meta["schema"].schema_format_version` in `db_name` for testing
/// forward-compatibility `UnsupportedSchemaVersion` guards.
pub async fn set_schema_format_version(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
  format_version : Int32,
) -> Unit {
  let reply = js_set_schema_format_version(env, db_name, format_version).wait() catch {
    err => fail("set_schema_format_version rejected: \{@debug.to_string(err)}")
  }
  if !reply.ok() {
    fail(reply.error_msg())
  }
}

///|
extern "js" fn js_set_malformed_schema_meta(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> @js_async.Promise[JsFakeReply] =
  #|(env, dbName) =>
  #|  new Promise((resolve) => {
  #|    const req = env.indexedDB.open(dbName);
  #|    req.onerror = () => resolve({ ok: false, error: String(req.error) });
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      const tx = db.transaction(["eventing_meta"], "readwrite");
  #|      tx.objectStore("eventing_meta").put({ schema_format_version: "2" }, "schema");
  #|      tx.oncomplete = () => {
  #|        db.close();
  #|        resolve({ ok: true });
  #|      };
  #|      tx.onabort = () => {
  #|        db.close();
  #|        resolve({ ok: false, error: String(tx.error) });
  #|      };
  #|    };
  #|  })

///|
/// Overwrites `eventing_meta["schema"]` with a malformed non-numeric `schema_format_version`
/// to verify upgrade fails closed without modifying existing stores.
pub async fn set_malformed_schema_meta(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> Unit {
  let reply = js_set_malformed_schema_meta(env, db_name).wait() catch {
    err => fail("set_malformed_schema_meta rejected: \{@debug.to_string(err)}")
  }
  if !reply.ok() {
    fail(reply.error_msg())
  }
}

///|
extern "js" fn js_seed_foreign_db(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
  version : Int32,
) -> @js_async.Promise[JsFakeReply] =
  #|(env, dbName, version) =>
  #|  new Promise((resolve) => {
  #|    const req = env.indexedDB.open(dbName, version);
  #|    req.onupgradeneeded = () => {
  #|      req.result.createObjectStore("unrelated_app_data");
  #|    };
  #|    req.onerror = () => resolve({ ok: false, error: String(req.error) });
  #|    req.onsuccess = () => {
  #|      req.result.close();
  #|      resolve({ ok: true });
  #|    };
  #|  })

///|
/// Creates a non-eventing IndexedDB database with an unrelated object store for testing
/// `MissingEventingStores`.
pub async fn seed_foreign_db(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
  version~ : Int32 = 1,
) -> Unit {
  let reply = js_seed_foreign_db(env, db_name, version).wait() catch {
    err => fail("seed_foreign_db rejected: \{@debug.to_string(err)}")
  }
  if !reply.ok() {
    fail(reply.error_msg())
  }
}

///|
extern "js" fn js_object_store_names(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> @js_async.Promise[FixedArray[String]] =
  #|(env, dbName) =>
  #|  new Promise((resolve, reject) => {
  #|    const req = env.indexedDB.open(dbName);
  #|    req.onerror = () => reject(req.error);
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      const names = Array.from(db.objectStoreNames);
  #|      db.close();
  #|      resolve(names);
  #|    };
  #|  })

///|
/// Returns the list of object store names currently present in `db_name`.
pub async fn list_object_store_names(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> ReadOnlyArray[String] {
  let names = js_object_store_names(env, db_name).wait() catch {
    err => fail("list_object_store_names rejected: \{@debug.to_string(err)}")
  }
  let out : Array[String] = []
  for n in names {
    out.push(n)
  }
  ReadOnlyArray::from_array(out)
}

///|
/// Opaque raw IndexedDB connection held open without closing on `versionchange` to test `Blocked`.
#external
pub type RawBlockingHandle

///|
extern "js" fn js_open_blocking_handle(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> @js_async.Promise[RawBlockingHandle] =
  #|(env, dbName) =>
  #|  new Promise((resolve, reject) => {
  #|    const req = env.indexedDB.open(dbName);
  #|    req.onerror = () => reject(req.error);
  #|    req.onsuccess = () => {
  #|      const db = req.result;
  #|      // Intentionally ignore versionchange so a higher-version open triggers onblocked.
  #|      db.onversionchange = () => {};
  #|      resolve(db);
  #|    };
  #|  })

///|
extern "js" fn js_close_blocking_handle(handle : RawBlockingHandle) -> Unit =
  #|(db) => {
  #|  try { db.close(); } catch (_) {}
  #|}

///|
/// Opens a raw connection to `db_name` that ignores `versionchange` so higher-version opens block.
pub async fn open_blocking_handle(
  env : @indexeddb.IdbEnvironment,
  db_name : String,
) -> RawBlockingHandle {
  js_open_blocking_handle(env, db_name).wait() catch {
    err => fail("open_blocking_handle rejected: \{@debug.to_string(err)}")
  }
}

///|
/// Closes a previously opened `RawBlockingHandle`.
pub fn close_blocking_handle(handle : RawBlockingHandle) -> Unit {
  js_close_blocking_handle(handle)
}

///|
extern "js" fn js_post_raw_broadcast(
  channel_name : String,
  payload : String,
) -> Unit =
  #|(name, payload) => {
  #|  const ch = new globalThis.BroadcastChannel(name);
  #|  if (typeof ch.unref === "function") ch.unref();
  #|  ch.postMessage(payload);
  #|  ch.close();
  #|}

///|
/// Posts an arbitrary untrusted string message onto `BroadcastChannel(channel_name)`.
pub fn post_raw_broadcast(channel_name : String, payload : String) -> Unit {
  js_post_raw_broadcast(channel_name, payload)
}

///|
extern "js" fn js_sleep_ms(ms : Int32) -> @js_async.Promise[Unit] =
  #|(ms) => new Promise((resolve) => setTimeout(resolve, ms))

///|
/// Yields briefly to the JS event loop so `BroadcastChannel` messages settle.
pub async fn yield_ms(ms : Int32) -> Unit {
  js_sleep_ms(ms).wait() catch {
    _ => ()
  }
}
