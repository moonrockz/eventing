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
/// Typed failure raised by a `JsonlFileSystem` implementation.
#derive(Eq, Debug)
pub(all) suberror JsonlFsError {
  /// A requested file or directory does not exist.
  NotFound(path~ : String)
  /// Lock acquisition did not succeed before the configured `LockTimeout` elapsed.
  LockTimeoutExceeded(lock_path~ : String, timeout_ms~ : Int32)
  /// An underlying filesystem or I/O operation failed.
  IoFailure(operation~ : String, path~ : String, reason~ : String)
}

///|
/// Active lock handle returned by `JsonlFileSystem::acquire_lock`.
///
/// Calling `release()` unlocks the underlying resource idempotently.
pub struct FsLockGuard {
  priv release_fn : async () -> Unit raise JsonlFsError
  priv mut released : Bool
}

///|
/// Construct a `FsLockGuard` wrapping an async `release` callback.
pub fn FsLockGuard::FsLockGuard(
  release~ : async () -> Unit raise JsonlFsError,
) -> FsLockGuard {
  FsLockGuard::{ release_fn: release, released: false, }
}

///|
/// Release this lock idempotently.
pub async fn FsLockGuard::release(
  self : FsLockGuard,
) -> Unit raise JsonlFsError {
  if !self.released {
    self.released = true
    (self.release_fn)()
  }
}

///|
/// Open four-target filesystem port abstracting directory management, byte-range reads,
/// atomic appends, prefix repair, atomic file replacement, directory listing, and scoped locking.
///
/// Implementing this trait lets `JsonlStore[FS]` execute on all four MoonBit targets
/// (`wasm`, `wasm-gc`, `js`, `native`), including custom hosts or `InMemoryFileSystem`.
pub(open) trait JsonlFileSystem {
  /// Create `dir` and all missing parent directories idempotently.
  async fn mkdir_all(Self, String) -> Unit raise JsonlFsError
  /// Return the current byte size of `path`, or `None` if `path` does not exist.
  async fn file_size(Self, String) -> Int64? raise JsonlFsError
  /// Read bytes from `path` starting at `offset` (up to `length` bytes when `Some`, or to EOF when `None`).
  async fn read_range(Self, String, offset~ : Int64, length~ : Int32?) -> Bytes raise JsonlFsError
  /// Append `data` to `path` (creating the file if absent) and flush per `sync`.
  async fn append_bytes(Self, String, Bytes, sync~ : SyncPolicy) -> Unit raise JsonlFsError
  /// Atomically replace `path` with its intact `0..<valid_length` byte prefix and flush per `sync`.
  async fn repair_prefix(
    Self,
    String,
    valid_length~ : Int64,
    sync~ : SyncPolicy,
  ) -> Unit raise JsonlFsError
  /// Atomically write `data` to `path` (temp file, sync, and replace rename).
  async fn write_atomic(Self, String, Bytes, sync~ : SyncPolicy) -> Unit raise JsonlFsError
  /// List sorted file names directly inside `dir`; return `[]` if `dir` does not exist.
  async fn list_files(Self, String) -> ReadOnlyArray[String] raise JsonlFsError
  /// Acquire in-process and cross-process lock at `lock_path` in `mode` bounded by `timeout`.
  async fn acquire_lock(
    Self,
    String,
    mode~ : LockMode,
    timeout~ : LockTimeout,
    stale_ttl~ : StaleLockTtl,
  ) -> FsLockGuard raise JsonlFsError
}
