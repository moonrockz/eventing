///|
async fn[T] raw_suspend(cb : ((T) -> Unit) -> Unit) -> T noraise + nocancel = "%async.suspend"

///|
async fn raise_cancel() -> Unit noraise = "%async.raise_cancellation_signal"

///|
test "run_async_now reports Suspended when async computation never resolves" {
  try run_async_now(() => raw_suspend((_resume : (Unit) -> Unit) => ())) catch {
    AsyncRunError::Suspended => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected AsyncRunError::Suspended")
  }
}

///|
test "run_async_now reports Cancelled when async computation raises cancellation" {
  try run_async_now(() => raise_cancel()) catch {
    AsyncRunError::Cancelled => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected AsyncRunError::Cancelled")
  }
}
