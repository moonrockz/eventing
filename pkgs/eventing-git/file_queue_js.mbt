///|
let queue_lock_protocol : String = "js-pid-lockfile"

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
extern "js" fn JsQueueFsReply::reclaimed(self : JsQueueFsReply) -> Bool =
  #|(r) => !!r.reclaimed

///|
extern "js" fn JsQueueFsReply::contention(self : JsQueueFsReply) -> Bool =
  #|(r) => !!r.contention

///|
extern "js" fn JsQueueFsReply::text(self : JsQueueFsReply) -> String =
  #|(r) => r.text || ""

///|
let js_lock_seq : Ref[Int64] = Ref(0L)

///|
extern "js" fn node_new_lock_token(seq : String) -> String =
  #|(seq) => `${typeof process !== "undefined" ? process.pid : 0}-${Date.now()}-${seq}-${Math.random().toString(36).slice(2, 10)}`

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
extern "js" fn node_queue_create_exclusive(
  path : String,
  content : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (path, content) => {
  #|  const initPath = `${path}.init.${typeof process !== "undefined" ? process.pid : 0}-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
  #|  let fs = null;
  #|  let handle = null;
  #|  let initCreated = false;
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    handle = await fs.open(initPath, "wx");
  #|    initCreated = true;
  #|    await handle.writeFile(content, "utf8");
  #|    await handle.sync();
  #|    await handle.close();
  #|    handle = null;
  #|    try {
  #|      await fs.link(initPath, path);
  #|      return { ok: true };
  #|    } catch (linkErr) {
  #|      if (linkErr && linkErr.code === "EEXIST") return { ok: false, exists: true };
  #|      if (linkErr && (linkErr.code === "EXDEV" || linkErr.code === "EPERM" || linkErr.code === "ENOSYS")) {
  #|        handle = await fs.open(path, "wx");
  #|        await handle.writeFile(content, "utf8");
  #|        await handle.sync();
  #|        await handle.close();
  #|        handle = null;
  #|        return { ok: true };
  #|      }
  #|      throw linkErr;
  #|    }
  #|  } catch (e) {
  #|    if (e && e.code === "EEXIST") return { ok: false, exists: true };
  #|    return { ok: false };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|    if (initCreated && fs) { try { await fs.unlink(initPath); } catch (_) {} }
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
  token : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (lockPath, token) => {
  #|  const initPath = `${lockPath}.init.${token}`;
  #|  let fs = null;
  #|  let handle = null;
  #|  let initCreated = false;
  #|  const payload = JSON.stringify({
  #|    pid: typeof process !== "undefined" ? process.pid : 0,
  #|    acquired_at_ms: Date.now(),
  #|    token,
  #|  });
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    handle = await fs.open(initPath, "wx");
  #|    initCreated = true;
  #|    await handle.writeFile(payload, "utf8");
  #|    await handle.close();
  #|    handle = null;
  #|    try {
  #|      await fs.link(initPath, lockPath);
  #|      return { ok: true };
  #|    } catch (linkErr) {
  #|      if (linkErr && linkErr.code === "EEXIST") return { ok: false, exists: true };
  #|      if (linkErr && (linkErr.code === "EXDEV" || linkErr.code === "EPERM" || linkErr.code === "ENOSYS")) {
  #|        handle = await fs.open(lockPath, "wx");
  #|        await handle.writeFile(payload, "utf8");
  #|        await handle.close();
  #|        handle = null;
  #|        return { ok: true };
  #|      }
  #|      throw linkErr;
  #|    }
  #|  } catch (e) {
  #|    if (e && e.code === "EEXIST") return { ok: false, exists: true };
  #|    return { ok: false };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|    if (initCreated && fs) { try { await fs.unlink(initPath); } catch (_) {} }
  #|  }
  #|}

///|
/// Ownership-aware stale-lock takeover for Node.js (`js`): reclaims an existing lockfile
/// atomically via a `.reclaim` guard + temp rename ONLY when its owning PID is demonstrably
/// dead (`ESRCH`) or its metadata is empty/corrupt after a brief grace window.
/// A demonstrably live local process is NEVER displaced solely because of elapsed age.
extern "js" fn node_queue_try_takeover_stale_lock(
  lock_path : String,
  token : String,
  stale_ttl_ms : Int32,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (lockPath, token, staleTtlMs) => {
  #|  const reclaimPath = `${lockPath}.reclaim`;
  #|  const takeoverPath = `${lockPath}.takeover.${token}`;
  #|  let fs = null;
  #|  let reclaimHandle = null;
  #|  let holdsReclaim = false;
  #|  let takeoverCreated = false;
  #|  let takeoverRenamed = false;
  #|  const checkPidLiveness = (pid) => {
  #|    if (typeof pid !== "number" || !Number.isInteger(pid) || pid <= 0) return "unknown";
  #|    if (typeof process === "undefined") return "unknown";
  #|    if (pid === process.pid) return "alive";
  #|    try {
  #|      process.kill(pid, 0);
  #|      return "alive";
  #|    } catch (err) {
  #|      if (err && err.code === "ESRCH") return "dead";
  #|      if (err && err.code === "EPERM") return "alive";
  #|      return "unknown";
  #|    }
  #|  };
  #|  const isLeaseStale = async (p) => {
  #|    try {
  #|      const st = await fs.stat(p);
  #|      const mtimeAge = Date.now() - st.mtimeMs;
  #|      let raw = "";
  #|      try {
  #|        raw = await fs.readFile(p, "utf8");
  #|      } catch (re) {
  #|        if (re && re.code === "ENOENT") return "missing";
  #|        return "live";
  #|      }
  #|      if (raw.trim() === "") {
  #|        return mtimeAge >= 250 ? "stale" : "live";
  #|      }
  #|      let parsed = null;
  #|      try {
  #|        parsed = JSON.parse(raw);
  #|      } catch (_) {
  #|        return mtimeAge >= 250 ? "stale" : "live";
  #|      }
  #|      if (!parsed || typeof parsed !== "object") {
  #|        return mtimeAge >= 250 ? "stale" : "live";
  #|      }
  #|      const liveness = checkPidLiveness(parsed.pid);
  #|      if (liveness === "dead") return "stale";
  #|      if (liveness === "alive") return "live";
  #|      if (typeof parsed.acquired_at_ms === "number" && Date.now() - parsed.acquired_at_ms >= staleTtlMs) {
  #|        return "stale";
  #|      }
  #|      return mtimeAge >= staleTtlMs ? "stale" : "live";
  #|    } catch (e) {
  #|      if (e && e.code === "ENOENT") return "missing";
  #|      return "live";
  #|    }
  #|  };
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    const preCheck = await isLeaseStale(lockPath);
  #|    if (preCheck !== "stale") {
  #|      return { ok: true, reclaimed: false };
  #|    }
  #|    try {
  #|      reclaimHandle = await fs.open(reclaimPath, "wx");
  #|      holdsReclaim = true;
  #|      await reclaimHandle.writeFile(
  #|        JSON.stringify({
  #|          pid: typeof process !== "undefined" ? process.pid : 0,
  #|          acquired_at_ms: Date.now(),
  #|          token,
  #|        }),
  #|        "utf8",
  #|      );
  #|      await reclaimHandle.close();
  #|      reclaimHandle = null;
  #|    } catch (e) {
  #|      if (e && e.code === "EEXIST") {
  #|        const guardState = await isLeaseStale(reclaimPath);
  #|        if (guardState === "stale") {
  #|          try { await fs.unlink(reclaimPath); } catch (_) {}
  #|        }
  #|        return { ok: true, reclaimed: false };
  #|      }
  #|      return { ok: false };
  #|    }
  #|    const lockState = await isLeaseStale(lockPath);
  #|    if (lockState !== "stale") {
  #|      return { ok: true, reclaimed: false };
  #|    }
  #|    const tmpHandle = await fs.open(takeoverPath, "w");
  #|    takeoverCreated = true;
  #|    try {
  #|      await tmpHandle.writeFile(
  #|        JSON.stringify({
  #|          pid: typeof process !== "undefined" ? process.pid : 0,
  #|          acquired_at_ms: Date.now(),
  #|          token,
  #|        }),
  #|        "utf8",
  #|      );
  #|    } finally {
  #|      await tmpHandle.close();
  #|    }
  #|    await fs.rename(takeoverPath, lockPath);
  #|    takeoverRenamed = true;
  #|    return { ok: true, reclaimed: true };
  #|  } catch (_) {
  #|    return { ok: false };
  #|  } finally {
  #|    if (reclaimHandle) { try { await reclaimHandle.close(); } catch (_) {} }
  #|    if (takeoverCreated && !takeoverRenamed && fs) {
  #|      try { await fs.unlink(takeoverPath); } catch (_) {}
  #|    }
  #|    if (holdsReclaim && fs) {
  #|      try { await fs.unlink(reclaimPath); } catch (_) {}
  #|    }
  #|  }
  #|}

///|
extern "js" fn node_queue_sleep(ms : Int32) -> @js_async.Promise[Unit] =
  #|(ms) => new Promise((resolve) => setTimeout(resolve, ms))

///|
/// Synchronously release `lock_path` ONLY if it still carries `expected_token`, preventing
/// any displaced writer from deleting a newer owner's lockfile.
extern "js" fn node_queue_release_owned_lock_sync(
  lock_path : String,
  expected_token : String,
) -> Unit =
  #|(lockPath, expectedToken) => {
  #|  try {
  #|    const fsSync = globalThis.__moonrockz_eventing_git_fs;
  #|    if (fsSync && typeof fsSync.readFileSync === "function") {
  #|      let raw = "";
  #|      try {
  #|        raw = fsSync.readFileSync(lockPath, "utf8");
  #|      } catch (_) {
  #|        return;
  #|      }
  #|      try {
  #|        const parsed = JSON.parse(raw);
  #|        if (!parsed || parsed.token !== expectedToken) return;
  #|      } catch (_) {
  #|        return;
  #|      }
  #|      fsSync.rmSync(lockPath, { force: true });
  #|    }
  #|  } catch (_) {}
  #|}

///|
extern "js" fn node_queue_write_atomic_fenced(
  lock_path : String,
  expected_token : String,
  tmp_path : String,
  dest_path : String,
  content : String,
) -> @js_async.Promise[JsQueueFsReply] =
  #|async (lockPath, expectedToken, tmpPath, destPath, content) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const fsSync = globalThis.__moonrockz_eventing_git_fs || (await import("node:fs"));
  #|    const handle = await fs.open(tmpPath, "w");
  #|    try {
  #|      await handle.writeFile(content, "utf8");
  #|      await handle.sync();
  #|    } finally {
  #|      await handle.close();
  #|    }
  #|    let raw = "";
  #|    try {
  #|      raw = fsSync.readFileSync(lockPath, "utf8");
  #|    } catch (_) {
  #|      try { fsSync.rmSync(tmpPath, { force: true }); } catch (_) {}
  #|      return { ok: false, contention: true };
  #|    }
  #|    let parsed = null;
  #|    try {
  #|      parsed = JSON.parse(raw);
  #|    } catch (_) {
  #|      try { fsSync.rmSync(tmpPath, { force: true }); } catch (_) {}
  #|      return { ok: false, contention: true };
  #|    }
  #|    if (!parsed || parsed.token !== expectedToken) {
  #|      try { fsSync.rmSync(tmpPath, { force: true }); } catch (_) {}
  #|      return { ok: false, contention: true };
  #|    }
  #|    fsSync.renameSync(tmpPath, destPath);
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
async fn queue_fs_create_exclusive(path : String, content : String) -> Bool {
  let reply = @js_async.Promise::wait(
    node_queue_create_exclusive(path, content),
  )
  if reply.ok() {
    true
  } else if reply.exists() {
    false
  } else {
    raise GitError::CommandFailed("queue_marker", 1)
  }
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
async fn[T] queue_fs_with_lock(
  lock_path : String,
  body : async (async (String, String, String) -> Unit) -> T,
) -> T {
  js_lock_seq.val += 1L
  let token = node_new_lock_token(js_lock_seq.val.to_string())
  let mut acquired = false
  for attempt in 0..<50 {
    let reply = @js_async.Promise::wait(node_queue_try_lock(lock_path, token))
    if reply.ok() {
      acquired = true
      break
    }
    if !reply.exists() {
      raise GitError::CommandFailed("queue_lock", 1)
    }
    let takeover = @js_async.Promise::wait(
      node_queue_try_takeover_stale_lock(lock_path, token, 30_000),
    )
    if !takeover.ok() {
      raise GitError::CommandFailed("queue_lock", 1)
    }
    if takeover.reclaimed() {
      acquired = true
      break
    }
    if attempt == 49 {
      raise GitError::LocalContention
    }
    @js_async.Promise::wait(node_queue_sleep(10))
  }
  guard acquired else { raise GitError::LocalContention }
  defer node_queue_release_owned_lock_sync(lock_path, token)
  let write_fenced = async fn(
    tmp_path : String,
    dest_path : String,
    content : String,
  ) {
    let reply = @js_async.Promise::wait(
      node_queue_write_atomic_fenced(
        lock_path, token, tmp_path, dest_path, content,
      ),
    )
    if reply.ok() {
      ()
    } else if reply.contention() {
      raise GitError::LocalContention
    } else {
      raise GitError::CommandFailed("queue_write", 1)
    }
  }
  body(write_fenced)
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
