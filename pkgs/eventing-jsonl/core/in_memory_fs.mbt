///|
fn normalize_mem_path(path : String) -> String {
  let sb = StringBuilder()
  let mut prev_slash = false
  for c in path {
    let ch = if c == '\\' { '/' } else { c }
    if ch == '/' {
      if !prev_slash {
        sb.write_char('/')
        prev_slash = true
      }
    } else {
      sb.write_char(ch)
      prev_slash = false
    }
  }
  let s = sb.to_string()
  if s.length() > 1 && s.has_suffix("/") {
    s[:s.length() - 1].to_owned()
  } else {
    s
  }
}

///|
/// Deterministic four-target in-memory `JsonlFileSystem` implementation for testing,
/// conformance execution on `wasm-gc`, and fault injection (torn tails, corruption, lock timeouts).
///
/// Multiple `JsonlStore` handles sharing the same `InMemoryFileSystem` instance observe each
/// other's writes across handles just like separate OS processes sharing a directory.
pub struct InMemoryFileSystem {
  priv files : Map[String, Bytes]
  priv dirs : Map[String, Unit]
  priv mut force_lock_timeout : Bool
  priv mut read_range_calls : Int32
  priv mut repair_calls : Int32
}

///|
/// Construct an empty `InMemoryFileSystem`.
pub fn InMemoryFileSystem::InMemoryFileSystem() -> InMemoryFileSystem {
  InMemoryFileSystem::{
    files: Map([]),
    dirs: Map([]),
    force_lock_timeout: false,
    read_range_calls: 0,
    repair_calls: 0,
  }
}

///|
/// Configure whether subsequent `with_lock` calls fail with `JsonlFsError::LockTimeoutExceeded`.
pub fn InMemoryFileSystem::set_force_lock_timeout(
  self : InMemoryFileSystem,
  enabled : Bool,
) -> Unit {
  self.force_lock_timeout = enabled
}

///|
/// Return the total number of `read_range` calls performed against this filesystem.
pub fn InMemoryFileSystem::read_range_calls(self : InMemoryFileSystem) -> Int32 {
  self.read_range_calls
}

///|
/// Return the total number of `repair_prefix` calls performed against this filesystem.
pub fn InMemoryFileSystem::repair_calls(self : InMemoryFileSystem) -> Int32 {
  self.repair_calls
}

///|
/// Directly inject raw bytes at `path` (for simulating torn tails, corruption, or external writes).
pub fn InMemoryFileSystem::inject_raw_file(
  self : InMemoryFileSystem,
  path : String,
  bytes : Bytes,
) -> Unit {
  let norm = normalize_mem_path(path)
  self.files[norm] = bytes
}

///|
/// Directly append raw bytes to `path` (for simulating torn tails or external process appends).
pub fn InMemoryFileSystem::inject_raw_append(
  self : InMemoryFileSystem,
  path : String,
  bytes : Bytes,
) -> Unit {
  let norm = normalize_mem_path(path)
  let existing = self.files.get(norm).unwrap_or(b"")
  let buf = Buffer()
  buf.write_bytesview(existing)
  buf.write_bytesview(bytes)
  self.files[norm] = buf.to_bytes()
}

///|
/// Read raw bytes stored at `path`, or `None` if absent.
pub fn InMemoryFileSystem::raw_file(
  self : InMemoryFileSystem,
  path : String,
) -> Bytes? {
  self.files.get(normalize_mem_path(path))
}

///|
/// Return all file paths currently stored in this in-memory filesystem in sorted order.
pub fn InMemoryFileSystem::all_file_paths(
  self : InMemoryFileSystem,
) -> ReadOnlyArray[String] {
  let paths : Array[String] = []
  for k, _ in self.files {
    paths.push(k)
  }
  paths.sort()
  ReadOnlyArray::from_array(paths)
}

///|
/// Return whether `path` was created as a directory in this in-memory filesystem.
pub fn InMemoryFileSystem::has_dir(
  self : InMemoryFileSystem,
  path : String,
) -> Bool {
  self.dirs.contains(normalize_mem_path(path))
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn mkdir_all(self, dir) {
  self.dirs[normalize_mem_path(dir.as_string())] = ()
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn file_size(self, path) {
  match self.files.get(normalize_mem_path(path.as_string())) {
    Some(bytes) => Some(ByteOffset(bytes.length().to_int64()))
    None => None
  }
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn read_range(
  self,
  path,
  offset~,
  length~,
) {
  self.read_range_calls += 1
  let norm = normalize_mem_path(path.as_string())
  guard self.files.get(norm) is Some(bytes) else {
    raise JsonlFsError::NotFound(path~)
  }
  let raw_offset = offset.as_int64()
  let total = bytes.length().to_int64()
  if raw_offset > total {
    raise JsonlFsError::IoFailure(
      operation="read_range",
      path~,
      reason="offset \{raw_offset} out of bounds for file size \{total}",
    )
  }
  let start = raw_offset.to_int()
  let end = match length {
    Some(len) => {
      let remaining = bytes.length() - start
      let want = len.as_int32()
      if want < remaining {
        start + want
      } else {
        bytes.length()
      }
    }
    None => bytes.length()
  }
  let buf = Buffer()
  buf.write_bytesview(bytes[start:end])
  buf.to_bytes()
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn append_bytes(
  self,
  path,
  data,
  sync~,
) {
  ignore(sync)
  let norm = normalize_mem_path(path.as_string())
  let existing = self.files.get(norm).unwrap_or(b"")
  let buf = Buffer()
  buf.write_bytesview(existing)
  buf.write_bytesview(data)
  self.files[norm] = buf.to_bytes()
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn repair_prefix(
  self,
  path,
  valid_length~,
  sync~,
) {
  ignore(sync)
  self.repair_calls += 1
  let norm = normalize_mem_path(path.as_string())
  guard self.files.get(norm) is Some(bytes) else {
    raise JsonlFsError::NotFound(path~)
  }
  let raw_valid = valid_length.as_int64()
  let total = bytes.length().to_int64()
  if raw_valid > total {
    raise JsonlFsError::IoFailure(
      operation="repair_prefix",
      path~,
      reason="valid_length \{raw_valid} out of bounds for file size \{total}",
    )
  }
  let buf = Buffer()
  buf.write_bytesview(bytes[:raw_valid.to_int()])
  self.files[norm] = buf.to_bytes()
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn write_atomic(
  self,
  path,
  data,
  sync~,
) {
  ignore(sync)
  let norm = normalize_mem_path(path.as_string())
  self.files[norm] = data
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn list_files(self, dir) {
  let norm_dir = normalize_mem_path(dir.as_string())
  let prefix = if norm_dir == "/" { "/" } else { "\{norm_dir}/" }
  let out : Array[String] = []
  for file_path, _ in self.files {
    if file_path.has_prefix(prefix) {
      let rest = file_path[prefix.length():].to_owned()
      if !rest.is_empty() && !rest.contains("/") && !rest.has_prefix(".") {
        out.push(rest)
      }
    }
  }
  out.sort()
  ReadOnlyArray::from_array(out)
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn with_lock(
  self,
  lock_path,
  mode~,
  timeout~,
  stale_ttl~,
  body~,
) {
  ignore(mode)
  ignore(stale_ttl)
  if self.force_lock_timeout {
    raise JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
  }
  body()
}

///|
pub impl JsonlFileSystem for InMemoryFileSystem with fn with_in_process_gate(
  self,
  body~,
) {
  ignore(self)
  body()
}
