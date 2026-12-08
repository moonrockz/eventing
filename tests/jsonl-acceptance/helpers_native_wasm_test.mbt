///|
async fn acc_mkdtemp(prefix : String) -> String {
  @fs.tmpdir(prefix~)
}

///|
async fn acc_rmrf(dir : String) -> Unit {
  @fs.rmdir(dir, recursive=true) catch {
    _ => ()
  }
}

///|
async fn acc_file_size(path : String) -> Int64 {
  @fs.file_size(path)
}

///|
async fn acc_append_raw(path : String, data : Bytes) -> Unit {
  @fs.write_file(path, data, create_mode=OpenOrCreate, append=true)
}

///|
async fn acc_write_raw(path : String, data : Bytes) -> Unit {
  @fs.write_file(path, data, create_mode=CreateOrTruncate)
}

///|
async fn acc_read_raw(path : String) -> Bytes {
  @fs.read_file(path).binary()
}

///|
async fn acc_exists(path : String) -> Bool {
  @fs.exists(path)
}

///|
async fn acc_with_external_lock(dir : String, body : async () -> Unit) -> Unit {
  let ext_lock = @fs.open(
    "\{dir}/store.lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  )
  defer ext_lock.close()
  ext_lock.lock(Exclusive)
  defer ext_lock.unlock()
  body()
}
