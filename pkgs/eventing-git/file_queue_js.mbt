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
  #|  let handle = null;
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    handle = await fs.open(lockPath, "wx");
  #|    const payload = JSON.stringify({
  #|      pid: typeof process !== "undefined" ? process.pid : 0,
  #|      acquired_at_ms: Date.now(),
  #|      token,
  #|    });
  #|    await handle.writeFile(payload, "utf8");
  #|    await handle.close();
  #|    handle = null;
  #|    return { ok: true };
  #|  } catch (e) {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|    if (e && e.code === "EEXIST") return { ok: false, exists: true };
  #|    return { ok: false };
  #|  }
  #|}

///|
/// Ownership-aware stale-lock takeover for Node.js (`js`): reclaims an existing lockfile
/// atomically via a `.reclaim` guard + temp rename when its owning PID is demonstrably dead
/// (`ESRCH`), its metadata is empty/corrupt, or its lease timestamp exceeds `stale_ttl_ms`.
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
  #|  const isPidDead = (pid) => {
  #|    if (typeof pid !== "number" || !Number.isInteger(pid) || pid <= 0) return false;
  #|    if (typeof process === "undefined" || pid === process.pid) return false;
  #|    try {
  #|      process.kill(pid, 0);
  #|      return false;
  #|    } catch (err) {
  #|      return !!(err && err.code === "ESRCH");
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
  #|        // Empty lockfile: either mid-write or left by a crashed/foreign writer; reclaim after brief grace or immediately if older than 100ms
  #|        return mtimeAge >= 100 ? "stale" : "live";
  #|      }
  #|      let parsed = null;
  #|      try {
  #|        parsed = JSON.parse(raw);
  #|      } catch (_) {
  #|        return mtimeAge >= 100 ? "stale" : "live";
  #|      }
  #|      if (!parsed || typeof parsed !== "object") return "stale";
  #|      if (isPidDead(parsed.pid)) return "stale";
  #|      if (typeof parsed.acquired_at_ms === "number" && Date.now() - parsed.acquired_at_ms >= staleTtlMs) {
  #|        return "stale";
  #|      }
  #|      if (mtimeAge >= staleTtlMs) return "stale";
  #|      return "live";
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
/// a delayed writer whose stale lease was taken over from deleting the new owner's lockfile.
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
async fn[T] queue_fs_with_lock(lock_path : String, body : async () -> T) -> T {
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
  body()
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
