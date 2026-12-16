///|
/// Opaque data-only reply object returned by Node.js `child_process.spawn` promises.
#external
priv type JsGitReply

///|
extern "js" fn JsGitReply::code(self : JsGitReply) -> Int32 =
  #|(r) => r.code | 0

///|
extern "js" fn JsGitReply::stdout(self : JsGitReply) -> String =
  #|(r) => r.stdout || ""

///|
extern "js" fn node_run_git(
  cwd : String,
  argv : FixedArray[String],
  input : String,
  has_input : Bool,
) -> @js_async.Promise[JsGitReply] =
  #|async (cwd, argv, input, hasInput) => {
  #|  try {
  #|    const cp = await import("node:child_process");
  #|    const env = {};
  #|    for (const [k, v] of Object.entries(process.env)) {
  #|      if (v !== undefined && !k.toUpperCase().startsWith("GIT_")) {
  #|        env[k] = v;
  #|      }
  #|    }
  #|    env.GIT_AUTHOR_NAME = "Eventing Journal";
  #|    env.GIT_AUTHOR_EMAIL = "journal@localhost";
  #|    env.GIT_COMMITTER_NAME = "Eventing Journal";
  #|    env.GIT_COMMITTER_EMAIL = "journal@localhost";
  #|    env.GIT_TERMINAL_PROMPT = "0";
  #|    env.GIT_NO_REPLACE_OBJECTS = "1";
  #|    return await new Promise((resolve) => {
  #|      const child = cp.spawn("git", Array.from(argv), {
  #|        cwd,
  #|        env,
  #|        stdio: [hasInput ? "pipe" : "ignore", "pipe", "ignore"],
  #|      });
  #|      const chunks = [];
  #|      let settled = false;
  #|      const finish = (code) => {
  #|        if (settled) return;
  #|        settled = true;
  #|        resolve({ code, stdout: Buffer.concat(chunks).toString("utf8") });
  #|      };
  #|      child.stdout.on("data", (chunk) => chunks.push(chunk));
  #|      child.on("error", () => finish(-1));
  #|      child.on("close", (code) => finish(code === null ? -1 : code));
  #|      if (hasInput && child.stdin) {
  #|        child.stdin.on("error", () => {});
  #|        child.stdin.end(Buffer.from(input, "utf8"));
  #|      }
  #|    });
  #|  } catch (_) {
  #|    return { code: -1, stdout: "" };
  #|  }
  #|}

///|
/// Execute one Git plumbing command on Node.js (`js`) with hooks and signing disabled.
async fn run_git_process(
  repo : String,
  args : Array[String],
  input? : String,
) -> (Int32, String) {
  let argv = FixedArray::from_array(
    ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", ..args],
  )
  let (payload, has_input) = match input {
    Some(data) => (data, true)
    None => ("", false)
  }
  let reply = @js_async.Promise::wait(
    node_run_git(repo, argv, payload, has_input),
  )
  (reply.code(), reply.stdout())
}
