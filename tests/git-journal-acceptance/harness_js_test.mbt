///|
#external
priv type JsHarnessReply

///|
extern "js" fn JsHarnessReply::ok(self : JsHarnessReply) -> Bool =
  #|(r) => !!r.ok

///|
extern "js" fn JsHarnessReply::text(self : JsHarnessReply) -> String =
  #|(r) => r.text || ""

///|
extern "js" fn JsHarnessReply::error(self : JsHarnessReply) -> String =
  #|(r) => r.error || ""

///|
extern "js" fn JsHarnessReply::bytes(self : JsHarnessReply) -> Bytes =
  #|(r) => r.bytes || new Uint8Array(0)

///|
extern "js" fn js_run_git(
  dir : String,
  argv : FixedArray[String],
) -> @js_async.Promise[JsHarnessReply] =
  #|async (cwd, argv) => {
  #|  try {
  #|    const cp = await import("node:child_process");
  #|    const env = {};
  #|    for (const [k, v] of Object.entries(process.env)) {
  #|      if (v !== undefined && !k.toUpperCase().startsWith("GIT_")) {
  #|        env[k] = v;
  #|      }
  #|    }
  #|    env.GIT_AUTHOR_NAME = "Eventing Test";
  #|    env.GIT_AUTHOR_EMAIL = "test@localhost";
  #|    env.GIT_COMMITTER_NAME = "Eventing Test";
  #|    env.GIT_COMMITTER_EMAIL = "test@localhost";
  #|    env.GIT_TERMINAL_PROMPT = "0";
  #|    return await new Promise((resolve) => {
  #|      const child = cp.spawn("git", Array.from(argv), { cwd, env, stdio: ["ignore", "pipe", "pipe"] });
  #|      const out = [];
  #|      const err = [];
  #|      child.stdout.on("data", (c) => out.push(c));
  #|      child.stderr.on("data", (c) => err.push(c));
  #|      child.on("error", (e) => resolve({ ok: false, error: String(e) }));
  #|      child.on("close", (code) => {
  #|        if (code === 0) {
  #|          resolve({ ok: true, text: Buffer.concat(out).toString("utf8") });
  #|        } else {
  #|          resolve({ ok: false, error: Buffer.concat(err).toString("utf8") });
  #|        }
  #|      });
  #|    });
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_mkdtemp(prefix : String) -> @js_async.Promise[JsHarnessReply] =
  #|async (prefix) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const os = await import("node:os");
  #|    const path = await import("node:path");
  #|    const dir = await fs.mkdtemp(path.join(os.tmpdir(), prefix));
  #|    return { ok: true, text: dir };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_read_file(path : String) -> @js_async.Promise[JsHarnessReply] =
  #|async (p) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    const buf = await fs.readFile(p);
  #|    return { ok: true, bytes: new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength), text: buf.toString("utf8") };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_write_bytes(
  path : String,
  data : Bytes,
) -> @js_async.Promise[JsHarnessReply] =
  #|async (p, data) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    await fs.writeFile(p, data);
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_write_text(
  path : String,
  text : String,
) -> @js_async.Promise[JsHarnessReply] =
  #|async (p, text) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    await fs.writeFile(p, text, "utf8");
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
extern "js" fn js_rm(
  path : String,
  recursive : Bool,
) -> @js_async.Promise[JsHarnessReply] =
  #|async (p, recursive) => {
  #|  try {
  #|    const fs = await import("node:fs/promises");
  #|    await fs.rm(p, { recursive, force: recursive });
  #|    return { ok: true };
  #|  } catch (e) {
  #|    return { ok: false, error: String(e) };
  #|  }
  #|}

///|
async fn git(dir : String, args : Array[String]) -> String {
  let argv = FixedArray::from_array(
    [
      "-c", "user.name=Eventing Test", "-c", "user.email=test@localhost", "-c", "commit.gpgSign=false",
      "-c", "core.hooksPath=/dev/null", ..args,
    ],
  )
  let reply = @js_async.Promise::wait(js_run_git(dir, argv))
  guard reply.ok() else { fail("git \{args[0]} failed: \{reply.error()}") }
  reply.text().trim_end(chars="\r\n").to_owned()
}

///|
async fn make_temp_dir(prefix : String) -> String {
  let reply = @js_async.Promise::wait(js_mkdtemp(prefix))
  guard reply.ok() else { fail("mkdtemp failed: \{reply.error()}") }
  reply.text()
}

///|
async fn read_file_bytes(path : String) -> Bytes {
  let reply = @js_async.Promise::wait(js_read_file(path))
  guard reply.ok() else { fail("read_file failed: \{reply.error()}") }
  reply.bytes()
}

///|
async fn read_file_text(path : String) -> String {
  let reply = @js_async.Promise::wait(js_read_file(path))
  guard reply.ok() else { fail("read_file failed: \{reply.error()}") }
  reply.text()
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Unit {
  let reply = @js_async.Promise::wait(js_write_bytes(path, data))
  guard reply.ok() else { fail("write_file failed: \{reply.error()}") }
}

///|
async fn write_file_text(path : String, text : String) -> Unit {
  let reply = @js_async.Promise::wait(js_write_text(path, text))
  guard reply.ok() else { fail("write_file failed: \{reply.error()}") }
}

///|
async fn remove_file(path : String) -> Unit {
  let reply = @js_async.Promise::wait(js_rm(path, false))
  guard reply.ok() else { fail("remove_file failed: \{reply.error()}") }
}

///|
async fn remove_tree(root : String) -> Unit nocancel {
  @async.protect_from_cancel(() => {
    ignore(@js_async.Promise::wait(js_rm(root, true)))
  }) catch {
    _ => ()
  }
}
