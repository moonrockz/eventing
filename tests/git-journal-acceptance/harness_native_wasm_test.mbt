///|
/// Strip hook `GIT_*` variables so pre-push (and similar) does not redirect
/// these commands into the product worktree via an inherited `GIT_DIR`.
fn test_git_environment() -> Map[String, String] {
  let env = @env.get_env_vars()
  for key in env.keys().collect() {
    if key.to_upper().has_prefix("GIT_") {
      env.remove(key)
    }
  }
  env["GIT_AUTHOR_NAME"] = "Eventing Test"
  env["GIT_AUTHOR_EMAIL"] = "test@localhost"
  env["GIT_COMMITTER_NAME"] = "Eventing Test"
  env["GIT_COMMITTER_EMAIL"] = "test@localhost"
  env["GIT_TERMINAL_PROMPT"] = "0"
  env
}

///|
async fn git(dir : String, args : Array[String]) -> String {
  let (code, out, err) = @process.collect_output(
    "git",
    [
      "-c", "user.name=Eventing Test", "-c", "user.email=test@localhost", "-c", "commit.gpgSign=false",
      "-c", "core.hooksPath=/dev/null", ..args,
    ],
    cwd=dir,
    inherit_env=false,
    extra_env=test_git_environment(),
  )
  guard code == 0 else { fail("git \{args[0]} failed: \{err.text()}") }
  out.text().trim_end(chars="\r\n").to_owned()
}

///|
async fn make_temp_dir(prefix : String) -> String {
  @fs.tmpdir(prefix~)
}

///|
async fn read_file_bytes(path : String) -> Bytes {
  @fs.read_file(path).binary()
}

///|
async fn read_file_text(path : String) -> String {
  @fs.read_file(path).text()
}

///|
async fn write_file_bytes(path : String, data : Bytes) -> Unit {
  @fs.write_file(path, data, create_mode=CreateOrTruncate)
}

///|
async fn write_file_text(path : String, text : String) -> Unit {
  @fs.write_file(path, text, create_mode=CreateOrTruncate)
}

///|
async fn remove_file(path : String) -> Unit {
  @fs.remove(path)
}

///|
async fn remove_tree(root : String) -> Unit nocancel {
  @async.protect_from_cancel(() => {
    @fs.rmdir(root, recursive=true) catch {
      _ =>
        if @env.get_env_var("OS") == Some("Windows_NT") {
          let pattern = root.replace_all(old="/", new="\\") + "\\*"
          ignore(
            @process.collect_output("attrib", [
              "-R", "-H", "-S", pattern, "/S", "/D",
            ]) catch {
              _ => (0, "", "")
            },
          )
          for attempt in 0..<5 {
            try {
              @fs.rmdir(root, recursive=true)
              return
            } catch {
              err => if attempt == 4 { raise err } else { @async.sleep(50) }
            }
          }
        } else {
          ignore(
            @process.collect_output("chmod", ["-R", "u+rwX", root]) catch {
              _ => (0, "", "")
            },
          )
          @fs.rmdir(root, recursive=true)
        }
    }
  }) catch {
    _ => ()
  }
}
