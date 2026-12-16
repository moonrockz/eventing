///|
priv struct CachedGitHubCommit {
  info : @journal.CommitInfo
  msg_bytes : Int32
  envelope_bytes : Int32
}

///|
/// Four-target `GitRemoteStore` backed by the GitHub Git Data REST API (`2022-11-28`)
/// over any `HttpTransport`. Caches verified immutable commits and blobs in memory so
/// offline `published()`, `pending()`, `preview()`, and `append()` succeed without
/// network access after the first sync.
pub struct GitHubRemoteStore {
  priv config : GitHubConfig
  priv transport : &HttpTransport
  priv commits : Map[@journal.Oid, CachedGitHubCommit]
  priv blobs : Map[@journal.Oid, String]
}

///|
/// Construct a `GitHubRemoteStore` from validated `config` and an explicit `transport`.
pub fn GitHubRemoteStore::GitHubRemoteStore(
  config~ : GitHubConfig,
  transport~ : &HttpTransport,
) -> GitHubRemoteStore {
  { config, transport, commits: Map([]), blobs: Map([]), }
}

///|
/// Return the validated `GitHubConfig`.
pub fn GitHubRemoteStore::config(self : GitHubRemoteStore) -> GitHubConfig {
  self.config
}

///|
fn GitHubRemoteStore::headers(
  self : GitHubRemoteStore,
  has_body : Bool,
) -> Array[(String, String)] {
  let out = [
    ("Accept", "application/vnd.github+json"),
    ("Authorization", self.config.token().authorization_header()),
    ("X-GitHub-Api-Version", "2022-11-28"),
    ("User-Agent", self.config.user_agent()),
  ]
  if has_body {
    out.push(("Content-Type", "application/json"))
  }
  out
}

///|
async fn GitHubRemoteStore::send(
  self : GitHubRemoteStore,
  op : String,
  meth : HttpMethod,
  suffix : String,
  body? : String,
) -> HttpResponse {
  let req = HttpRequest(
    meth~,
    url=self.config.repo_url(suffix),
    headers=self.headers(body is Some(_)),
    body?,
  )
  HttpTransport::send(self.transport, req) catch {
    @journal.GitError::CommandFailed(_, code) =>
      raise @journal.GitError::CommandFailed(op, code)
    _ => raise @journal.GitError::CommandFailed(op, -1)
  }
}

///|
fn parse_json_object(
  text : String,
  kind : String,
) -> Map[String, Json] raise @journal.GitError {
  let parsed = @json.parse(text) catch {
    _ => raise @journal.GitError::InvalidObject(kind)
  }
  match parsed {
    Object(map) => map
    _ => raise @journal.GitError::InvalidObject(kind)
  }
}

///|
fn json_string(
  map : Map[String, Json],
  key : String,
  kind : String,
) -> String raise @journal.GitError {
  match map.get(key) {
    Some(String(s)) => s
    _ => raise @journal.GitError::InvalidObject(kind)
  }
}

///|
fn json_object(
  map : Map[String, Json],
  key : String,
  kind : String,
) -> Map[String, Json] raise @journal.GitError {
  match map.get(key) {
    Some(Object(obj)) => obj
    _ => raise @journal.GitError::InvalidObject(kind)
  }
}

///|
fn json_int32(
  map : Map[String, Json],
  key : String,
  kind : String,
) -> Int32 raise @journal.GitError {
  match map.get(key) {
    Some(Number(n, ..)) => {
      if n != n || n < -2147483648.0 || n > 2147483647.0 {
        raise @journal.GitError::InvalidObject(kind)
      }
      let i = n.to_int()
      if i.to_double() != n {
        raise @journal.GitError::InvalidObject(kind)
      }
      i
    }
    _ => raise @journal.GitError::InvalidObject(kind)
  }
}

///|
fn strip_base64_newlines(raw : String) -> String {
  let out = StringBuilder()
  for c in raw {
    if c != '\n' && c != '\r' {
      out.write_char(c)
    }
  }
  out.to_string()
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn fetch_remote_tip(
  self,
  branch,
) {
  let resp = self.send(
    "fetch_remote_tip",
    Get,
    "/git/ref/heads/\{branch.as_string()}",
  )
  match resp.status {
    404 => None
    200 => {
      let root = parse_json_object(resp.body, "ref")
      let obj = json_object(root, "object", "ref")
      guard json_string(obj, "type", "ref") == "commit" else {
        raise @journal.GitError::InvalidObject("commit")
      }
      let sha = json_string(obj, "sha", "ref")
      Some(@journal.Oid(sha))
    }
    code => raise @journal.GitError::CommandFailed("fetch_remote_tip", code)
  }
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn read_commit(
  self,
  tip,
  max_commit_bytes~,
  max_tree_bytes~,
  max_files~,
) {
  let max_commit_envelope = if max_commit_bytes > 2147483647 / 4 {
    2147483647
  } else {
    max_commit_bytes * 4 + 4096
  }
  if self.commits.get(tip) is Some(cached) {
    guard cached.envelope_bytes <= max_commit_envelope &&
      cached.msg_bytes <= max_commit_bytes else {
      raise @journal.JournalError::LimitExceeded("commit")
    }
    guard cached.info.entries().length() <= max_files else {
      raise @journal.GitError::InvalidObject("tree entry")
    }
    let mut cached_tree_bytes = 0
    for entry in cached.info.entries() {
      let entry_bytes = 7 +
        @utf8.encode(entry.path()).length() +
        1 +
        entry.oid().as_string().length() / 2
      guard entry_bytes <= max_tree_bytes - cached_tree_bytes else {
        raise @journal.JournalError::LimitExceeded("tree")
      }
      cached_tree_bytes += entry_bytes
    }
    return cached.info
  }
  let commit_resp = self.send(
    "read_commit",
    Get,
    "/git/commits/\{tip.as_string()}",
  )
  guard commit_resp.status == 200 else {
    raise @journal.GitError::CommandFailed("read_commit", commit_resp.status)
  }
  // Bound the commit JSON envelope generously relative to max_commit_bytes (default 64 KiB)
  // while still rejecting oversized commit payloads before parsing.
  let commit_json_bytes = @utf8.encode(commit_resp.body).length()
  guard commit_json_bytes <= max_commit_envelope else {
    raise @journal.JournalError::LimitExceeded("commit")
  }
  let commit_obj = parse_json_object(commit_resp.body, "commit")
  let msg_bytes = match commit_obj.get("message") {
    Some(String(msg)) => {
      let len = @utf8.encode(msg).length()
      guard len <= max_commit_bytes else {
        raise @journal.JournalError::LimitExceeded("commit")
      }
      len
    }
    _ => 0
  }
  let tree_ref = json_object(commit_obj, "tree", "commit")
  let tree_oid = @journal.Oid(json_string(tree_ref, "sha", "tree"))
  let parent : @journal.Oid? = match commit_obj.get("parents") {
    Some(Array(parents)) =>
      match parents.length() {
        0 => None
        1 =>
          match parents[0] {
            Object(p) => Some(@journal.Oid(json_string(p, "sha", "parent")))
            _ => raise @journal.GitError::InvalidObject("parent")
          }
        _ => raise @journal.GitError::InvalidObject("merge commit")
      }
    _ => raise @journal.GitError::InvalidObject("commit")
  }

  let tree_resp = self.send(
    "read_tree",
    Get,
    "/git/trees/\{tree_oid.as_string()}",
  )
  guard tree_resp.status == 200 else {
    raise @journal.GitError::CommandFailed("read_tree", tree_resp.status)
  }
  let tree_obj = parse_json_object(tree_resp.body, "tree")
  if tree_obj.get("truncated") is Some(True) {
    raise @journal.JournalError::LimitExceeded("tree")
  }
  let items = match tree_obj.get("tree") {
    Some(Array(arr)) => arr
    _ => raise @journal.GitError::InvalidObject("tree")
  }
  guard items.length() <= max_files else {
    raise @journal.GitError::InvalidObject("tree entry")
  }
  let entries : Array[@journal.TreeEntry] = []
  let mut tree_bytes = 0
  for item in items {
    let entry_obj = match item {
      Object(obj) => obj
      _ => raise @journal.GitError::InvalidObject("tree entry")
    }
    let mode = json_string(entry_obj, "mode", "tree entry")
    let kind = json_string(entry_obj, "type", "tree entry")
    guard mode == "100644" && kind == "blob" else {
      raise @journal.GitError::InvalidObject("tree entry")
    }
    let path = json_string(entry_obj, "path", "tree entry")
    let blob_oid = @journal.Oid(json_string(entry_obj, "sha", "tree entry"))
    let size = json_int32(entry_obj, "size", "tree entry")
    let entry_bytes = 7 +
      @utf8.encode(path).length() +
      1 +
      blob_oid.as_string().length() / 2
    guard entry_bytes <= max_tree_bytes - tree_bytes else {
      raise @journal.JournalError::LimitExceeded("tree")
    }
    tree_bytes += entry_bytes
    entries.push(@journal.TreeEntry(path~, oid=blob_oid, size~))
  }
  let info = @journal.CommitInfo(oid=tip, parent~, entries~)
  self.commits[tip] = { info, msg_bytes, envelope_bytes: commit_json_bytes, }
  info
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn read_blob(
  self,
  oid,
  max_bytes~,
) {
  if self.blobs.get(oid) is Some(cached) {
    guard @utf8.encode(cached).length() <= max_bytes else {
      raise @journal.JournalError::LimitExceeded("blob")
    }
    return cached
  }
  let resp = self.send("read_blob", Get, "/git/blobs/\{oid.as_string()}")
  guard resp.status == 200 else {
    raise @journal.GitError::CommandFailed("read_blob", resp.status)
  }
  // Bound raw base64 JSON envelope before parsing (base64 expands by 4/3 plus line wraps).
  let max_envelope = if max_bytes > 1073741823 {
    2147483647
  } else {
    max_bytes + max_bytes / 2 + 65536
  }
  guard @utf8.encode(resp.body).length() <= max_envelope else {
    raise @journal.JournalError::LimitExceeded("blob")
  }
  let obj = parse_json_object(resp.body, "blob")
  let declared_size = json_int32(obj, "size", "blob")
  guard declared_size >= 0 && declared_size <= max_bytes else {
    raise @journal.JournalError::LimitExceeded("blob")
  }
  let encoding = json_string(obj, "encoding", "blob")
  guard encoding == "base64" else {
    raise @journal.GitError::InvalidObject("blob encoding")
  }
  let content_b64 = strip_base64_newlines(json_string(obj, "content", "blob"))
  let raw_bytes = @base64.decode(content_b64) catch {
    _ => raise @journal.GitError::InvalidObject("blob encoding")
  }
  guard raw_bytes.length() == declared_size && raw_bytes.length() <= max_bytes else {
    raise @journal.GitError::InvalidObject("blob bytes")
  }
  let content = @utf8.decode(raw_bytes) catch {
    _ => raise @journal.GitError::InvalidObject("blob encoding")
  }
  self.blobs[oid] = content
  content
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn is_ancestor(
  self,
  older~,
  newer~,
) {
  if older == newer {
    return true
  }
  let resp = self.send(
    "is_ancestor",
    Get,
    "/compare/\{older.as_string()}...\{newer.as_string()}",
  )
  match resp.status {
    404 => false
    200 => {
      let obj = parse_json_object(resp.body, "compare")
      match json_string(obj, "status", "compare") {
        "ahead" | "identical" => true
        "behind" | "diverged" => false
        _ => raise @journal.GitError::InvalidObject("compare status")
      }
    }
    code => raise @journal.GitError::CommandFailed("is_ancestor", code)
  }
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn create_commit(
  self,
  files~,
  parent~,
) {
  let paths = files.keys().collect()
  paths.sort()
  let tree_entries : Array[Json] = []
  for path in paths {
    let entry : Map[String, Json] = Map([])
    entry["path"] = Json::string(path)
    entry["mode"] = Json::string("100644")
    entry["type"] = Json::string("blob")
    entry["content"] = Json::string(files[path])
    tree_entries.push(Json::object(entry))
  }
  let tree_req : Map[String, Json] = Map([])
  tree_req["tree"] = Json::array(tree_entries)
  let tree_resp = self.send(
    "create_tree",
    Post,
    "/git/trees",
    body=Json::object(tree_req).stringify(),
  )
  guard tree_resp.status == 201 else {
    raise @journal.GitError::CommandFailed("create_tree", tree_resp.status)
  }
  let tree_obj = parse_json_object(tree_resp.body, "tree")
  let tree_oid = @journal.Oid(json_string(tree_obj, "sha", "tree"))

  let parents_json : Array[Json] = match parent {
    Some(p) => [Json::string(p.as_string())]
    None => []
  }
  let commit_req : Map[String, Json] = Map([])
  commit_req["message"] = Json::string("journal update")
  commit_req["tree"] = Json::string(tree_oid.as_string())
  commit_req["parents"] = Json::array(parents_json)
  let commit_resp = self.send(
    "create_commit",
    Post,
    "/git/commits",
    body=Json::object(commit_req).stringify(),
  )
  guard commit_resp.status == 201 else {
    raise @journal.GitError::CommandFailed("create_commit", commit_resp.status)
  }
  let commit_obj = parse_json_object(commit_resp.body, "commit")
  @journal.Oid(json_string(commit_obj, "sha", "commit"))
}

///|
pub impl @journal.GitRemoteStore for GitHubRemoteStore with fn cas_push(
  self,
  branch,
  tip~,
  expected~,
) {
  match expected {
    None => {
      let req : Map[String, Json] = Map([])
      req["ref"] = Json::string(branch.remote_ref())
      req["sha"] = Json::string(tip.as_string())
      let resp = self.send(
        "cas_push",
        Post,
        "/git/refs",
        body=Json::object(req).stringify(),
      )
      match resp.status {
        201 => true
        422 | 409 => false
        code => raise @journal.GitError::CommandFailed("cas_push", code)
      }
    }
    Some(_) => {
      let req : Map[String, Json] = Map([])
      req["sha"] = Json::string(tip.as_string())
      req["force"] = Json::boolean(false)
      let resp = self.send(
        "cas_push",
        Patch,
        "/git/refs/heads/\{branch.as_string()}",
        body=Json::object(req).stringify(),
      )
      match resp.status {
        200 => true
        422 | 409 => false
        code => raise @journal.GitError::CommandFailed("cas_push", code)
      }
    }
  }
}
