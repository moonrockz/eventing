///|
async fn queue_fs_mkdir_all(dir : String) -> Unit {
  @fs.mkdir(dir, recursive=true, allow_exist=true) catch {
    _ => raise GitError::CommandFailed("queue_mkdir", 1)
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
async fn queue_fs_acquire_lock(lock_path : String) -> Unit {
  for attempt in 0..<50 {
    let created = try {
      let f = @fs.open(
        lock_path,
        mode=WriteOnly,
        create_mode=CreateNew,
        sync=NoSync,
      )
      f.close()
      true
    } catch {
      @os_error.OSError(_) as err if err.is_EEXIST() => false
      _ => raise GitError::CommandFailed("queue_lock", 1)
    }
    if created {
      return
    }
    if attempt == 49 {
      raise GitError::LocalContention
    }
    @async.sleep(10)
  }
}

///|
async fn queue_fs_release_lock(lock_path : String) -> Unit nocancel {
  @async.protect_from_cancel(() => @fs.remove(lock_path) catch { _ => () }) catch {
    _ => ()
  }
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
