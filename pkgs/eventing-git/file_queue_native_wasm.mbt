///|
let queue_lock_protocol : String = "os-flock"

///|
let queue_in_process_gate : @async.Mutex = @async.Mutex()

///|
async fn queue_fs_mkdir_all(dir : String) -> Unit {
  @fs.mkdir(dir, recursive=true, allow_exist=true) catch {
    _ => raise GitError::CommandFailed("queue_mkdir", 1)
  }
}

///|
async fn queue_fs_create_exclusive(path : String, content : String) -> Bool {
  try {
    let file = @fs.open(path, mode=WriteOnly, create_mode=CreateNew, sync=Full)
    defer file.close()
    file.write(content)
    true
  } catch {
    @os_error.OSError(_) as err if err.is_EEXIST() => false
    _ => raise GitError::CommandFailed("queue_marker", 1)
  }
}

///|
async fn queue_fs_read(path : String) -> String? {
  let exists = @fs.exists(path) catch {
    _ => raise GitError::CommandFailed("queue_read", 1)
  }
  if !exists {
    return None
  }
  let data = @fs.read_file(path) catch {
    @os_error.OSError(_) as err if err.is_ENOENT() => return None
    _ => raise GitError::CommandFailed("queue_read", 1)
  }
  Some(data.text())
}

///|
/// Acquire in-process `@async.Mutex` + OS-level process-scoped advisory `File::lock(Exclusive)`
/// on persistent never-unlinked `lock_path`. Because the OS kernel automatically releases
/// `File::lock` on process exit or crash, abandoned lockfiles never wedge recovery.
async fn[T] queue_fs_with_lock(
  lock_path : String,
  body : async (async (String, String, String) -> Unit) -> T,
) -> T {
  let acquired_gate = @async.with_timeout_opt(2000, () => {
    queue_in_process_gate.acquire()
  }) catch {
    _ => raise GitError::CommandFailed("queue_lock", 1)
  }
  guard acquired_gate is Some(_) else { raise GitError::LocalContention }
  defer queue_in_process_gate.release()

  let lock_file = @fs.open(lock_path, mode=ReadWrite, create_mode=OpenOrCreate) catch {
    _ => raise GitError::CommandFailed("queue_lock", 1)
  }
  defer lock_file.close()

  let locked = @async.with_timeout_opt(2000, () => lock_file.lock(Exclusive)) catch {
    _ => raise GitError::CommandFailed("queue_lock", 1)
  }
  guard locked is Some(_) else { raise GitError::LocalContention }
  defer lock_file.unlock()

  body(queue_fs_write_atomic)
}

///|
async fn queue_fs_write_atomic(
  tmp_path : String,
  dest_path : String,
  content : String,
) -> Unit {
  let mut committed = false
  errdefer (if !committed {
    @async.protect_from_cancel(() => @fs.remove(tmp_path) catch { _ => () }) catch {
      _ => ()
    }
  })
  {
    let file = @fs.open(
      tmp_path,
      mode=WriteOnly,
      create_mode=CreateOrTruncate,
      sync=Full,
    ) catch {
      _ => raise GitError::CommandFailed("queue_write", 1)
    }
    defer file.close()
    file.write(content) catch {
      _ => raise GitError::CommandFailed("queue_write", 1)
    }
  }
  @fs.rename(tmp_path, dest_path, replace=true) catch {
    _ => raise GitError::CommandFailed("queue_rename", 1)
  }
  committed = true
}
