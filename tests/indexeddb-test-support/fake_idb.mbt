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
