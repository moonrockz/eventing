///|
async fn[T] suspend_host(cb : ((T) -> Unit) -> Unit) -> T noraise + nocancel = "%async.suspend"

///|
fn launch_host_async(f : async () -> Unit noraise + nocancel) = "%async.run"

///|
async fn[X] capture_host_cancel(
  f : async () -> X,
  handler~ : async () -> X nocancel,
) -> X nocancel = "%async.capture_cancellation"

///|
async fn[T] suspend_result(
  start : ((Result[T, @journal.GitError]) -> Unit) -> Unit,
) -> T {
  let resumed : Ref[Bool] = Ref(false)
  let outcome : Result[T, @journal.GitError] = suspend_host(resolve => {
    start(res => {
      if !resumed.val {
        resumed.val = true
        resolve(res)
      }
    })
  })
  match outcome {
    Ok(value) => value
    Err(err) => raise err
  }
}

///|
/// Start an arbitrary MoonBit `async` journal computation from a `wasm-gc` or custom
/// callback-driven host and deliver its final `Result[T, Error]` to `on_complete`.
/// Works on all four targets (`wasm`, `wasm-gc`, `js`, `native`) without `moonbitlang/async`.
pub fn[T] run_host_async(
  f : async () -> T,
  on_complete : (Result[T, Error]) -> Unit,
) -> Unit {
  let done : Ref[Bool] = Ref(false)
  let finish = fn(res : Result[T, Error]) {
    if !done.val {
      done.val = true
      on_complete(res)
    }
  }
  launch_host_async(async fn() noraise + nocancel {
    capture_host_cancel(
      async fn() {
        try {
          let value = f()
          finish(Ok(value))
        } catch {
          err => finish(Err(err))
        }
      },
      handler=() => {
        finish(Err(@journal.GitError::CommandFailed("cancelled", -1)))
      },
    ) catch {
      err => finish(Err(err))
    }
  })
}

///|
/// Four-target callback-driven `HttpTransport` over MoonBit's native `%async.suspend`.
/// Allows `wasm-gc` browser hosts (or custom event loops) to wire Web `fetch` callbacks
/// directly into `GitHubRemoteStore` without `moonbitlang/async`.
pub struct CallbackHttpTransport {
  priv on_send : (
    @github.HttpRequest,
    (Result[@github.HttpResponse, @journal.GitError]) -> Unit,
  ) -> Unit
}

///|
/// Construct a `CallbackHttpTransport` from a host request dispatcher.
pub fn CallbackHttpTransport::CallbackHttpTransport(
  on_send : (
    @github.HttpRequest,
    (Result[@github.HttpResponse, @journal.GitError]) -> Unit,
  ) -> Unit,
) -> CallbackHttpTransport {
  { on_send, }
}

///|
pub impl @github.HttpTransport for CallbackHttpTransport with fn send(self, req) {
  suspend_result(resolve => (self.on_send)(req, resolve))
}

///|
/// Four-target callback-driven `BrowserQueueDb` over MoonBit's native `%async.suspend`.
/// Allows `wasm-gc` browser hosts to wire IndexedDB JS callbacks directly into
/// `BrowserQueueStore` and `BrowserCachedRemoteStore` without `moonbitlang/async`.
pub struct CallbackBrowserQueueDb {
  priv on_get_queue : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit
  priv on_cas_queue : (
    String,
    String?,
    String,
    (Result[Bool, @journal.GitError]) -> Unit,
  ) -> Unit
  priv on_get_commit : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit
  priv on_put_commit : (
    String,
    String,
    (Result[Unit, @journal.GitError]) -> Unit,
  ) -> Unit
  priv on_get_blob : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit
  priv on_put_blob : (String, String, (Result[Unit, @journal.GitError]) -> Unit) -> Unit
  priv on_close : () -> Unit
  priv mut closed : Bool
}

///|
/// Construct a `CallbackBrowserQueueDb` from host IndexedDB callbacks.
pub fn CallbackBrowserQueueDb::CallbackBrowserQueueDb(
  on_get_queue~ : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit,
  on_cas_queue~ : (
    String,
    String?,
    String,
    (Result[Bool, @journal.GitError]) -> Unit,
  ) -> Unit,
  on_get_commit~ : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit,
  on_put_commit~ : (String, String, (Result[Unit, @journal.GitError]) -> Unit) -> Unit,
  on_get_blob~ : (String, (Result[String?, @journal.GitError]) -> Unit) -> Unit,
  on_put_blob~ : (String, String, (Result[Unit, @journal.GitError]) -> Unit) -> Unit,
  on_close~ : () -> Unit = () => (),
) -> CallbackBrowserQueueDb {
  {
    on_get_queue,
    on_cas_queue,
    on_get_commit,
    on_put_commit,
    on_get_blob,
    on_put_blob,
    on_close,
    closed: false,
  }
}

///|
fn CallbackBrowserQueueDb::ensure_open(
  self : CallbackBrowserQueueDb,
) -> Unit raise @journal.GitError {
  if self.closed {
    raise @journal.GitError::CommandFailed("idb_closed", 1)
  }
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn get_queue(
  self,
  local_ref,
) {
  self.ensure_open()
  suspend_result(resolve => (self.on_get_queue)(local_ref, resolve))
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn cas_queue_raw(
  self,
  local_ref,
  expected_raw~,
  next_raw~,
) {
  self.ensure_open()
  suspend_result(resolve => {
    (self.on_cas_queue)(local_ref, expected_raw, next_raw, resolve)
  })
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn get_commit(self, oid) {
  self.ensure_open()
  suspend_result(resolve => (self.on_get_commit)(oid, resolve))
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn put_commit(
  self,
  oid,
  payload,
) {
  self.ensure_open()
  suspend_result(resolve => (self.on_put_commit)(oid, payload, resolve))
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn get_blob(self, oid) {
  self.ensure_open()
  suspend_result(resolve => (self.on_get_blob)(oid, resolve))
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn put_blob(
  self,
  oid,
  content,
) {
  self.ensure_open()
  suspend_result(resolve => (self.on_put_blob)(oid, content, resolve))
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn is_closed(self) {
  self.closed
}

///|
pub impl BrowserQueueDb for CallbackBrowserQueueDb with fn close(self) {
  if !self.closed {
    self.closed = true
    (self.on_close)()
  }
}
