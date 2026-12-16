///|
#external
priv type JsQueueFsReply

///|
extern "js" fn JsQueueFsReply::ok(self : JsQueueFsReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsQueueFsReply::not_found(self : JsQueueFsReply) -> Bool =
  #|(r) => !!r.notFound

///|
extern "js" fn JsQueueFsReply::exists(self : JsQueueFsReply) -> Bool =
  #|(r) => !!r.exists

///|
extern "js" fn JsQueueFsReply::text(self : JsQueueFsReply) -> String =
  #|(r) => r.text || ""

///|
extern "js" fn node_queue_mkdir_all(
  dir : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (dir) => {
  #|  try {
  #|    const fsSync = await import("node:fs");
  #|    globalThis.__moonrockz_eventing_git_fs = fsSync;
  #|    const fs = await import("node:fs/promises");
  #|    await fs.mkdir(dir, { recursive: true });
  #|    return { ok: true };
  #|  } catch (_) {
  #|    return { ok: false };
  #|  }
  #|}

///|
extern "js" fn node_queue_read(
  path : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (path) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const text = await fs.readFile(path, "utf8");
  #|    return { ok: true, text };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: false, notFound: true };
  #|    return { ok: false };
  #|  }
  #|}

///|
extern "js" fn node_queue_try_lock(
  lock_path : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (lockPath) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const handle = await fs.open(lockPath, "wx");
  #|    await handle.close();
  #|    return { ok: true };
  #|  } catch (e) {
  #|    if (e && e.code === "EEXIST") return { ok: false, exists: true };
  #|    return { ok: false };
  #|  }
  #|}

///|
extern "js" fn node_queue_sleep(ms : Int32) -> @js_async.Promise[Unit] =
  #|(ms) => new Promise((resolve) => setTimeout(resolve, ms))

///|
extern "js" fn node_queue_remove_sync(path : String) -> Unit =
  #|(path) => {
  #|  try {
  #|    const fsSync = globalThis.__moonrockz_eventing_git_fs;
  #|    if (fsSync && typeof fsSync.rmSync === "function") {
  #|      fsSync.rmSync(path, { force: true });
  #|    } else {
  #|      import("node:fs/promises").then((fs) => fs.rm(path, { force: true })).catch(() => {});
  #|    }
  #|  } catch (_) {}
  #|}

///|
extern "js" fn node_queue_write_atomic(
  tmp_path : String,
  dest_path : String,
  content : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (tmpPath, destPath, content) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const handle = await fs.open(tmpPath, "w");
  #|    try {
  #|      await handle.writeFile(content, "utf8");
  #|      await handle.sync();
  #|    } finally {
  #|      await handle.close();
  #|    }
  #|    await fs.rename(tmpPath, destPath);
  #|    return { ok: true };
  #|  } catch (_) {
  #|    try {
  #|      const fs = await import("node:fs/promises");
  #|      await fs.rm(tmpPath, { force: true });
  #|    } catch (_) {}
  #|    return { ok: false };
  #|  }
  #|}

///|
async fn queue_fs_mkdir_all(dir : String) -> Unit {
  let reply = @js_async.Promise::wait(node_queue_mkdir_all(dir))
  guard reply.ok() else { raise GitError::CommandFailed("queue_mkdir", 1) }
}

///|
async fn queue_fs_read(path : String) -> String? {
  let reply = @js_async.Promise::wait(node_queue_read(path))
  if reply.ok() {
    Some(reply.text())
  } else if reply.not_found() {
    None
  } else {
    raise GitError::CommandFailed("queue_read", 1)
  }
}

///|
async fn queue_fs_acquire_lock(lock_path : String) -> Unit {
  for attempt in 0..<50 {
    let reply = @js_async.Promise::wait(node_queue_try_lock(lock_path))
    if reply.ok() {
      return
    }
    if !reply.exists() {
      raise GitError::CommandFailed("queue_lock", 1)
    }
    if attempt == 49 {
      raise GitError::LocalContention
    }
    @js_async.Promise::wait(node_queue_sleep(10))
  }
}

///|
#warnings("-unused_async")
async fn queue_fs_release_lock(lock_path : String) -> Unit nocancel {
  node_queue_remove_sync(lock_path)
}

///|
async fn queue_fs_write_atomic(
  tmp_path : String,
  dest_path : String,
  content : String,
) -> Unit {
  let reply = @js_async.Promise::wait(
    node_queue_write_atomic(tmp_path, dest_path, content),
  )
  guard reply.ok() else { raise GitError::CommandFailed("queue_write", 1) }
}
