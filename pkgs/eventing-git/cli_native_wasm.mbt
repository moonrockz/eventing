///|
fn git_environment() -> Map[String, String] {
  let env = @env.get_env_vars()
  for key in env.keys().collect() {
    if key.to_upper().has_prefix("GIT_") {
      env.remove(key)
    }
  }
  env["GIT_AUTHOR_NAME"] = "Eventing Journal"
  env["GIT_AUTHOR_EMAIL"] = "journal@localhost"
  env["GIT_COMMITTER_NAME"] = "Eventing Journal"
  env["GIT_COMMITTER_EMAIL"] = "journal@localhost"
  env["GIT_TERMINAL_PROMPT"] = "0"
  env["GIT_NO_REPLACE_OBJECTS"] = "1"
  env
}

///|
/// Execute one Git plumbing command on `native` or `wasm` with hooks and signing disabled.
async fn run_git_process(
  repo : String,
  args : Array[String],
  input? : String,
) -> (Int32, String) {
  let argv = [
    "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", ..args,
  ]
  let env = git_environment()
  let (code, out, _) = match input {
    None =>
      @process.collect_output(
        "git",
        argv,
        cwd=repo,
        inherit_env=false,
        extra_env=env,
      )
    Some(data) =>
      @async.with_task_group(group => {
        let (stdin, writer) = @process.write_to_process()
        group.spawn_bg(() => {
          defer writer.close()
          writer.write(data)
        })
        @process.collect_output(
          "git",
          argv,
          stdin~,
          cwd=repo,
          inherit_env=false,
          extra_env=env,
        )
      })
  }
  (code, out.text())
}
