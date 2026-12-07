///|
priv enum AccountCmd {
  Open(Int32)
  Deposit(Int32)
  Close
}

///|
#derive(Eq, Debug)
priv enum AccountEvent {
  Opened(Int32)
  Deposited(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum AccountState {
  Unopened
  Open(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum AccountRejection {
  AlreadyOpen
  NotOpen
  NonPositiveAmount
}

///|
fn bank_account_decider() -> @eventing.Decider[
  AccountCmd,
  AccountState,
  AccountEvent,
  AccountRejection,
] {
  @eventing.Decider(
    initial=AccountState::Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(amount), Unopened) =>
          if amount < 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([Opened(amount)])
          }
        (Open(_), _) => Err(AlreadyOpen)
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([Deposited(amount)])
          }
        (Deposit(_), _) => Err(NotOpen)
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed) => Ok([])
        (Close, Unopened) => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(amount)) => Open(amount)
        (Open(balance), Deposited(amount)) => Open(balance + amount)
        (Open(_), Closed) => Closed
        (current, _) => current
      }
    },
    is_terminal=state => state == Closed,
  )
}

///|
fn encode_account_event(
  event_id : @eventing.EventId,
  event : AccountEvent,
) -> @eventing.ProposedEvent raise @eventing.EventTypeError {
  match event {
    Opened(amount) =>
      @eventing.ProposedEvent(
        event_id~,
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "balance": amount.to_double() }),
      )
    Deposited(amount) =>
      @eventing.ProposedEvent(
        event_id~,
        event_type=@eventing.EventType("account.deposited.v1"),
        payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
      )
    Closed =>
      @eventing.ProposedEvent(
        event_id~,
        event_type=@eventing.EventType("account.closed.v1"),
        payload=@eventing.Payload::Json(Json::empty_object()),
      )
  }
}

///|
async fn[S : @eventing.EventStore] append_and_read_via_trait(
  store : S,
  stream_id : @eventing.StreamId,
  expected : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> (
  @eventing.AppendResult,
  ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  @eventing.StreamVersion?,
) raise @eventing.EventStoreError {
  let result = store.append(stream_id, expected, events, stream_type=None)
  let read = store.read_stream(stream_id, options=@eventing.ReadStreamOptions())
  let version = store.stream_version(stream_id)
  (result, read, version)
}

///|
test "sync end-to-end Decider and InMemoryEventStore smoke path" {
  let decider = bank_account_decider()
  let fake_clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let store = @memory.InMemoryEventStore(clock=fake_clock.clock())
  let stream_id = @eventing.StreamId("account-42")
  assert_eq(store.stream_version_sync(stream_id), None)
  assert_eq(store.read_stream_sync(stream_id).length(), 0)
  assert_eq(decider.decide_from([], Close), Err(NotOpen))
  let open_outcome = decider.decide_from([], Open(100))
  assert_eq(open_outcome, Ok([Opened(100)]))
  guard open_outcome is Ok(open_events) else {
    fail("expected Open to emit Opened")
  }
  let proposed_open = encode_account_event(
    @eventing.EventId("evt-1"),
    open_events[0],
  )
  let res1 = store.append_sync(stream_id, NoStream, [proposed_open])
  assert_eq(res1.stream_id(), stream_id)
  assert_eq(
    res1.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  assert_eq(
    res1.last_global_position(),
    Some(@eventing.GlobalPosition::first()),
  )
  assert_eq(
    res1.recorded_events()[0].recorded_at(),
    @eventing.Timestamp(10_000L),
  )
  let snapshot_before_second = store.read_stream_sync(stream_id)
  fake_clock.advance(500L)
  let deposit_outcome = decider.decide_from(open_events, Deposit(50))
  assert_eq(deposit_outcome, Ok([Deposited(50)]))
  guard deposit_outcome is Ok(deposit_events) else {
    fail("expected Deposit to emit Deposited")
  }
  let proposed_deposit = encode_account_event(
    @eventing.EventId("evt-2"),
    deposit_events[0],
  )
  let res2 = store.append_sync(
    stream_id,
    Exact(@eventing.StreamVersion::first()),
    [proposed_deposit],
  )
  assert_eq(res2.next_expected_version(), Some(@eventing.StreamVersion(2L)))
  assert_eq(res2.last_global_position(), Some(@eventing.GlobalPosition(2L)))
  assert_eq(
    res2.recorded_events()[0].recorded_at(),
    @eventing.Timestamp(10_500L),
  )
  assert_eq(snapshot_before_second.length(), 1)
  assert_eq(store.read_stream_sync(stream_id).length(), 2)
  assert_eq(
    store.stream_version_sync(stream_id),
    Some(@eventing.StreamVersion(2L)),
  )
  let history : ReadOnlyArray[AccountEvent] = [Opened(100), Deposited(50)]
  assert_eq(decider.fold(history), Open(150))
  assert_false(decider.is_terminal(decider.fold(history)))
  let close_outcome = decider.decide_from(history, Close)
  assert_eq(close_outcome, Ok([Closed]))
  let closed_history : ReadOnlyArray[AccountEvent] = [
    Opened(100),
    Deposited(50),
    Closed,
  ]
  assert_true(decider.is_terminal(decider.fold(closed_history)))
  assert_eq(decider.decide_from(closed_history, Close), Ok([]))
}

///|
test "InMemoryEventStore enforces optimistic concurrency, idempotent retry, and duplicate EventId" {
  let fake_clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let store = @memory.InMemoryEventStore(clock=fake_clock.clock())
  let stream_id = @eventing.StreamId("account-99")
  let e1 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 10 }),
  )
  let e2 = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-2"),
    event_type=@eventing.EventType("account.deposited.v1"),
    payload=@eventing.Payload::Json({ "amount": 5 }),
  )
  try store.append_sync(stream_id, StreamExists, [e1]) catch {
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id=s,
      expected=StreamExists,
      actual=None,
    ) => assert_eq(s, stream_id)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected StreamExists on absent stream to fail")
  }
  try store.append_sync(stream_id, NoStream, [e1, e1]) catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id=s, event_id=id) => {
      assert_eq(s, stream_id)
      assert_eq(id, @eventing.EventId("evt-1"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected duplicate EventId within batch to fail")
  }
  assert_eq(store.stream_version_sync(stream_id), None)
  let first_append = store.append_sync(stream_id, NoStream, [e1])
  let retry_append = store.append_sync(stream_id, NoStream, [e1])
  assert_eq(retry_append, first_append)
  assert_eq(store.read_stream_sync(stream_id).length(), 1)
  try store.append_sync(stream_id, NoStream, [e2]) catch {
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id=s,
      expected=NoStream,
      actual=Some(v),
    ) => {
      assert_eq(s, stream_id)
      assert_eq(v, @eventing.StreamVersion::first())
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected NoStream conflict with new EventId")
  }
  let empty_result = store.append_sync(
    stream_id,
    Exact(@eventing.StreamVersion::first()),
    [],
  )
  assert_eq(empty_result.recorded_events().length(), 0)
  assert_eq(
    empty_result.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  try store.append_sync(stream_id, Any, [e1]) catch {
    @eventing.EventStoreError::DuplicateEventId(stream_id=s, event_id=id) => {
      assert_eq(s, stream_id)
      assert_eq(id, @eventing.EventId("evt-1"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected duplicate EventId under ExpectedVersion::Any to fail")
  }
  let max_version = @eventing.StreamVersion(9223372036854775807L)
  try store.append_sync(stream_id, Exact(max_version), [e2]) catch {
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id=s,
      expected=Exact(v),
      actual=Some(actual_v),
    ) => {
      assert_eq(s, stream_id)
      assert_eq(v, max_version)
      assert_eq(actual_v, @eventing.StreamVersion::first())
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ConcurrencyConflict for max StreamVersion")
  }
}

///|
test "async EventStore trait smoke path on InMemoryEventStore" {
  let fake_clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))
  let store = @memory.InMemoryEventStore(clock=fake_clock.clock())
  let stream_id = @eventing.StreamId("account-async-1")
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-async-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 250 }),
  )
  let (append_result, read_events, version) = @testing.run_async_now(() => {
    append_and_read_via_trait(store, stream_id, NoStream, [proposed])
  })
  assert_eq(
    append_result.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  assert_eq(read_events.length(), 1)
  assert_eq(read_events[0].event_id(), @eventing.EventId("evt-async-1"))
  assert_eq(version, Some(@eventing.StreamVersion::first()))
  assert_eq(store.read_stream_sync(stream_id), read_events)
}

///|
test "InMemoryEventStore isolates nested mutable JSON payloads across writes, reads, and retries" {
  let fake_clock = @testing.FakeClock(initial=@eventing.Timestamp(5_000L))
  let store = @memory.InMemoryEventStore(clock=fake_clock.clock())
  let stream_id = @eventing.StreamId("account-json-iso")
  let tags : Array[Json] = [Json::string("vip")]
  let details : Map[String, Json] = Map([
    ("balance", Json::number(100.0)),
    ("tags", Json::array(tags)),
  ])
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-json-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json(Json::object(details)),
  )
  let append_res = store.append_sync(stream_id, NoStream, [proposed])
  tags.push(Json::string("mutated-input"))
  details["balance"] = Json::number(9999.0)
  match append_res.recorded_events()[0].data() {
    @eventing.Payload::Json(Object(m)) => {
      m["balance"] = Json::number(1.0)
      match m.get("tags") {
        Some(Array(a)) => a.push(Json::string("mutated-append-result"))
        _ => fail("expected tags array")
      }
    }
    _ => fail("expected JSON object payload")
  }
  let read1 = store.read_stream_sync(stream_id)
  match read1[0].data() {
    @eventing.Payload::Json(Object(m)) => {
      m["balance"] = Json::number(2.0)
      match m.get("tags") {
        Some(Array(a)) => a.push(Json::string("mutated-read-result"))
        _ => fail("expected tags array")
      }
    }
    _ => fail("expected JSON object payload")
  }
  let retry_res = store.append_sync(stream_id, NoStream, [proposed])
  match retry_res.recorded_events()[0].data() {
    @eventing.Payload::Json(Object(m)) => m["balance"] = Json::number(3.0)
    _ => fail("expected JSON object payload")
  }
  let expected = @eventing.Payload::Json({ "balance": 100, "tags": ["vip"] })
  assert_eq(store.read_stream_sync(stream_id)[0].data(), expected)
  assert_eq(retry_res.recorded_events()[0].data(), expected)
}

///|
test "InMemoryEventStore preserves ProposedEvent schema_version and EventMetadata" {
  let clock = @eventing.Clock::fixed(@eventing.Timestamp(9_000L))
  let store = @memory.InMemoryEventStore(clock~)
  let stream_id = @eventing.StreamId("account-meta-1")
  let schema_version = @eventing.SchemaVersion(3)
  let metadata = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-meta"),
    causation_id=@eventing.CausationId("caus-meta"),
    custom=Map([("tenant", "acme")]),
  )
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-meta-1"),
    event_type=@eventing.EventType("account.deposited.v3"),
    schema_version~,
    payload=@eventing.Payload::Json({ "amount": 25 }),
    metadata~,
  )
  let appended = store.append_sync(stream_id, NoStream, [proposed])
  let recorded = appended.recorded_events()[0]
  assert_eq(recorded.schema_version(), schema_version)
  assert_eq(recorded.metadata(), metadata)
  let read = store.read_stream_sync(stream_id)[0]
  assert_eq(read.schema_version(), schema_version)
  assert_eq(read.metadata(), metadata)
}
