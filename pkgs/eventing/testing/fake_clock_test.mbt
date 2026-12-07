///|
test "FakeClock holds initial timestamp until explicitly advanced" {
  let initial = @eventing.Timestamp(1_000L)
  let fake_clock = @testing.FakeClock(initial~)
  let clock = fake_clock.clock()
  assert_eq(fake_clock.now(), initial)
  assert_eq(clock.now(), initial)
  fake_clock.advance(0L)
  assert_eq(clock.now(), initial)
  fake_clock.advance(500L)
  assert_eq(fake_clock.now(), @eventing.Timestamp(1_500L))
  assert_eq(clock.now(), @eventing.Timestamp(1_500L))
}

///|
test "FakeClock rejects negative advance without mutating current timestamp" {
  let initial = @eventing.Timestamp(5_000L)
  let fake_clock = @testing.FakeClock(initial~)
  try fake_clock.advance(-1L) catch {
    @testing.FakeClockError::NegativeDelta(millis=-1L) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected FakeClock::advance(-1L) to fail")
  }
  assert_eq(fake_clock.now(), initial)
}

///|
test "FakeClock rejects overflowing advance without mutating current timestamp" {
  let max_timestamp = @eventing.Timestamp(9223372036854775807L)
  let fake_clock = @testing.FakeClock(initial=max_timestamp)
  try fake_clock.advance(1L) catch {
    @testing.FakeClockError::Overflow(
      base_millis=9223372036854775807L,
      delta_millis=1L,
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected FakeClock::advance to fail on overflow")
  }
  assert_eq(fake_clock.now(), max_timestamp)
}

///|
priv struct StubStore {
  fail_on_read : Bool
}

///|
impl @eventing.EventStore for StubStore with fn append(
  _self,
  stream_id,
  expected,
  _events,
  stream_type~,
) {
  ignore(stream_type)
  raise @eventing.EventStoreError::ConcurrencyConflict(
    stream_id~,
    expected~,
    actual=None,
  )
}

///|
impl @eventing.EventStore for StubStore with fn read_stream(
  self,
  _stream_id,
  options~,
) {
  ignore(options)
  if self.fail_on_read {
    raise @eventing.EventStoreError::StorageError(reason="simulated failure")
  }
  []
}

///|
impl @eventing.EventStore for StubStore with fn read_all(self, options~) {
  ignore(options)
  if self.fail_on_read {
    raise @eventing.EventStoreError::StorageError(reason="simulated failure")
  }
  []
}

///|
impl @eventing.EventStore for StubStore with fn stream_version(
  _self,
  _stream_id,
) {
  None
}

///|
async fn[S : @eventing.EventStore] read_via_store(
  store : S,
  stream_id : @eventing.StreamId,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] raise @eventing.EventStoreError {
  store.read_stream(stream_id, options=@eventing.ReadStreamOptions())
}

///|
test "run_async_now executes async EventStore trait calls and propagates errors" {
  let stream_id = @eventing.StreamId("stream-1")
  let ok_store = StubStore::{ fail_on_read: false, }
  let events = @testing.run_async_now(() => read_via_store(ok_store, stream_id))
  assert_eq(events.length(), 0)
  let failing_store = StubStore::{ fail_on_read: true, }
  try
    @testing.run_async_now(() => read_via_store(failing_store, stream_id))
  catch {
    @eventing.EventStoreError::StorageError(reason="simulated failure") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected run_async_now to propagate EventStoreError")
  }
}
