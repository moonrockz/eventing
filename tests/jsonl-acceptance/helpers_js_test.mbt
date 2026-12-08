///|
extern "js" fn js_acc_mkdtemp(prefix : String) -> @js_async.Promise[String] =
  #|async (prefix) => {
  #|  const fs = await import("node:fs/promises");
  #|  const os = await import("node:os");
  #|  const path = await import("node:path");
  #|  return await fs.mkdtemp(path.join(os.tmpdir(), prefix));
  #|}

///|
extern "js" fn js_acc_rmrf(dir : String) -> @js_async.Promise[Unit] =
  #|async (dir) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.rm(dir, { recursive: true, force: true });
  #|}

///|
extern "js" fn js_acc_file_size(path : String) -> @js_async.Promise[Double] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  const st = await fs.stat(path);
  #|  return st.size;
  #|}

///|
extern "js" fn js_acc_append_raw(
  path : String,
  data : Bytes,
) -> @js_async.Promise[Unit] =
  #|async (path, data) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.appendFile(path, data);
  #|}

///|
extern "js" fn js_acc_write_raw(
  path : String,
  data : Bytes,
) -> @js_async.Promise[Unit] =
  #|async (path, data) => {
  #|  const fs = await import("node:fs/promises");
  #|  await fs.writeFile(path, data);
  #|}

///|
extern "js" fn js_acc_read_raw(path : String) -> @js_async.Promise[Bytes] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  const buf = await fs.readFile(path);
  #|  return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
  #|}

///|
extern "js" fn js_acc_exists(path : String) -> @js_async.Promise[Bool] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  try { await fs.stat(path); return true; } catch (_) { return false; }
  #|}

///|
async fn acc_mkdtemp(prefix : String) -> String {
  js_acc_mkdtemp(prefix).wait()
}

///|
async fn acc_rmrf(dir : String) -> Unit {
  @async.protect_from_cancel(() => js_acc_rmrf(dir).wait()) catch {
    _ => ()
  }
}

///|
async fn acc_file_size(path : String) -> Int64 {
  js_acc_file_size(path).wait().to_int64()
}

///|
async fn acc_append_raw(path : String, data : Bytes) -> Unit {
  js_acc_append_raw(path, data).wait()
}

///|
async fn acc_write_raw(path : String, data : Bytes) -> Unit {
  js_acc_write_raw(path, data).wait()
}

///|
async fn acc_read_raw(path : String) -> Bytes {
  js_acc_read_raw(path).wait()
}

///|
extern "js" fn js_acc_current_pid() -> Int32 =
  #|() => process.pid

///|
extern "js" fn js_acc_unlink_quiet(path : String) -> @js_async.Promise[Unit] =
  #|async (path) => {
  #|  const fs = await import("node:fs/promises");
  #|  try { await fs.unlink(path); } catch (_) {}
  #|}

///|
async fn acc_exists(path : String) -> Bool {
  js_acc_exists(path).wait()
}

///|
async fn acc_with_external_lock(dir : String, body : async () -> Unit) -> Unit {
  let wx_path = "\{dir}/store.lock.exclusive"
  let pid = js_acc_current_pid()
  let lease = Bytes::from_iter(
    "{\"pid\":\{pid},\"acquired_at_ms\":9999999999999}"
    .iter()
    .map(ch => ch.to_int().to_byte()),
  )
  acc_write_raw(wx_path, lease)
  defer (@async.protect_from_cancel(() => js_acc_unlink_quiet(wx_path).wait()) catch {
    _ => ()
  })
  body()
}
