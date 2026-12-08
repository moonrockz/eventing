///|
/// Streaming chunk size in bytes (64 KiB) for range reads and torn-tail atomic prefix repair.
let io_chunk_size : Int32 = 65_536

///|
fn map_os_io_err(
  operation : String,
  path : @core.FsPath,
  err : Error,
) -> @core.JsonlFsError {
  match err {
    @os_error.OSError(_) as os_err if os_err.is_ENOENT() =>
      @core.JsonlFsError::NotFound(path~)
    other =>
      @core.JsonlFsError::IoFailure(operation~, path~, reason=other.to_string())
  }
}

///|
async fn sync_os_file(
  file : @fs.File,
  path : @core.FsPath,
  sync : @core.SyncPolicy,
) -> Unit raise @core.JsonlFsError {
  match sync {
    @core.SyncPolicy::NoSync => ()
    @core.SyncPolicy::Data =>
      file.sync(only_data=true) catch {
        err => raise map_os_io_err("sync(data)", path, err)
      }
    @core.SyncPolicy::Full =>
      file.sync(only_data=false) catch {
        err => raise map_os_io_err("sync(full)", path, err)
      }
  }
}

///|
fn to_fs_lock(mode : @core.LockMode) -> @fs.Lock {
  match mode {
    @core.LockMode::Shared => @fs.Lock::Shared
    @core.LockMode::Exclusive => @fs.Lock::Exclusive
  }
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn mkdir_all(_self, dir) {
  @fs.mkdir(dir.as_string(), recursive=true, allow_exist=true) catch {
    err => raise map_os_io_err("mkdir_all", dir, err)
  }
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn file_size(_self, path) {
  let raw_path = path.as_string()
  let exists = @fs.exists(raw_path) catch {
    err => raise map_os_io_err("exists", path, err)
  }
  if !exists {
    return None
  }
  let size = @fs.file_size(raw_path) catch {
    @os_error.OSError(_) as os_err if os_err.is_ENOENT() => return None
    err => raise map_os_io_err("file_size", path, err)
  }
  Some(@core.ByteOffset(size))
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn read_range(
  _self,
  path,
  offset~,
  length~,
) {
  let file = @fs.open(path.as_string(), mode=ReadOnly, create_mode=OpenExisting) catch {
    err => raise map_os_io_err("open(read_range)", path, err)
  }
  defer file.close()
  let total = file.size() catch {
    err => raise map_os_io_err("size(read_range)", path, err)
  }
  let raw_offset = offset.as_int64()
  if raw_offset > total {
    raise @core.JsonlFsError::IoFailure(
      operation="read_range",
      path~,
      reason="offset \{raw_offset} out of bounds for file size \{total}",
    )
  }
  let remaining_total = total - raw_offset
  let mut to_read : Int64 = match length {
    Some(len) => {
      let len_64 = len.as_int32().to_int64()
      if len_64 < remaining_total {
        len_64
      } else {
        remaining_total
      }
    }
    None => remaining_total
  }
  if to_read == 0L {
    return b""
  }
  let out = Buffer()
  let chunk_buf = FixedArray::make(io_chunk_size, b'\x00')
  let mut pos = raw_offset
  while to_read > 0L {
    let want = if to_read < io_chunk_size.to_int64() {
      to_read.to_int()
    } else {
      io_chunk_size
    }
    let n = file.read_at(chunk_buf, position=pos, offset=0, len=want) catch {
      err => raise map_os_io_err("read_at", path, err)
    }
    if n <= 0 {
      break
    }
    let slice = Bytes::from_iter(chunk_buf[:n].iter())
    out.write_bytesview(slice)
    pos += n.to_int64()
    to_read -= n.to_int64()
  }
  out.to_bytes()
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn append_bytes(
  _self,
  path,
  data,
  sync~,
) {
  let file = @fs.open(
    path.as_string(),
    mode=WriteOnly,
    append=true,
    create_mode=OpenOrCreate,
    sync=NoSync,
  ) catch {
    err => raise map_os_io_err("open(append)", path, err)
  }
  defer file.close()
  file.write(data) catch {
    err => raise map_os_io_err("write(append)", path, err)
  }
  sync_os_file(file, path, sync)
}

///|
/// Stream `0..<valid_length` in 64 KiB chunks into a sibling temp file, sync, close both
/// handles before renaming (for Windows compatibility), and atomically replace `path`.
pub impl @core.JsonlFileSystem for OsFileSystem with fn repair_prefix(
  self,
  path,
  valid_length~,
  sync~,
) {
  let seq = self.next_tmp_suffix()
  let raw_path = path.as_string()
  let tmp_path = @core.FsPath("\{raw_path}.recover.\{seq}.tmp")
  let tmp_raw = tmp_path.as_string()
  let mut succeeded = false
  errdefer (if !succeeded {
    @async.protect_from_cancel(() => {
      @fs.remove(tmp_raw, allow_missing=true) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    }
  })
  {
    let src = @fs.open(raw_path, mode=ReadOnly, create_mode=OpenExisting) catch {
      err => raise map_os_io_err("open(repair_src)", path, err)
    }
    defer src.close()
    let total = src.size() catch {
      err => raise map_os_io_err("size(repair_src)", path, err)
    }
    let raw_valid = valid_length.as_int64()
    if raw_valid > total {
      raise @core.JsonlFsError::IoFailure(
        operation="repair_prefix",
        path~,
        reason="valid_length \{raw_valid} out of bounds for file size \{total}",
      )
    }
    let dst = @fs.open(
      tmp_raw,
      mode=WriteOnly,
      create_mode=CreateOrTruncate,
      sync=NoSync,
    ) catch {
      err => raise map_os_io_err("open(repair_tmp)", tmp_path, err)
    }
    defer dst.close()
    let chunk_buf = FixedArray::make(io_chunk_size, b'\x00')
    let mut pos = 0L
    let mut remaining = raw_valid
    while remaining > 0L {
      let want = if remaining < io_chunk_size.to_int64() {
        remaining.to_int()
      } else {
        io_chunk_size
      }
      let n = src.read_at(chunk_buf, position=pos, offset=0, len=want) catch {
        err => raise map_os_io_err("read_at(repair)", path, err)
      }
      if n <= 0 {
        raise @core.JsonlFsError::IoFailure(
          operation="repair_prefix",
          path~,
          reason="unexpected EOF while copying valid prefix at byte \{pos}",
        )
      }
      let slice = Bytes::from_iter(chunk_buf[:n].iter())
      dst.write(slice) catch {
        err => raise map_os_io_err("write(repair_tmp)", tmp_path, err)
      }
      pos += n.to_int64()
      remaining -= n.to_int64()
    }
    sync_os_file(dst, tmp_path, sync)
  }
  @fs.rename(tmp_raw, raw_path, replace=true) catch {
    err => raise map_os_io_err("rename(repair)", path, err)
  }
  succeeded = true
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn write_atomic(
  self,
  path,
  data,
  sync~,
) {
  let seq = self.next_tmp_suffix()
  let raw_path = path.as_string()
  let tmp_path = @core.FsPath("\{raw_path}.tmp.\{seq}")
  let tmp_raw = tmp_path.as_string()
  let mut succeeded = false
  errdefer (if !succeeded {
    @async.protect_from_cancel(() => {
      @fs.remove(tmp_raw, allow_missing=true) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    }
  })
  {
    let file = @fs.open(
      tmp_raw,
      mode=WriteOnly,
      create_mode=CreateOrTruncate,
      sync=NoSync,
    ) catch {
      err => raise map_os_io_err("open(write_atomic)", tmp_path, err)
    }
    defer file.close()
    file.write(data) catch {
      err => raise map_os_io_err("write(write_atomic)", tmp_path, err)
    }
    sync_os_file(file, tmp_path, sync)
  }
  @fs.rename(tmp_raw, raw_path, replace=true) catch {
    err => raise map_os_io_err("rename(write_atomic)", path, err)
  }
  succeeded = true
}

///|
pub impl @core.JsonlFileSystem for OsFileSystem with fn list_files(_self, dir) {
  let raw_dir = dir.as_string()
  let exists = @fs.exists(raw_dir) catch {
    err => raise map_os_io_err("exists(list_files)", dir, err)
  }
  if !exists {
    return []
  }
  let names = @fs.readdir(
    raw_dir,
    include_hidden=false,
    include_special=false,
    sort=true,
  ) catch {
    @os_error.OSError(_) as os_err if os_err.is_ENOENT() => return []
    err => raise map_os_io_err("readdir", dir, err)
  }
  ReadOnlyArray::from_array(names)
}

///|
/// Acquire Tier 1 in-process `@async.Mutex` and Tier 2 OS advisory `File::lock` on persistent
/// never-unlinked `lock_path`, bounded by `timeout`, and release both unconditionally in `defer`.
pub impl @core.JsonlFileSystem for OsFileSystem with fn with_lock(
  self,
  lock_path,
  mode~,
  timeout~,
  stale_ttl~,
  body~,
) {
  ignore(stale_ttl)
  let timeout_ms = timeout.millis()
  let start_ms = @async.now()
  if timeout_ms == 0 {
    if !self.gate.try_acquire() {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  } else {
    let acquired_gate = @async.with_timeout_opt(timeout_ms, () => {
      self.gate.acquire()
    }) catch {
      err => raise map_os_io_err("acquire_gate", lock_path, err)
    }
    guard acquired_gate is Some(_) else {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  }
  defer self.gate.release()

  let lock_file = @fs.open(
    lock_path.as_string(),
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  ) catch {
    err => raise map_os_io_err("open(lock)", lock_path, err)
  }
  defer lock_file.close()

  let fs_lock_kind = to_fs_lock(mode)
  if timeout_ms == 0 {
    let ok = lock_file.try_lock(fs_lock_kind) catch {
      err => raise map_os_io_err("try_lock", lock_path, err)
    }
    if !ok {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  } else {
    let elapsed = (@async.now() - start_ms).to_int()
    let remaining = if timeout_ms - elapsed > 0 {
      timeout_ms - elapsed
    } else {
      1
    }
    let locked = @async.with_timeout_opt(remaining, () => {
      lock_file.lock(fs_lock_kind)
    }) catch {
      err => raise map_os_io_err("lock", lock_path, err)
    }
    guard locked is Some(_) else {
      raise @core.JsonlFsError::LockTimeoutExceeded(lock_path~, timeout~)
    }
  }
  defer lock_file.unlock()

  body()
}

///|
/// Execute `body` while holding only the in-process `@async.Mutex` gate (no timeout, no OS flock).
pub impl @core.JsonlFileSystem for OsFileSystem with fn with_in_process_gate(
  self,
  body~,
) {
  self.gate.acquire()
  defer self.gate.release()
  body()
}
