///|
priv struct FakeBlob {
  content : String
  size : Int32
  encoding : String
}

///|
priv struct FakeTreeEntry {
  path : String
  mode : String
  kind : String
  sha : String
  size : Int32
}

///|
priv struct FakeTree {
  entries : Array[FakeTreeEntry]
  truncated : Bool
}

///|
priv struct FakeCommit {
  tree : String
  parents : Array[String]
  message : String
}

///|
/// Deterministic four-target simulator of the GitHub Git Data REST API (`2022-11-28`).
/// Implements `@github.HttpTransport` directly for in-memory four-target tests and exposes
/// `handle(...)` so live local HTTP server tests on `native`, `wasm`, and `js` share the exact server logic.
pub struct FakeGitHubServer {
  priv owner : String
  priv repo : String
  priv expected_auth : String
  priv refs : Map[String, String]
  priv commits : Map[String, FakeCommit]
  priv trees : Map[String, FakeTree]
  priv blobs : Map[String, FakeBlob]
  priv mut next_seq : Int64
  priv mut empty_repo : Bool
  priv mut force_status : Int32?
  priv mut reject_pushes : Bool
}

///|
/// Construct a `FakeGitHubServer` bound to `owner`, `repo`, and expected bearer `token`.
pub fn FakeGitHubServer::FakeGitHubServer(
  owner~ : String = "moonrockz",
  repo~ : String = "eventing-test",
  token~ : String = "ghp_test_token_secret",
) -> FakeGitHubServer {
  {
    owner,
    repo,
    expected_auth: "Bearer " + token,
    refs: Map([]),
    commits: Map([]),
    trees: Map([]),
    blobs: Map([]),
    next_seq: 0L,
    empty_repo: false,
    force_status: None,
    reject_pushes: false,
  }
}

///|
/// Toggle GitHub's empty-repository `409 Conflict` response.
pub fn FakeGitHubServer::set_empty_repo(
  self : FakeGitHubServer,
  empty : Bool,
) -> Unit {
  self.empty_repo = empty
}

///|
/// Force every request to fail with `status` (or `None` to restore normal behavior).
pub fn FakeGitHubServer::set_force_status(
  self : FakeGitHubServer,
  status : Int32?,
) -> Unit {
  self.force_status = status
}

///|
/// Force every ref create/update push to return `422 Unprocessable Entity`.
pub fn FakeGitHubServer::set_reject_pushes(
  self : FakeGitHubServer,
  reject : Bool,
) -> Unit {
  self.reject_pushes = reject
}

///|
/// Replace or delete a branch ref directly (simulates force-push or deletion for `HistoryReplaced` tests).
pub fn FakeGitHubServer::replace_branch(
  self : FakeGitHubServer,
  branch : @journal.Branch,
  tip : String?,
) -> Unit {
  let key = "heads/" + branch.as_string()
  match tip {
    Some(sha) => self.refs[key] = sha
    None => self.refs.remove(key)
  }
}

///|
/// Inject a custom commit/tree (for merge commit, symlink, subtree, truncated tree, or oversized blob tests).
pub fn FakeGitHubServer::inject_commit(
  self : FakeGitHubServer,
  entries~ : Array[(String, String, String, String, Int32)],
  parents~ : Array[String] = [],
  message~ : String = "injected",
  truncated~ : Bool = false,
) -> String {
  let tree_entries : Array[FakeTreeEntry] = []
  for item in entries {
    let (path, mode, kind, content, declared_size) = item
    let blob_sha = self.put_blob(content, declared_size)
    tree_entries.push({ path, mode, kind, sha: blob_sha, size: declared_size, })
  }
  self.next_seq += 1L
  let tree_sha = @digest.sha256_hex(@utf8.encode("tree:\{self.next_seq}"))[:40].to_owned()
  self.trees[tree_sha] = { entries: tree_entries, truncated, }
  self.next_seq += 1L
  let commit_sha = @digest.sha256_hex(
    @utf8.encode("commit:\{self.next_seq}:\{tree_sha}"),
  )[:40].to_owned()
  self.commits[commit_sha] = { tree: tree_sha, parents, message, }
  commit_sha
}

///|
fn FakeGitHubServer::put_blob(
  self : FakeGitHubServer,
  content : String,
  declared_size : Int32,
) -> String {
  let bytes = @utf8.encode(content)
  let sha = @digest.sha256_hex(bytes)[:40].to_owned()
  let size = if declared_size >= 0 { declared_size } else { bytes.length() }
  self.blobs[sha] = { content, size, encoding: "base64", }
  sha
}

///|
fn FakeGitHubServer::is_ancestor(
  self : FakeGitHubServer,
  older : String,
  newer : String,
) -> Bool {
  if older == newer {
    return true
  }
  let visited : Map[String, Bool] = Map([])
  let queue : Array[String] = [newer]
  while !queue.is_empty() {
    let cur = queue.pop().unwrap()
    if visited.contains(cur) {
      continue
    }
    visited[cur] = true
    if self.commits.get(cur) is Some(c) {
      for p in c.parents {
        if p == older {
          return true
        }
        queue.push(p)
      }
    }
  }
  false
}

///|
fn wrap_base64(encoded : String) -> String {
  let out = StringBuilder()
  let mut col = 0
  for c in encoded {
    out.write_char(c)
    col += 1
    if col == 60 {
      out.write_char('\n')
      col = 0
    }
  }
  out.write_char('\n')
  out.to_string()
}

///|
fn json_obj(pairs : Array[(String, Json)]) -> Json {
  let m : Map[String, Json] = Map([])
  for pair in pairs {
    m[pair.0] = pair.1
  }
  Json::object(m)
}

///|
fn extract_repo_path(url : String, prefix : String) -> String? {
  // Match either full URL (`https://.../repos/o/r/...`) or path (`/repos/o/r/...`).
  let idx = url.find(prefix)
  match idx {
    Some(i) => Some(url[i + prefix.length():].to_owned())
    None => None
  }
}

///|
/// Handle one HTTP request (`meth`, `path_or_url`, optional `authorization` header, optional `body`).
pub fn FakeGitHubServer::handle(
  self : FakeGitHubServer,
  meth : String,
  path_or_url : String,
  authorization : String?,
  body : String?,
) -> (Int32, String) {
  if self.force_status is Some(code) {
    return (code, "{\"message\":\"forced error\"}")
  }
  if authorization != Some(self.expected_auth) {
    return (401, "{\"message\":\"Bad credentials\"}")
  }
  let prefix = "/repos/\{self.owner}/\{self.repo}"
  guard extract_repo_path(path_or_url, prefix) is Some(subpath) else {
    return (404, "{\"message\":\"Not Found\"}")
  }
  if self.empty_repo && subpath.has_prefix("/git/") {
    return (409, "{\"message\":\"Git Repository is empty.\"}")
  }

  // GET /git/ref/heads/<branch>
  if meth == "GET" && subpath.has_prefix("/git/ref/") {
    let key = subpath[9:].to_owned()
    return match self.refs.get(key) {
      Some(sha) =>
        (
          200,
          json_obj([
            ("ref", Json::string("refs/" + key)),
            (
              "object",
              json_obj([
                ("sha", Json::string(sha)),
                ("type", Json::string("commit")),
              ]),
            ),
          ]).stringify(),
        )
      None => (404, "{\"message\":\"Not Found\"}")
    }
  }

  // GET /git/commits/<oid>
  if meth == "GET" && subpath.has_prefix("/git/commits/") {
    let sha = subpath[13:].to_owned()
    return match self.commits.get(sha) {
      Some(c) => {
        let parents = c.parents.map(p => json_obj([("sha", Json::string(p))]))
        (
          200,
          json_obj([
            ("sha", Json::string(sha)),
            ("message", Json::string(c.message)),
            ("tree", json_obj([("sha", Json::string(c.tree))])),
            ("parents", Json::array(parents)),
          ]).stringify(),
        )
      }
      None => (404, "{\"message\":\"Not Found\"}")
    }
  }

  // GET /git/trees/<oid>
  if meth == "GET" && subpath.has_prefix("/git/trees/") {
    let sha = subpath[11:].to_owned()
    return match self.trees.get(sha) {
      Some(t) => {
        let arr = t.entries.map(e => {
          json_obj([
            ("path", Json::string(e.path)),
            ("mode", Json::string(e.mode)),
            ("type", Json::string(e.kind)),
            ("sha", Json::string(e.sha)),
            ("size", Json::number(e.size.to_double())),
          ])
        })
        (
          200,
          json_obj([
            ("sha", Json::string(sha)),
            ("tree", Json::array(arr)),
            ("truncated", Json::boolean(t.truncated)),
          ]).stringify(),
        )
      }
      None => (404, "{\"message\":\"Not Found\"}")
    }
  }

  // GET /git/blobs/<oid>
  if meth == "GET" && subpath.has_prefix("/git/blobs/") {
    let sha = subpath[11:].to_owned()
    return match self.blobs.get(sha) {
      Some(b) => {
        let encoded = wrap_base64(@base64.encode(@utf8.encode(b.content)))
        (
          200,
          json_obj([
            ("sha", Json::string(sha)),
            ("size", Json::number(b.size.to_double())),
            ("encoding", Json::string(b.encoding)),
            ("content", Json::string(encoded)),
          ]).stringify(),
        )
      }
      None => (404, "{\"message\":\"Not Found\"}")
    }
  }

  // GET /compare/<older>...<newer>
  if meth == "GET" && subpath.has_prefix("/compare/") {
    let spec = subpath[9:].to_owned()
    guard spec.find("...") is Some(dot_idx) else {
      return (404, "{\"message\":\"Not Found\"}")
    }
    let older = spec[:dot_idx].to_owned()
    let newer = spec[dot_idx + 3:].to_owned()
    if !self.commits.contains(older) || !self.commits.contains(newer) {
      return (404, "{\"message\":\"No common ancestor\"}")
    }
    let status = if older == newer {
      "identical"
    } else if self.is_ancestor(older, newer) {
      "ahead"
    } else if self.is_ancestor(newer, older) {
      "behind"
    } else {
      "diverged"
    }
    return (200, json_obj([("status", Json::string(status))]).stringify())
  }

  // POST /git/trees
  if meth == "POST" && subpath == "/git/trees" {
    let parsed = @json.parse(body.unwrap_or("")) catch {
      _ => return (400, "{\"message\":\"Bad JSON\"}")
    }
    guard parsed is Object(obj) && obj.get("tree") is Some(Array(items)) else {
      return (422, "{\"message\":\"Invalid tree\"}")
    }
    let tree_entries : Array[FakeTreeEntry] = []
    for item in items {
      guard item is Object(e) &&
        e.get("path") is Some(String(path)) &&
        e.get("mode") is Some(String(mode)) &&
        e.get("type") is Some(String(kind)) &&
        e.get("content") is Some(String(content)) else {
        return (422, "{\"message\":\"Invalid tree item\"}")
      }
      let size = @utf8.encode(content).length()
      let sha = self.put_blob(content, size)
      tree_entries.push({ path, mode, kind, sha, size, })
    }
    self.next_seq += 1L
    let tree_sha = @digest.sha256_hex(@utf8.encode("tree:\{self.next_seq}"))[:40].to_owned()
    self.trees[tree_sha] = { entries: tree_entries, truncated: false, }
    return (201, json_obj([("sha", Json::string(tree_sha))]).stringify())
  }

  // POST /git/commits
  if meth == "POST" && subpath == "/git/commits" {
    let parsed = @json.parse(body.unwrap_or("")) catch {
      _ => return (400, "{\"message\":\"Bad JSON\"}")
    }
    guard parsed is Object(obj) &&
      obj.get("tree") is Some(String(tree)) &&
      obj.get("message") is Some(String(message)) &&
      obj.get("parents") is Some(Array(raw_parents)) else {
      return (422, "{\"message\":\"Invalid commit\"}")
    }
    let parents : Array[String] = []
    for p in raw_parents {
      guard p is String(ps) else {
        return (422, "{\"message\":\"Invalid parent\"}")
      }
      parents.push(ps)
    }
    self.next_seq += 1L
    let commit_sha = @digest.sha256_hex(
      @utf8.encode("commit:\{self.next_seq}:\{tree}"),
    )[:40].to_owned()
    self.commits[commit_sha] = { tree, parents, message, }
    return (201, json_obj([("sha", Json::string(commit_sha))]).stringify())
  }

  // POST /git/refs (atomic create-if-absent)
  if meth == "POST" && subpath == "/git/refs" {
    if self.reject_pushes {
      return (422, "{\"message\":\"Reference update rejected\"}")
    }
    let parsed = @json.parse(body.unwrap_or("")) catch {
      _ => return (400, "{\"message\":\"Bad JSON\"}")
    }
    guard parsed is Object(obj) &&
      obj.get("ref") is Some(String(full_ref)) &&
      obj.get("sha") is Some(String(sha)) &&
      full_ref.has_prefix("refs/") else {
      return (422, "{\"message\":\"Invalid ref\"}")
    }
    let key = full_ref[5:].to_owned()
    if self.refs.contains(key) {
      return (422, "{\"message\":\"Reference already exists\"}")
    }
    self.refs[key] = sha
    return (
      201,
      json_obj([
        ("ref", Json::string(full_ref)),
        ("object", json_obj([("sha", Json::string(sha))])),
      ]).stringify(),
    )
  }

  // PATCH /git/refs/heads/<branch> (atomic fast-forward when force=false)
  if meth == "PATCH" && subpath.has_prefix("/git/refs/") {
    if self.reject_pushes {
      return (422, "{\"message\":\"Reference update rejected\"}")
    }
    let key = subpath[10:].to_owned()
    let parsed = @json.parse(body.unwrap_or("")) catch {
      _ => return (400, "{\"message\":\"Bad JSON\"}")
    }
    guard parsed is Object(obj) && obj.get("sha") is Some(String(sha)) else {
      return (422, "{\"message\":\"Invalid patch\"}")
    }
    let force = match obj.get("force") {
      Some(True) => true
      _ => false
    }
    guard self.refs.get(key) is Some(current) else {
      return (422, "{\"message\":\"Reference does not exist\"}")
    }
    if !force && !self.is_ancestor(current, sha) {
      return (422, "{\"message\":\"Update is not a fast forward\"}")
    }
    self.refs[key] = sha
    return (
      200,
      json_obj([
        ("ref", Json::string("refs/" + key)),
        ("object", json_obj([("sha", Json::string(sha))])),
      ]).stringify(),
    )
  }

  (404, "{\"message\":\"Not Found\"}")
}

///|
pub impl @github.HttpTransport for FakeGitHubServer with fn send(self, req) {
  let meth = match req.meth {
    Get => "GET"
    Post => "POST"
    Patch => "PATCH"
  }
  let mut auth : String? = None
  for pair in req.headers {
    if pair.0.to_lower() == "authorization" {
      auth = Some(pair.1)
    }
  }
  let (status, body) = self.handle(meth, req.url, auth, req.body)
  @github.HttpResponse(status~, body~)
}
