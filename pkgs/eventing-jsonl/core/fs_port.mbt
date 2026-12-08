///|
/// Validated non-empty filesystem path passed to a `JsonlFileSystem`.
///
/// Rejects empty strings, leading or trailing whitespace, and ASCII control characters
/// (`< 0x20` or `0x7F`, including NUL).
#derive(Eq, Compare, Hash, Debug)
pub struct FsPath {
  priv value : String
}

///|
/// Parse raw path text into a validated `FsPath`.
pub fn FsPath::FsPath(raw : String) -> FsPath raise JsonlFsError {
  if raw.is_empty() {
    raise JsonlFsError::InvalidPath(raw~, reason="path cannot be empty")
  }
  let mut first_char : Char? = None
  let mut last_char : Char? = None
  for c in raw {
    if first_char is None {
      first_char = Some(c)
    }
    last_char = Some(c)
    if c.is_ascii_control() {
      raise JsonlFsError::InvalidPath(
        raw~,
        reason="path cannot contain ASCII control characters",
      )
    }
  }
  match (first_char, last_char) {
    (Some(first), Some(last)) =>
      if first.is_whitespace() || last.is_whitespace() {
        raise JsonlFsError::InvalidPath(
          raw~,
          reason="path cannot have leading or trailing whitespace",
        )
      }
    _ => ()
  }
  FsPath::{ value: raw, }
}

///|
/// Convert a validated `JsonlRootDir` into an `FsPath` without re-validating.
pub fn FsPath::from_root_dir(root : JsonlRootDir) -> FsPath {
  FsPath::{ value: root.as_string(), }
}

///|
/// Join a non-empty child segment onto this `FsPath` using `/`.
///
/// Rejects empty segments, whitespace-padded segments, control characters, and segments
/// containing `/` or `\`.
pub fn FsPath::join(
  self : FsPath,
  segment : String,
) -> FsPath raise JsonlFsError {
  if segment.is_empty() {
    raise JsonlFsError::InvalidPath(
      raw=segment,
      reason="path segment cannot be empty",
    )
  }
  for c in segment {
    if c == '/' || c == '\\' || c.is_ascii_control() {
      raise JsonlFsError::InvalidPath(
        raw=segment,
        reason="path segment cannot contain separators or control characters",
      )
    }
  }
  let base = self.value
  let joined = if base.has_suffix("/") || base.has_suffix("\\") {
    "\{base}\{segment}"
  } else {
    "\{base}/\{segment}"
  }
  FsPath(joined)
}

///|
/// Return the validated path string.
pub fn FsPath::as_string(self : FsPath) -> String {
  self.value
}

///|
pub impl Show for FsPath with fn output(self, logger) {
  logger.write_string(self.value)
}

///|
/// Validated non-negative 64-bit byte offset or file size (`>= 0L`).
#derive(Eq, Compare, Hash, Debug)
pub struct ByteOffset {
  priv value : Int64
}

///|
/// Parse a non-negative `Int64` into a `ByteOffset`.
pub fn ByteOffset::ByteOffset(value : Int64) -> ByteOffset raise JsonlFsError {
  if value < 0L {
    raise JsonlFsError::InvalidOffset(value~)
  }
  ByteOffset::{ value, }
}

///|
/// Return the zero byte offset (`0L`).
pub fn ByteOffset::zero() -> ByteOffset {
  ByteOffset::{ value: 0L, }
}

///|
/// Return the underlying non-negative `Int64` byte offset.
pub fn ByteOffset::as_int64(self : ByteOffset) -> Int64 {
  self.value
}

///|
/// Return a new `ByteOffset` advanced by a non-negative `ByteLength`.
pub fn ByteOffset::advance(self : ByteOffset, delta : ByteLength) -> ByteOffset {
  ByteOffset::{ value: self.value + delta.as_int32().to_int64(), }
}

///|
/// Validated non-negative 32-bit byte count (`>= 0`).
#derive(Eq, Compare, Hash, Debug)
pub struct ByteLength {
  priv value : Int32
}

///|
/// Parse a non-negative `Int32` into a `ByteLength`.
pub fn ByteLength::ByteLength(value : Int32) -> ByteLength raise JsonlFsError {
  if value < 0 {
    raise JsonlFsError::InvalidLength(value~)
  }
  ByteLength::{ value, }
}

///|
/// Return the underlying non-negative `Int32` byte count.
pub fn ByteLength::as_int32(self : ByteLength) -> Int32 {
  self.value
}

///|
/// Lock acquisition mode requested from a `JsonlFileSystem`.
#derive(Eq, Compare, Hash, Debug)
pub(all) enum LockMode {
  /// Shared reader lock allowing concurrent cross-process readers while blocking writers.
  Shared
  /// Exclusive writer lock serializing appends, manifest writes, checkpoints, snapshots, and recovery.
  Exclusive
}

///|
/// Typed failure raised by a `JsonlFileSystem` implementation or path/offset constructor.
#derive(Eq, Debug)
pub(all) suberror JsonlFsError {
  /// A requested file or directory does not exist.
  NotFound(path~ : FsPath)
  /// A supplied filesystem path or child segment violated `FsPath` rules.
  InvalidPath(raw~ : String, reason~ : String)
  /// A supplied byte offset or file size was negative.
  InvalidOffset(value~ : Int64)
  /// A supplied byte length was negative.
  InvalidLength(value~ : Int32)
  /// Lock acquisition did not succeed before the configured `LockTimeout` elapsed.
  LockTimeoutExceeded(lock_path~ : FsPath, timeout~ : LockTimeout)
  /// An underlying filesystem or I/O operation failed.
  IoFailure(operation~ : String, path~ : FsPath, reason~ : String)
}

///|
/// Open four-target filesystem port abstracting directory management, byte-range reads,
/// atomic appends, prefix repair, atomic file replacement, directory listing, and scoped locking.
///
/// Implementing this trait lets `JsonlStore[FS]` execute on all four MoonBit targets
/// (`wasm`, `wasm-gc`, `js`, `native`), including custom hosts or `InMemoryFileSystem`.
pub(open) trait JsonlFileSystem {
  /// Create `dir` and all missing parent directories idempotently.
  async fn mkdir_all(Self, FsPath) -> Unit raise JsonlFsError
  /// Return the current byte size of `path`, or `None` if `path` does not exist.
  async fn file_size(Self, FsPath) -> ByteOffset? raise JsonlFsError
  /// Read bytes from `path` starting at `offset` (up to `length` bytes when `Some`, or to EOF when `None`).
  async fn read_range(Self, FsPath, offset~ : ByteOffset, length~ : ByteLength?) -> Bytes raise JsonlFsError
  /// Append `data` to `path` (creating the file if absent) and flush per `sync`.
  async fn append_bytes(Self, FsPath, Bytes, sync~ : SyncPolicy) -> Unit raise JsonlFsError
  /// Atomically replace `path` with its intact `0..<valid_length` byte prefix and flush per `sync`.
  async fn repair_prefix(
    Self,
    FsPath,
    valid_length~ : ByteOffset,
    sync~ : SyncPolicy,
  ) -> Unit raise JsonlFsError
  /// Atomically write `data` to `path` (temp file, sync, and replace rename).
  async fn write_atomic(Self, FsPath, Bytes, sync~ : SyncPolicy) -> Unit raise JsonlFsError
  /// List sorted non-hidden file names directly inside `dir`; return `[]` if `dir` does not exist.
  async fn list_files(Self, FsPath) -> ReadOnlyArray[String] raise JsonlFsError
  /// Execute `body` while holding both the in-process gate and cross-process lock at `lock_path`
  /// in `mode` bounded by `timeout`, releasing both locks unconditionally via cancellation-safe cleanup.
  async fn with_lock(
    Self,
    FsPath,
    mode~ : LockMode,
    timeout~ : LockTimeout,
    stale_ttl~ : StaleLockTtl,
    body~ : async () -> Unit raise JsonlFsError,
  ) -> Unit raise JsonlFsError
  /// Execute `body` while holding only the in-process gate (without acquiring cross-process locks
  /// or applying `LockTimeout`), used by `JsonlStore::close` to drain active in-process operations.
  async fn with_in_process_gate(
    Self,
    body~ : async () -> Unit raise JsonlFsError,
  ) -> Unit raise JsonlFsError
}
