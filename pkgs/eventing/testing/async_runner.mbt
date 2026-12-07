///|
/// Failure raised when executing a non-suspending `async` test computation synchronously.
#derive(Eq, Debug)
pub suberror AsyncRunError {
  /// The async computation suspended without resolving immediately.
  Suspended
  /// The async computation was cancelled before completing.
  Cancelled
}

///|
fn launch_async_now(f : async () -> Unit noraise + nocancel) = "%async.run"

///|
async fn[X] capture_async_cancel(
  f : async () -> X,
  handler~ : async () -> X nocancel,
) -> X nocancel = "%async.capture_cancellation"

///|
/// Run a non-suspending `async` computation immediately to completion on all targets
/// (`wasm`, `wasm-gc`, `js`, and `native`) with zero external runtime dependencies.
///
/// Propagates any error raised by `f`, raises `AsyncRunError::Cancelled` if cancelled,
/// or raises `AsyncRunError::Suspended` if `f` suspends without completing.
pub fn[T] run_async_now(f : async () -> T) -> T raise {
  let mut outcome : Result[T, Error]? = None
  launch_async_now(async fn() noraise + nocancel {
    capture_async_cancel(
      async fn() {
        try {
          let value = f()
          outcome = Some(Ok(value))
        } catch {
          err => outcome = Some(Err(err))
        }
      },
      handler=() => outcome = Some(Err(AsyncRunError::Cancelled)),
    ) catch {
      err => outcome = Some(Err(err))
    }
  })
  match outcome {
    Some(Ok(value)) => value
    Some(Err(err)) => raise err
    None => raise AsyncRunError::Suspended
  }
}
