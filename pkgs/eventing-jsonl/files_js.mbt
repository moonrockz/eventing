///|
/// Opaque data-only reply object returned by Node.js filesystem promises so no JS exception
/// leaks uncaught into MoonBit.
#external
priv type JsFsReply

///|
extern "js" fn JsFsReply::ok(self : JsFsReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsFsReply::not_found(self : JsFsReply) -> Bool =
  #|(r) => !!r.notFound

///|
extern "js" fn JsFsReply::already_exists(self : JsFsReply) -> Bool =
  #|(r) => !!r.alreadyExists

///|
extern "js" fn JsFsReply::error_msg(self : JsFsReply) -> String =
  #|(r) => r.error || ""

///|
extern "js" fn JsFsReply::size_double(self : JsFsReply) -> Double =
  #|(r) => r.size || 0

///|
extern "js" fn JsFsReply::bytes(self : JsFsReply) -> Bytes =
  #|(r) => r.bytes || new Uint8Array(0)

///|
extern "js" fn JsFsReply::names(self : JsFsReply) -> FixedArray[String] =
  #|(r) => r.names || []

///|
extern "js" fn JsFsReply::reclaimed(self : JsFsReply) -> Bool =
  #|(r) => !!r.reclaimed

///|
fn sync_code(sync : @core.SyncPolicy) -> Int32 {
  match sync {
    @core.SyncPolicy::NoSync => 0
    @core.SyncPolicy::Data => 1
    @core.SyncPolicy::Full => 2
  }
}

///|
extern "js" fn node_mkdir_all(dir : String) -> @js_async.Promise[JsFsReply] =
  #|async (dir) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    await fs.mkdir(dir, { recursive: true });
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn node_file_size(path : String) -> @js_async.Promise[JsFsReply] =
  #|async (path) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const st = await fs.stat(path);
  #|    return { ok: true, size: st.size };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: false, notFound: true };
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn node_read_range(
  path : String,
  offset : Double,
  length : Int32,
  has_length : Bool,
) -> @js_async.Promise[JsFsReply] =
  #|async (path, offset, length, hasLength) => {
  #|  let handle = null;
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    handle = await fs.open(path, "r");
  #|    const st = await handle.stat();
  #|    const total = st.size;
  #|    if (offset > total) {
  #|      return { ok: false, error: `offset ${offset} out of bounds for file size ${total}` };
  #|    }
  #|    const rem = total - offset;
  #|    const toRead = hasLength ? Math.min(length, rem) : rem;
  #|    const out = new Uint8Array(toRead);
  #|    let pos = 0;
  #|    while (pos < toRead) {
  #|      const want = Math.min(65536, toRead - pos);
  #|      const res = await handle.read(out, pos, want, offset + pos);
  #|      if (res.bytesRead <= 0) break;
  #|      pos += res.bytesRead;
  #|    }
  #|    return { ok: true, bytes: pos === toRead ? out : out.subarray(0, pos) };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: false, notFound: true };
  #|    return { ok: false, error: String(e) };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|  }
  #|}

///|
extern "js" fn node_append_bytes(
  path : String,
  data : Bytes,
  sync_mode : Int32,
) -> @js_async.Promise[JsFsReply] =
  #|async (path, data, syncMode) => {
  #|  let handle = null;
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    handle = await fs.open(path, "a");
  #|    let written = 0;
  #|    while (written < data.length) {
  #|      const res = await handle.write(data, written, data.length - written);
  #|      written += res.bytesWritten;
  #|    }
  #|    if (syncMode === 1) await handle.datasync();
  #|    else if (syncMode === 2) await handle.sync();
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|  }
  #|}

///|
extern "js" fn node_repair_prefix(
  path : String,
  tmp_path : String,
  valid_length : Double,
  sync_mode : Int32,
) -> @js_async.Promise[JsFsReply] =
  #|async (path, tmpPath, validLength, syncMode) => {
  #|  let fs = null;
  #|  let src = null;
  #|  let dst = null;
  #|  let renamed = false;
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    src = await fs.open(path, "r");
  #|    const st = await src.stat();
  #|    if (validLength > st.size) {
  #|      return { ok: false, error: `valid_length ${validLength} out of bounds for file size ${st.size}` };
  #|    }
  #|    dst = await fs.open(tmpPath, "w");
  #|    const buf = new Uint8Array(65536);
  #|    let pos = 0;
  #|    while (pos < validLength) {
  #|      const want = Math.min(65536, validLength - pos);
  #|      const res = await src.read(buf, 0, want, pos);
  #|      if (res.bytesRead <= 0) {
  #|        return { ok: false, error: `unexpected EOF while copying valid prefix at byte ${pos}` };
  #|      }
  #|      let written = 0;
  #|      while (written < res.bytesRead) {
  #|        const w = await dst.write(buf, written, res.bytesRead - written);
  #|        written += w.bytesWritten;
  #|      }
  #|      pos += res.bytesRead;
  #|    }
  #|    if (syncMode === 1) await dst.datasync();
  #|    else if (syncMode === 2) await dst.sync();
  #|    await src.close(); src = null;
  #|    await dst.close(); dst = null;
  #|    await fs.rename(tmpPath, path);
  #|    renamed = true;
  #|    return { ok: true };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: false, notFound: true };
  #|    return { ok: false, error: String(e) };
  #|  } finally {
  #|    if (src) { try { await src.close(); } catch (_) {} }
  #|    if (dst) { try { await dst.close(); } catch (_) {} }
  #|    if (!renamed && fs) { try { await fs.unlink(tmpPath); } catch (_) {} }
  #|  }
  #|}

///|
extern "js" fn node_write_atomic(
  path : String,
  tmp_path : String,
  data : Bytes,
  sync_mode : Int32,
) -> @js_async.Promise[JsFsReply] =
  #|async (path, tmpPath, data, syncMode) => {
  #|  let fs = null;
  #|  let handle = null;
  #|  let renamed = false;
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    handle = await fs.open(tmpPath, "w");
  #|    let written = 0;
  #|    while (written < data.length) {
  #|      const w = await handle.write(data, written, data.length - written);
  #|      written += w.bytesWritten;
  #|    }
  #|    if (syncMode === 1) await handle.datasync();
  #|    else if (syncMode === 2) await handle.sync();
  #|    await handle.close(); handle = null;
  #|    await fs.rename(tmpPath, path);
  #|    renamed = true;
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|    if (!renamed && fs) { try { await fs.unlink(tmpPath); } catch (_) {} }
  #|  }
  #|}

///|
extern "js" fn node_list_files(dir : String) -> @js_async.Promise[JsFsReply] =
  #|async (dir) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const rawNames = await fs.readdir(dir);
  #|    const names = rawNames.filter((n) => !n.startsWith("."));
  #|    names.sort();
  #|    return { ok: true, names };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: true, names: [] };
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn node_new_lock_token(seq : String) -> String =
  #|(seq) => `${process.pid}-${Date.now()}-${seq}-${Math.random().toString(36).slice(2)}`

///|
extern "js" fn node_try_create_wx_lock(
  lock_path : String,
  token : String,
) -> @js_async.Promise[JsFsReply] =
  #|async (lockPath, token) => {
  #|  let handle = null;
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const proc = await import("node:process");
  #|    try {
  #|      await fs.stat(`${lockPath}.reclaim`);
  #|      return { ok: false, alreadyExists: true };
  #|    } catch (se) {
  #|      if (!(se && se.code === "ENOENT")) {
  #|        return { ok: false, error: String(se) };
  #|      }
  #|    }
  #|    handle = await fs.open(lockPath, "wx");
  #|    const lease = JSON.stringify({ pid: proc.pid, acquired_at_ms: Date.now(), token });
  #|    await handle.writeFile(lease, "utf8");
  #|    return { ok: true };
  #|  } catch (e) {
  #|    if (e && e.code === "EEXIST") return { ok: false, alreadyExists: true };
  #|    return { ok: false, error: String(e) };
  #|  } finally {
  #|    if (handle) { try { await handle.close(); } catch (_) {} }
  #|  }
  #|}

///|
/// Serialize stale-lock reclamation through a sibling `"wx"` guard (`<lockPath>.reclaim`),
/// re-verify staleness while holding the guard, and atomically replace `<lockPath>` with our
/// own tokenized lease via `rename` so competing contenders can never delete a fresh owner's lock
/// and removal/rename errors propagate cleanly instead of spinning forever.
extern "js" fn node_try_takeover_stale_lock(
  lock_path : String,
  token : String,
  stale_ttl_ms : Int32,
) -> @js_async.Promise[JsFsReply] =
  #|async (lockPath, token, staleTtlMs) => {
  #|  let fs = null;
  #|  let proc = null;
  #|  const reclaimPath = `${lockPath}.reclaim`;
  #|  const takeoverPath = `${lockPath}.takeover.${token}`;
  #|  let reclaimHandle = null;
  #|  let holdsReclaim = false;
  #|  let takeoverCreated = false;
  #|  let takeoverRenamed = false;
  #|  const isLeaseStale = async (targetPath) => {
  #|    try {
  #|      const raw = await fs.readFile(targetPath, "utf8");
  #|      const parsed = JSON.parse(raw);
  #|      const pid = typeof parsed.pid === "number" ? parsed.pid : -1;
  #|      const acquiredAt = typeof parsed.acquired_at_ms === "number" ? parsed.acquired_at_ms : 0;
  #|      if (pid > 0 && pid !== proc.pid) {
  #|        try {
  #|          proc.kill(pid, 0);
  #|        } catch (ke) {
  #|          if (ke && ke.code === "ESRCH") return "stale";
  #|        }
  #|      }
  #|      if (Date.now() - acquiredAt > staleTtlMs) {
  #|        return "stale";
  #|      }
  #|      return "live";
  #|    } catch (e) {
  #|      if (e && e.code === "ENOENT") return "missing";
  #|      try {
  #|        const st = await fs.stat(targetPath);
  #|        if (Date.now() - st.mtimeMs > staleTtlMs) return "stale";
  #|        return "live";
  #|      } catch (se) {
  #|        if (se && se.code === "ENOENT") return "missing";
  #|        throw se;
  #|      }
  #|    }
  #|  };
  #|  try {
  #|    fs = await import("node:fs/promises");
  #|    proc = await import("node:process");
  #|    try {
  #|      reclaimHandle = await fs.open(reclaimPath, "wx");
  #|      holdsReclaim = true;
  #|      await reclaimHandle.writeFile(
  #|        JSON.stringify({ pid: proc.pid, acquired_at_ms: Date.now(), token }),
  #|        "utf8",
  #|      );
  #|      await reclaimHandle.close();
  #|      reclaimHandle = null;
  #|    } catch (e) {
  #|      if (e && e.code === "EEXIST") {
  #|        const guardState = await isLeaseStale(reclaimPath);
  #|        if (guardState === "stale") {
  #|          try {
  #|            await fs.unlink(reclaimPath);
  #|          } catch (ue) {
  #|            if (!(ue && ue.code === "ENOENT")) {
  #|              return { ok: false, error: String(ue) };
  #|            }
  #|          }
  #|        }
  #|        return { ok: true, reclaimed: false };
  #|      }
  #|      return { ok: false, error: String(e) };
  #|    }
  #|    const lockState = await isLeaseStale(lockPath);
  #|    if (lockState !== "stale") {
  #|      return { ok: true, reclaimed: false };
  #|    }
  #|    const tmpHandle = await fs.open(takeoverPath, "w");
  #|    takeoverCreated = true;
  #|    try {
  #|      const freshLease = JSON.stringify({
  #|        pid: proc.pid,
  #|        acquired_at_ms: Date.now(),
  #|        token,
  #|      });
  #|      await tmpHandle.writeFile(freshLease, "utf8");
  #|    } finally {
  #|      await tmpHandle.close();
  #|    }
  #|    await fs.rename(takeoverPath, lockPath);
  #|    takeoverRenamed = true;
  #|    return { ok: true, reclaimed: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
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
/// Unlink `lock_path` only if it still carries `expected_token`, preventing a delayed owner whose
/// lease expired and was taken over from deleting the new owner's active lockfile.
extern "js" fn node_unlink_lock(
  lock_path : String,
  expected_token : String,
) -> @js_async.Promise[JsFsReply] =
  #|async (lockPath, expectedToken) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    let raw = null;
  #|    try {
  #|      raw = await fs.readFile(lockPath, "utf8");
  #|    } catch (e) {
  #|      if (e && e.code === "ENOENT") return { ok: true };
  #|      return { ok: false, error: String(e) };
  #|    }
  #|    try {
  #|      const parsed = JSON.parse(raw);
  #|      if (parsed && parsed.token !== expectedToken) {
  #|        return { ok: true };
  #|      }
  #|    } catch (_) {
  #|      return { ok: true };
  #|    }
  #|    await fs.unlink(lockPath);
  #|    return { ok: true };
  #|  } catch (e) {
  #|    if (e && e.code === "ENOENT") return { ok: true };
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
fn check_js_reply(
  reply : JsFsReply,
  operation : String,
  path : @core.FsPath,
) -> Unit raise @core.JsonlFsError {
  if reply.ok() {
    return
  }
  if reply.not_found() {
    raise @core.JsonlFsError::NotFound(path~)
  }
  raise @core.JsonlFsError::IoFailure(
    operation~,
    path~,
    reason=reply.error_msg(),
  )
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn mkdir_all(_self, dir) {
  let reply = node_mkdir_all(dir.as_string()).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="mkdir_all",
        path=dir,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "mkdir_all", dir)
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn file_size(_self, path) {
  let reply = node_file_size(path.as_string()).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="file_size",
        path~,
        reason=err.to_string(),
      )
  }
  if reply.not_found() {
    return None
  }
  check_js_reply(reply, "file_size", path)
  Some(@core.ByteOffset(reply.size_double().to_int64()))
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn read_range(
  _self,
  path,
  offset~,
  length~,
) {
  let (len_arg, has_len) = match length {
    Some(n) => (n.as_int32(), true)
    None => (0, false)
  }
  let reply = node_read_range(
    path.as_string(),
    offset.as_int64().to_double(),
    len_arg,
    has_len,
  ).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="read_range",
        path~,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "read_range", path)
  reply.bytes()
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn append_bytes(
  _self,
  path,
  data,
  sync~,
) {
  let reply = node_append_bytes(path.as_string(), data, sync_code(sync)).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="append_bytes",
        path~,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "append_bytes", path)
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn repair_prefix(
  self,
  path,
  valid_length~,
  sync~,
) {
  let seq = self.next_tmp_suffix()
  let raw_path = path.as_string()
  let tmp_path = "\{raw_path}.recover.\{seq}.tmp"
  let reply = node_repair_prefix(
    raw_path,
    tmp_path,
    valid_length.as_int64().to_double(),
    sync_code(sync),
  ).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="repair_prefix",
        path~,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "repair_prefix", path)
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn write_atomic(
  self,
  path,
  data,
  sync~,
) {
  let seq = self.next_tmp_suffix()
  let raw_path = path.as_string()
  let tmp_path = "\{raw_path}.tmp.\{seq}"
  let reply = node_write_atomic(raw_path, tmp_path, data, sync_code(sync)).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="write_atomic",
        path~,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "write_atomic", path)
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn list_files(_self, dir) {
  let reply = node_list_files(dir.as_string()).wait() catch {
    err =>
      raise @core.JsonlFsError::IoFailure(
        operation="list_files",
        path=dir,
        reason=err.to_string(),
      )
  }
  check_js_reply(reply, "list_files", dir)
  ReadOnlyArray::from_iter(reply.names().iter())
}

///|
/// Acquire Tier 1 in-process `@async.Mutex` and Tier 2 atomic `"wx"` lease lockfile at
/// `<lock_path>.exclusive` with dead-PID (`ESRCH`) and `StaleLockTtl` reclaim, releasing both
/// unconditionally via cancellation-safe `defer` cleanup.
pub impl @core.JsonlFileSystem for OsFileSystem with fn with_lock(
  self,
  lock_path,
  mode~,
  timeout~,
  stale_ttl~,
  body~,
) {
  ignore(mode)
  let timeout_ms = timeout.millis()
  let start_ms = @async.now()
  if timeout_ms == 0 {
    if !self.gate.try_acquire() {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  } else {
    let acquired_gate = @async.with_timeout_opt(timeout_ms, () => {
      self.gate.acquire()
    }) catch {
      err =>
        raise @core.JsonlFsError::IoFailure(
          operation="acquire_gate",
          path=lock_path,
          reason=err.to_string(),
        )
    }
    guard acquired_gate is Some(_) else {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  }
  defer self.gate.release()

  let wx_path = @core.FsPath("\{lock_path.as_string()}.exclusive")
  let wx_raw = wx_path.as_string()
  let lease_token = node_new_lock_token(self.next_tmp_suffix().to_string())
  let mut attempt = 0
  while true {
    let reply = node_try_create_wx_lock(wx_raw, lease_token).wait() catch {
      err =>
        raise @core.JsonlFsError::IoFailure(
          operation="acquire_lock",
          path=wx_path,
          reason=err.to_string(),
        )
    }
    if reply.ok() {
      break
    }
    if !reply.already_exists() {
      raise @core.JsonlFsError::IoFailure(
        operation="acquire_lock",
        path=wx_path,
        reason=reply.error_msg(),
      )
    }
    let reclaim = node_try_takeover_stale_lock(
      wx_raw,
      lease_token,
      stale_ttl.millis(),
    ).wait() catch {
      err =>
        raise @core.JsonlFsError::IoFailure(
          operation="reclaim_stale_lock",
          path=wx_path,
          reason=err.to_string(),
        )
    }
    if !reclaim.ok() {
      raise @core.JsonlFsError::IoFailure(
        operation="reclaim_stale_lock",
        path=wx_path,
        reason=reclaim.error_msg(),
      )
    }
    if reclaim.reclaimed() {
      // Atomic takeover succeeded: lockPath already holds our lease_token.
      break
    }
    let elapsed = (@async.now() - start_ms).to_int()
    if elapsed >= timeout_ms {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path=wx_path, timeout~)
    }
    attempt += 1
    let delay = 10 + attempt % 4 * 5
    let remaining = timeout_ms - elapsed
    let sleep_ms = if delay < remaining { delay } else { remaining }
    if sleep_ms > 0 {
      @async.sleep(sleep_ms)
    }
  }

  let mut unlinked = false
  defer (if !unlinked {
    @async.protect_from_cancel(() => {
      ignore(node_unlink_lock(wx_raw, lease_token).wait())
    }) catch {
      _ => ()
    }
  })

  let mut body_err : @core.JsonlFsError? = None
  body() catch {
    err => body_err = Some(err)
  }

  unlinked = true
  let unlink_reply = @async.protect_from_cancel(() => {
    node_unlink_lock(wx_raw, lease_token).wait()
  }) catch {
    err =>
      match body_err {
        Some(existing) => raise existing
        None =>
          raise @core.JsonlFsError::IoFailure(
            operation="release_lock",
            path=wx_path,
            reason=err.to_string(),
          )
      }
  }
  match body_err {
    Some(existing) => raise existing
    None => check_js_reply(unlink_reply, "release_lock", wx_path)
  }
}

///|
/// Execute `body` while holding only the in-process `@async.Mutex` gate (no timeout, no wx lockfile).
pub impl @core.JsonlFileSystem for OsFileSystem with fn with_in_process_gate(
  self,
  body~,
) {
  self.gate.acquire()
  defer self.gate.release()
  body()
}
