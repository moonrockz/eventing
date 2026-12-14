///|
/// Check each object before reading its body. All file names come from a
/// fixed namespace. Never interpret a remote path as a local file name.
let max_blob : Int32 = 8388608

///|
let max_total : Int32 = 33554432

///|
let max_files : Int32 = 1024

///|
#derive(ToJson, FromJson)
priv struct Manifest {
  format : Int32
  branch : String
  streams : Array[(String, String)]
  archives : Array[String]
}

///|
/// A pinned published view. A fresh offline journal has no commit.
pub struct Revision {
  priv tip : Oid?
  history : @journal.History
  archives : ReadOnlyArray[@archives.Archive]
}

///|
/// The Git commit that supplied this view, or None before publication.
pub fn Revision::commit_id(self : Revision) -> String? {
  self.tip.map(oid => oid.0)
}

///|
/// Resume one reader on this revision. Persist the new cursor only after
/// all returned entries have been applied.
pub fn Revision::scan(
  self : Revision,
  after~ : @journal.Cursor = @journal.Cursor::start(),
) -> (ReadOnlyArray[@journal.Entry], @journal.Cursor) raise @journal.JournalError {
  (self.history.since(after), self.history.cursor())
}

///|
fn archive_file(id : String) -> String {
  "a-" + id + ".json"
}

///|
fn Journal::files(
  self : Journal,
  revision : Revision,
) -> Map[String, String] raise {
  let files = Map([])
  let streams = []
  let archives = []
  for stream in revision.history.streams() {
    let file = @journal.file_name(stream)
    if files.contains(file) {
      raise GitError::InvalidObject("stream path collision")
    }
    let batches = revision.history
      .read(stream)
      .iter()
      .map(e => e.batch)
      .collect()
    files[file] = @journal.encode(batches)
    streams.push((stream.as_string(), revision.history.tail(stream).digest))
  }
  for record in revision.archives {
    let id = record.identity().hex()
    let file = archive_file(id)
    if files.contains(file) {
      raise GitError::InvalidObject("duplicate archive")
    }
    files[file] = record.encode()
    archives.push(id)
  }
  archives.sort()
  let manifest : Manifest = {
    format: 1,
    branch: self.branch.value,
    streams,
    archives,
  }
  files["manifest.json"] = ToJson::to_json(manifest).stringify()
  check_limits(files)
  files
}

///|
fn check_limits(
  files : Map[String, String],
) -> Unit raise @journal.JournalError {
  guard files.length() <= max_files else { raise LimitExceeded("tree entries") }
  let mut remaining = max_total
  for _, content in files {
    let size = @utf8.encode(content).length()
    guard size <= max_blob && size <= remaining else {
      raise LimitExceeded("journal size")
    }
    remaining -= size
  }
}

///|
async fn Journal::check_object(
  self : Journal,
  id : Oid,
  kind : String,
  limit : Int32,
) -> Int32 {
  guard self.git(["cat-file", "-t", id.0]) == kind else {
    raise GitError::InvalidObject(kind)
  }
  let raw = self.git(["cat-file", "-s", id.0])
  let size = @string.parse_int(raw) catch {
    _ => raise GitError::InvalidObject("object size")
  }
  guard size >= 0 && size <= limit else {
    raise @journal.JournalError::LimitExceeded(kind)
  }
  size
}

///|
async fn Journal::parents(self : Journal, tip : Oid) -> Oid? {
  ignore(self.check_object(tip, "commit", 65536))
  let line = self.git(["rev-list", "--parents", "-n", "1", tip.0])
  match line.split(" ").collect() {
    [_] => None
    [_, parent] => Some(oid(parent.to_owned()))
    _ => raise GitError::InvalidObject("merge commit")
  }
}

///|
async fn Journal::load_files(self : Journal, tip : Oid) -> Map[String, String] {
  let root = oid(self.git(["rev-parse", "--verify", tip.0 + "^{tree}"]))
  ignore(self.check_object(root, "tree", 131072))
  let listing = self.git(["ls-tree", "-z", root.0])
  let files = Map([])
  let mut remaining = max_total
  for line in listing.split("\u0000") {
    if line.is_empty() {
      continue
    }
    guard files.length() < max_files &&
      line.split_once("\t") is Some((head, path)) &&
      head.split(" ").collect() is ["100644", "blob", raw] &&
      path.length() <= 80 &&
      path.iter().all(c => c is ('a'..<='z' | '0'..<='9' | '-' | '.')) &&
      !files.contains(path.to_owned()) else {
      raise GitError::InvalidObject("tree entry")
    }
    let blob = oid(raw.to_owned())
    let size = self.check_object(blob, "blob", max_blob.min(remaining))
    remaining -= size
    let (status, content) = self.run(["cat-file", "blob", blob.0])
    guard status == 0 && @utf8.encode(content).length() == size else {
      raise GitError::InvalidObject("blob bytes")
    }
    files[path.to_owned()] = content
  }
  files
}

///|
/// Compare exact canonical trees after parsing, including unknown files,
/// the stream-to-path mapping, field order, identities and prefix digests.
async fn Journal::load_tree(self : Journal, tip : Oid?) -> Revision {
  guard tip is Some(id) else {
    return {
      tip: None,
      history: @journal.History::from_committed([]),
      archives: [],
    }
  }
  ignore(self.parents(id))
  let files = self.load_files(id)
  guard files.get("manifest.json") is Some(text) else {
    raise GitError::InvalidObject("missing manifest")
  }
  let manifest : Manifest = @json.from_json(@json.parse(text)) catch {
    _ => raise GitError::InvalidObject("manifest encoding")
  }
  guard manifest.format == 1 &&
    manifest.branch == self.branch.value &&
    manifest.streams.length() + manifest.archives.length() + 1 == files.length() else {
    raise GitError::InvalidObject("manifest format or journal")
  }
  let batches = []
  let seen = Map([])
  for pair in manifest.streams {
    let stream = @eventing.StreamId(pair.0)
    let name = @journal.file_name(stream)
    guard !seen.contains(name) && files.get(name) is Some(content) else {
      raise GitError::InvalidObject("stream file")
    }
    seen[name] = true
    let log = @journal.decode(content)
    guard !log.is_empty() && log.all(b => b.stream == stream) else {
      raise GitError::InvalidObject("stream identity")
    }
    batches.append(log)
  }
  let history = @journal.History::from_committed(batches)
  let archives = []
  for key in manifest.archives {
    let name = archive_file(key)
    guard !seen.contains(name) && files.get(name) is Some(content) else {
      raise GitError::InvalidObject("archive file")
    }
    seen[name] = true
    let record = @archives.decode(content)
    guard record.identity().hex() == key &&
      record.source().identity() == self.branch.value else {
      raise GitError::InvalidObject("archive identity")
    }
    ignore(
      record.restore(
        Some(history.archive_entries(record.stream(), record.through())),
      ),
    )
    archives.push(record)
  }
  let view : Revision = {
    tip,
    history,
    archives: ReadOnlyArray::from_array(archives),
  }
  for path, encoded in self.files(view) {
    guard files.get(path) == Some(encoded) else {
      raise GitError::InvalidObject("tree mismatch")
    }
  }
  view
}

///|
/// A published archive must actually be recoverable from its named ancestor.
/// Check a shared source only once and release each tree before opening the next.
async fn Journal::load(self : Journal, tip : Oid?) -> Revision {
  let view = self.load_tree(tip)
  let sources : Map[String, Array[@archives.Archive]] = Map([])
  for record in view.archives {
    let locator = record.source().locator()
    match sources.get(locator) {
      Some(group) => group.push(record)
      None => sources[locator] = [record]
    }
  }
  for locator, records in sources {
    let source = oid(locator)
    guard Some(source) != tip else {
      raise GitError::InvalidObject("archive source revision")
    }
    let original = self.load_tree(Some(source))
    self.require_extension(original, view)
    for record in records {
      ignore(
        record.restore(
          Some(
            original.history.archive_entries(record.stream(), record.through()),
          ),
        ),
      )
    }
  }
  view
}

///|
async fn Journal::require_extension(
  self : Journal,
  previous : Revision,
  next : Revision,
) -> Unit {
  guard previous.tip is Some(old) else { return }
  if previous.tip == next.tip {
    return
  }
  guard next.tip is Some(tip) else { raise GitError::HistoryReplaced }
  let (status, _) = self.run(["merge-base", "--is-ancestor", old.0, tip.0])
  guard status == 0 &&
    previous.archives.iter().all(a => next.archives.contains(a)) else {
    raise GitError::HistoryReplaced
  }
  ignore(next.history.since(previous.history.cursor()))
}
