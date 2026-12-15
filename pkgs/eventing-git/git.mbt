///|
/// A Git journal transport error. Git stderr can contain private remote URLs.
pub(all) suberror GitError {
  InvalidBranch(String)
  InvalidAttempts(Int32)
  CommandFailed(String, Int32)
  InvalidObject(String)
  LocalContention
  HistoryReplaced
}

///|
/// Named branch for this journal on origin. Permit simple portable names.
pub struct Branch {
  priv value : String
}

///|
/// Use 1 to 128 ASCII letters, digits, hyphens and underscores. Start with
/// a letter or underscore, and include at least one letter or digit. Use a
/// branch dedicated to journal data.
pub fn Branch::Branch(text : String) -> Branch raise GitError {
  guard text.length() >= 1 &&
    text.length() <= 128 &&
    text[0] is ('a'..<='z' | 'A'..<='Z' | '_') &&
    text
    .iter()
    .all(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9' | '-' | '_')) &&
    text.iter().any(c => c is ('a'..<='z' | 'A'..<='Z' | '0'..<='9')) else {
    raise InvalidBranch(text)
  }
  { value: text, }
}

///|
/// Repository location and journal branch. Linked worktrees share the local ref.
pub struct Journal {
  priv repo : String
  priv branch : Branch
}

///|
/// Bind to a local Git repository. Git resolves the supplied working directory.
pub fn Journal::Journal(directory : String, branch : Branch) -> Journal {
  { repo: directory, branch, }
}

///|
fn Journal::remote(self : Journal) -> String {
  "refs/heads/" + self.branch.value
}

///|
fn Journal::local_ref(self : Journal) -> String {
  "refs/eventing/journals/" + @digest.sha256_hex(@utf8.encode(self.remote()))
}

///|
/// All Git object names are full SHA-1 or SHA-256 object names.
#derive(Eq)
priv struct Oid(String)

///|
fn oid(text : String) -> Oid raise GitError {
  guard (text.length() == 40 || text.length() == 64) &&
    text.iter().all(c => c is ('0'..<='9' | 'a'..<='f')) else {
    raise InvalidObject("object name")
  }
  Oid(text)
}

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
/// Use plumbing and object names throughout. Never check out remote files.
async fn Journal::run(
  self : Journal,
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
        cwd=self.repo,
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
          cwd=self.repo,
          inherit_env=false,
          extra_env=env,
        )
      })
  }
  (code, out.text())
}

///|
async fn Journal::git(
  self : Journal,
  args : Array[String],
  input? : String,
) -> String {
  let (code, output) = self.run(args, input?)
  if code != 0 {
    raise GitError::CommandFailed(args[0], code)
  }
  output.trim_end(chars="\r\n").to_owned()
}

///|
async fn Journal::head(self : Journal) -> Oid? {
  let (code, result) = self.run([
    "rev-parse",
    "--verify",
    "--quiet",
    self.local_ref(),
  ])
  match code {
    0 => Some(oid(result.trim().to_owned()))
    1 => None
    _ => raise GitError::CommandFailed("rev-parse", code)
  }
}

///|
async fn Journal::fetch(self : Journal) -> Oid? {
  let branch_name = self.remote()
  let line = self.git(["ls-remote", "--refs", "origin", branch_name])
  if line == "" {
    return None
  }
  guard line.split("\t").collect() is [name, found] && found == branch_name else {
    raise GitError::InvalidObject("remote ref")
  }
  let tip = oid(name.to_owned())
  ignore(
    self.git([
      "fetch",
      "--no-write-fetch-head",
      "--no-tags",
      "--no-recurse-submodules",
      "--refmap=",
      "origin",
      tip.0,
    ]),
  )
  Some(tip)
}

///|
async fn Journal::commit(
  self : Journal,
  files : Map[String, String],
  parent : Oid?,
) -> Oid {
  let tree = StringBuilder()
  for name, content in files {
    let blob = oid(self.git(["hash-object", "-w", "--stdin"], input=content))
    tree.write_string("100644 blob \{blob.0}\t\{name}\n")
  }
  let root = oid(self.git(["mktree"], input=tree.to_string()))
  let args = ["commit-tree", root.0, "-m", "Record journal batches"]
  if parent is Some(tip) {
    args.push("-p")
    args.push(tip.0)
  }
  oid(self.git(args))
}

///|
/// Compare and swap the shared ref. Another writer can safely win the race.
async fn Journal::save(
  self : Journal,
  observed : Oid?,
  published : Oid?,
  pending : Array[@journal.Batch],
) -> Bool {
  let encoded = @journal.encode(pending)
  guard @utf8.encode(encoded).length() <= max_blob else {
    raise @journal.JournalError::LimitExceeded("pending batches")
  }
  let tip = self.commit({ "pending.json": encoded }, published)
  let old = match observed {
    Some(value) => value.0
    None => ""
  }
  let (code, _) = self.run(["update-ref", self.local_ref(), tip.0, old])
  if code == 0 {
    return true
  }
  if self.head() == observed {
    raise GitError::CommandFailed("update-ref", code)
  }
  false
}
