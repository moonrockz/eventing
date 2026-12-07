///|
priv enum RunnerCmd {
  Open(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  Close
}

///|
#derive(Eq, Debug)
priv enum RunnerEvent {
  Opened(Int32)
  Deposited(amount~ : Int32, currency~ : String)
  Withdrawn(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum RunnerState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
priv enum RunnerRejection {
  AlreadyOpen
  NotOpen
  NonPositiveAmount
  InsufficientFunds(balance~ : Int32, requested~ : Int32)
}

///|
fn runner_bank_decider() -> @eventing.Decider[
  RunnerCmd,
  RunnerState,
  RunnerEvent,
  RunnerRejection,
] {
  @eventing.Decider(
    initial=RunnerState::Unopened,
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
            Ok([Deposited(amount~, currency="USD")])
          }
        (Deposit(_), _) => Err(NotOpen)
        (Withdraw(amount), Open(balance)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else if amount > balance {
            Err(InsufficientFunds(balance~, requested=amount))
          } else {
            Ok([Withdrawn(amount)])
          }
        (Withdraw(_), _) => Err(NotOpen)
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed(_)) => Ok([])
        (Close, Unopened) => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(amount)) => Open(amount)
        (Open(balance), Deposited(amount~, ..)) => Open(balance + amount)
        (Open(balance), Withdrawn(amount)) => Open(balance - amount)
        (Open(balance), Closed) => Closed(balance)
        (current, _) => current
      }
    },
    is_terminal=state => state is Closed(_),
  )
}

///|
fn runner_bank_codec() -> @eventing.EventCodec[RunnerEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v2_t = @eventing.EventType("account.deposited.v2")
  let withdrawn_t = @eventing.EventType("account.withdrawn.v1")
  let closed_t = @eventing.EventType("account.closed.v1")
  let v1 = @eventing.SchemaVersion::first()
  let v2 = @eventing.SchemaVersion(2)
  @eventing.EventCodec(
    encode=evt => {
      match evt {
        Opened(amount) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({ "balance": amount.to_double() }),
          )
        Deposited(amount~, currency~) =>
          @eventing.EncodedEvent(
            event_type=deposited_v2_t,
            schema_version=v2,
            payload=@eventing.Payload::Json({
              "amount": amount.to_double(),
              "currency": currency,
            }),
          )
        Withdrawn(amount) =>
          @eventing.EncodedEvent(
            event_type=withdrawn_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
          )
        Closed =>
          @eventing.EncodedEvent(
            event_type=closed_t,
            schema_version=v1,
            payload=@eventing.Payload::Json(Json::empty_object()),
          )
      }
    },
    decode=(event_type, payload) => {
      let fields = match payload {
        @eventing.Payload::Json(Object(m)) => m
        @eventing.Payload::Json(_) =>
          raise @eventing.CodecError::MalformedPayload(
            event_type~,
            reason="expected JSON object",
          )
        @eventing.Payload::Binary(_, ..) =>
          raise @eventing.CodecError::PayloadMismatch(
            event_type~,
            expected=Json,
            actual=Binary,
          )
      }
      if event_type == opened_t {
        match fields.get("balance") {
          Some(Number(n, ..)) => Opened(n.to_int())
          _ =>
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="missing balance",
            )
        }
      } else if event_type == deposited_v2_t {
        match (fields.get("amount"), fields.get("currency")) {
          (Some(Number(n, ..)), Some(String(currency))) =>
            Deposited(amount=n.to_int(), currency~)
          _ =>
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="missing amount or currency",
            )
        }
      } else if event_type == withdrawn_t {
        match fields.get("amount") {
          Some(Number(n, ..)) => Withdrawn(n.to_int())
          _ =>
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="missing amount",
            )
        }
      } else if event_type == closed_t {
        Closed
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )
}

///|
fn runner_deposit_v1_to_v2_upcaster() -> @eventing.Upcaster raise {
  let v1_t = @eventing.EventType("account.deposited.v1")
  let v2_t = @eventing.EventType("account.deposited.v2")
  @eventing.Upcaster::for_event_type(v1_t, payload => {
    match payload {
      @eventing.Payload::Json(Object(fields)) =>
        match fields.get("amount") {
          Some(Number(n, ..)) =>
            (v2_t, @eventing.Payload::Json({ "amount": n, "currency": "USD" }))
          _ =>
            raise @eventing.CodecError::UpcastFailed(
              event_type=v1_t,
              reason="missing v1 amount",
            )
        }
      _ =>
        raise @eventing.CodecError::UpcastFailed(
          event_type=v1_t,
          reason="expected JSON object",
        )
    }
  })
}

///|
fn runner_state_snapshot_codec(
  schema_version~ : @eventing.SchemaVersion = @eventing.SchemaVersion::first(),
) -> @eventing.SnapshotCodec[RunnerState] raise {
  let snap_t = @eventing.EventType("account.state.snapshot")
  @eventing.SnapshotCodec(
    schema_version~,
    encode=state => {
      match state {
        Unopened => @eventing.Payload::Json({ "status": "unopened" })
        Open(balance) =>
          @eventing.Payload::Json({
            "status": "open",
            "balance": balance.to_double(),
          })
        Closed(balance) =>
          @eventing.Payload::Json({
            "status": "closed",
            "balance": balance.to_double(),
          })
      }
    },
    decode=payload => {
      match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match fields.get("status") {
            Some(String("unopened")) => Unopened
            Some(String("open")) =>
              match fields.get("balance") {
                Some(Number(n, ..)) => Open(n.to_int())
                _ =>
                  raise @eventing.CodecError::MalformedPayload(
                    event_type=snap_t,
                    reason="missing open balance",
                  )
              }
            Some(String("closed")) =>
              match fields.get("balance") {
                Some(Number(n, ..)) => Closed(n.to_int())
                _ =>
                  raise @eventing.CodecError::MalformedPayload(
                    event_type=snap_t,
                    reason="missing closed balance",
                  )
              }
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type=snap_t,
                reason="invalid status",
              )
          }
        _ =>
          raise @eventing.CodecError::MalformedPayload(
            event_type=snap_t,
            reason="expected JSON object",
          )
      }
    },
  )
}

///|
fn make_seq_id_gen(prefix : String) -> (@eventing.IdGenerator, Ref[Int32]) {
  let counter : Ref[Int32] = { val: 0, }
  let id_gen = @eventing.IdGenerator(() => {
    counter.val += 1
    try! @eventing.EventId("\{prefix}-\{counter.val}")
  })
  (id_gen, counter)
}

///|
priv struct SpyEventStore {
  inner : @memory.InMemoryEventStore
  mut append_calls : Int32
  read_from_versions : Array[@eventing.StreamVersion?]
  on_before_append : ((Int32, @memory.InMemoryEventStore) -> Unit raise @eventing.EventStoreError)?
}

///|
fn SpyEventStore::new(
  inner : @memory.InMemoryEventStore,
  on_before_append? : (Int32, @memory.InMemoryEventStore) -> Unit raise @eventing.EventStoreError,
) -> SpyEventStore {
  SpyEventStore::{
    inner,
    append_calls: 0,
    read_from_versions: [],
    on_before_append,
  }
}

///|
impl @eventing.EventStore for SpyEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_calls += 1
  match self.on_before_append {
    Some(hook) => hook(self.append_calls, self.inner)
    None => ()
  }
  self.inner.append_sync(stream_id, expected_version, events, stream_type?)
}

///|
impl @eventing.EventStore for SpyEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_from_versions.push(options.from_version())
  self.inner.read_stream_sync(stream_id, options~)
}

///|
impl @eventing.EventStore for SpyEventStore with fn read_all(self, options~) {
  self.inner.read_all_sync(options~)
}

///|
impl @eventing.EventStore for SpyEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.inner.stream_version_sync(stream_id)
}

///|
priv struct FailingSnapshotStore {
  inner : @memory.InMemorySnapshotStore
  fail_on_save : Bool
}

///|
impl @eventing.SnapshotStore for FailingSnapshotStore with fn load(
  self,
  stream_id,
) {
  self.inner.load_sync(stream_id)
}

///|
impl @eventing.SnapshotStore for FailingSnapshotStore with fn save(
  self,
  snapshot,
) {
  if self.fail_on_save {
    raise @eventing.EventStoreError::StorageError(
      reason="snapshot disk unavailable",
    )
  }
  self.inner.save_sync(snapshot)
}

///|
test "DeciderRunner executes commands, preserves metadata, and skips append on NoOp and Rejected" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let spy = SpyEventStore::new(mem)
  let (id_gen, id_count) = make_seq_id_gen("evt")
  let account_type = @eventing.StreamType("account")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec=runner_bank_codec(),
    id_generator=id_gen,
    stream_type=account_type,
    read_batch_size=@eventing.BatchSize(2),
  )
  assert_eq(runner.retry_policy(), @eventing.RetryPolicy::default())
  assert_eq(runner.stream_type(), Some(account_type))
  assert_eq(runner.read_batch_size(), Some(@eventing.BatchSize(2)))
  let stream_id = @eventing.StreamId("account-42")
  let meta = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-1"),
    causation_id=@eventing.CausationId("cmd-open"),
    custom=Map([("actor", "ada")]),
  )
  // Open account
  let open_res = @testing.run_async_now(() => {
    runner.execute(stream_id, Open(100), metadata=meta)
  })
  guard open_res is Accepted(state=Open(100), events=open_events) else {
    fail("expected Accepted Open(100)")
  }
  assert_eq(open_events.length(), 1)
  assert_eq(open_events[0].data(), Opened(100))
  assert_eq(open_events[0].stream_type(), Some(account_type))
  assert_eq(open_events[0].metadata(), meta)
  assert_eq(spy.append_calls, 1)
  assert_eq(id_count.val, 1)
  // Deposit and withdraw
  let dep_res = @testing.run_async_now(() => {
    runner.execute(stream_id, Deposit(50))
  })
  assert_eq(dep_res.state(), Some(Open(150)))
  // Domain rejection must NOT invoke EventStore::append or consume an EventId.
  let rej_res = @testing.run_async_now(() => {
    runner.execute(stream_id, Withdraw(500))
  })
  assert_eq(
    rej_res,
    @eventing.CommandOutcome::Rejected(
      rejection=InsufficientFunds(balance=150, requested=500),
    ),
  )
  assert_eq(spy.append_calls, 2)
  assert_eq(id_count.val, 2)
  assert_eq(mem.read_stream_sync(stream_id).length(), 2)
  // Close account
  let close_res = @testing.run_async_now(() => runner.execute(stream_id, Close))
  assert_eq(close_res.state(), Some(Closed(150)))
  assert_eq(spy.append_calls, 3)
  assert_eq(id_count.val, 3)
  // Idempotent no-op Close on already-closed account skips append and ID generation.
  let noop_res = @testing.run_async_now(() => runner.execute(stream_id, Close))
  assert_eq(noop_res, @eventing.CommandOutcome::NoOp(state=Closed(150)))
  assert_eq(spy.append_calls, 3)
  assert_eq(id_count.val, 3)
  assert_eq(mem.read_stream_sync(stream_id).length(), 3)
}

///|
test "DeciderRunner retries on ConcurrencyConflict and succeeds after reloading latest events" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(20_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-conflict")
  let codec = runner_bank_codec()
  // Seed initial Opened(100) event at version 1.
  let open_prop = codec
    .encode(Opened(100))
    .to_proposed_event(event_id=@eventing.EventId("seed-1"))
  ignore(mem.append_sync(stream_id, NoStream, [open_prop]))
  // Inject a concurrent Deposit(25) right before the runner's first append attempt.
  let spy = SpyEventStore::new(mem, on_before_append=(attempt, backing) => {
    if attempt == 1 {
      let concurrent_prop = (try! codec.encode(
        Deposited(amount=25, currency="USD"),
      )).to_proposed_event(event_id=try! @eventing.EventId("concurrent-1"))
      ignore(
        backing.append_sync(
          stream_id,
          Exact(@eventing.StreamVersion::first()),
          [concurrent_prop],
        ),
      )
    }
  })
  let (id_gen, _) = make_seq_id_gen("retry")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy(max_attempts=2),
  )
  let outcome = @testing.run_async_now(() => {
    runner.execute(stream_id, Deposit(50))
  })
  guard outcome is Accepted(state=Open(175), events~) else {
    fail("expected retry to succeed with combined balance 175")
  }
  assert_eq(spy.append_calls, 2)
  assert_eq(events.length(), 1)
  assert_eq(events[0].stream_version(), @eventing.StreamVersion(3L))
  assert_eq(mem.read_stream_sync(stream_id).length(), 3)
}

///|
test "DeciderRunner re-evaluates domain rules after ConcurrencyConflict reload" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(25_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-conflict-close")
  let codec = runner_bank_codec()
  let open_prop = codec
    .encode(Opened(100))
    .to_proposed_event(event_id=@eventing.EventId("seed-1"))
  ignore(mem.append_sync(stream_id, NoStream, [open_prop]))
  // Concurrent Close arrives right before our Withdraw attempt.
  let spy = SpyEventStore::new(mem, on_before_append=(attempt, backing) => {
    if attempt == 1 {
      let close_prop = (try! codec.encode(Closed)).to_proposed_event(
        event_id=try! @eventing.EventId("concurrent-close"),
      )
      ignore(
        backing.append_sync(
          stream_id,
          Exact(@eventing.StreamVersion::first()),
          [close_prop],
        ),
      )
    }
  })
  let (id_gen, _) = make_seq_id_gen("retry-close")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy(max_attempts=3),
  )
  let outcome = @testing.run_async_now(() => {
    runner.execute(stream_id, Withdraw(20))
  })
  assert_eq(outcome, @eventing.CommandOutcome::Rejected(rejection=NotOpen))
  // Only attempt 1 called append; reload saw Closed and rejected without a second append.
  assert_eq(spy.append_calls, 1)
}

///|
test "DeciderRunner raises ConcurrencyConflict when RetryPolicy attempts are exhausted" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(30_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-exhaust")
  let codec = runner_bank_codec()
  let open_prop = codec
    .encode(Opened(10))
    .to_proposed_event(event_id=@eventing.EventId("seed-1"))
  ignore(mem.append_sync(stream_id, NoStream, [open_prop]))
  // Every append attempt faces a fresh concurrent deposit.
  let spy = SpyEventStore::new(mem, on_before_append=(attempt, backing) => {
    let cur = backing.stream_version_sync(stream_id).unwrap()
    let concurrent_prop = (try! codec.encode(
      Deposited(amount=1, currency="USD"),
    )).to_proposed_event(event_id=try! @eventing.EventId("race-\{attempt}"))
    ignore(backing.append_sync(stream_id, Exact(cur), [concurrent_prop]))
  })
  let (id_gen, _) = make_seq_id_gen("exhaust")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy(max_attempts=3),
  )
  try {
    ignore(@testing.run_async_now(() => runner.execute(stream_id, Deposit(5))))
    fail("expected ConcurrencyConflict once retries exhausted")
  } catch {
    @eventing.EventStoreError::ConcurrencyConflict(stream_id=s, ..) => {
      assert_eq(s, stream_id)
      assert_eq(spy.append_calls, 3)
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
}

///|
test "DeciderRunner fails immediately without retrying non-conflict EventStoreError" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(35_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let spy = SpyEventStore::new(mem, on_before_append=(_, _) => {
    raise @eventing.EventStoreError::StorageError(reason="database unreachable")
  })
  let (id_gen, _) = make_seq_id_gen("non-conflict")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec=runner_bank_codec(),
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy(max_attempts=5),
  )
  try {
    ignore(
      @testing.run_async_now(() => {
        runner.execute(@eventing.StreamId("account-err"), Open(10))
      }),
    )
    fail("expected StorageError to propagate immediately")
  } catch {
    @eventing.EventStoreError::StorageError(_) => assert_eq(spy.append_calls, 1)
    err => fail("unexpected error: \{Repr(err)}")
  }
}

///|
test "DeciderRunner applies read-time Upcaster without mutating stored events" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(40_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-upcast")
  let legacy_events : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("leg-1"),
      event_type=@eventing.EventType("account.opened.v1"),
      payload=@eventing.Payload::Json({ "balance": 100 }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("leg-2"),
      event_type=@eventing.EventType("account.deposited.v1"),
      payload=@eventing.Payload::Json({ "amount": 40 }),
    ),
  ]
  ignore(mem.append_sync(stream_id, NoStream, legacy_events))
  let (id_gen, _) = make_seq_id_gen("upcast")
  let runner = @eventing.DeciderRunner(
    store=mem,
    decider=runner_bank_decider(),
    codec=runner_bank_codec(),
    id_generator=id_gen,
    upcaster=runner_deposit_v1_to_v2_upcaster(),
  )
  let outcome = @testing.run_async_now(() => {
    runner.execute(stream_id, Withdraw(20))
  })
  assert_eq(outcome.state(), Some(Open(120)))
  // Raw v1 event in the store remains untouched.
  let raw = mem.read_stream_sync(stream_id)
  assert_eq(raw[1].event_type(), @eventing.EventType("account.deposited.v1"))
  assert_eq(raw[1].data(), @eventing.Payload::Json({ "amount": 40 }))
}

///|
test "DeciderRunner loads Snapshot at v5 and reads only tail events 6..=8 for equivalent state" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(50_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let snap_store = @memory.InMemorySnapshotStore()
  let stream_id = @eventing.StreamId("account-snap")
  let codec = runner_bank_codec()
  let snap_codec = runner_state_snapshot_codec()
  // Persist 8 events: Open(100) + 7 deposits of 10 => balance after v5 is 140, after v8 is 170.
  let history : ReadOnlyArray[RunnerEvent] = [
    Opened(100),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
    Deposited(amount=10, currency="USD"),
  ]
  let proposed : Array[@eventing.ProposedEvent] = []
  for i in 0..<history.length() {
    proposed.push(
      codec
      .encode(history[i])
      .to_proposed_event(event_id=@eventing.EventId("h-\{i + 1}")),
    )
  }
  ignore(
    mem.append_sync(
      stream_id,
      NoStream,
      ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
    ),
  )
  // Save snapshot at version 5 with state Open(140).
  snap_store.save_sync(
    snap_codec.encode_snapshot(
      stream_id~,
      stream_version=@eventing.StreamVersion(5L),
      state=Open(140),
      recorded_at=clock.now(),
    ),
  )
  let spy = SpyEventStore::new(mem)
  let (id_gen, _) = make_seq_id_gen("snap-run")
  let snap_cfg = @eventing.SnapshotConfig::read_only(
    store=snap_store,
    codec=snap_codec,
  )
  assert_eq(snap_cfg.policy(), @eventing.SnapshotPolicy::never())
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    snapshots=snap_cfg,
  )
  let outcome = @testing.run_async_now(() => {
    runner.execute(stream_id, Deposit(30))
  })
  assert_eq(outcome.state(), Some(Open(200)))
  // Verify read_stream started strictly at version 6 (skipping 1..=5).
  assert_eq(spy.read_from_versions, [Some(@eventing.StreamVersion(6L))])
  // Compare with folding full stream 1..=9 from initial without snapshot.
  let full_decider_state = runner_bank_decider().fold(
    mem
    .read_stream_sync(stream_id)
    .map(raw => try! codec.decode_stored(raw).data()),
  )
  assert_eq(outcome.state(), Some(full_decider_state))
}

///|
test "DeciderRunner saves snapshots on SnapshotPolicy and falls back cleanly on schema mismatch" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(60_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let snap_store = @memory.InMemorySnapshotStore()
  let stream_id = @eventing.StreamId("account-autosnap")
  let codec = runner_bank_codec()
  let snap_codec_v1 = runner_state_snapshot_codec(
    schema_version=@eventing.SchemaVersion::first(),
  )
  let (id_gen, _) = make_seq_id_gen("auto")
  let runner_v1 = @eventing.DeciderRunner(
    store=mem,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    snapshots=@eventing.SnapshotConfig(
      store=snap_store,
      codec=snap_codec_v1,
      clock=clock.clock(),
      policy=@eventing.SnapshotPolicy::every(3),
    ),
  )
  ignore(@testing.run_async_now(() => runner_v1.execute(stream_id, Open(50))))
  assert_eq(snap_store.load_sync(stream_id), None)
  ignore(
    @testing.run_async_now(() => runner_v1.execute(stream_id, Deposit(25))),
  )
  assert_eq(snap_store.load_sync(stream_id), None)
  clock.advance(500L)
  ignore(
    @testing.run_async_now(() => runner_v1.execute(stream_id, Deposit(25))),
  )
  // Version 3 reached => snapshot v1 persisted at stream_version 3 with balance 100.
  guard snap_store.load_sync(stream_id) is Some(snap_v1) else {
    fail("expected snapshot after 3rd event")
  }
  assert_eq(snap_v1.stream_version(), @eventing.StreamVersion(3L))
  assert_eq(snap_v1.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(snap_v1.recorded_at(), @eventing.Timestamp(60_500L))
  // Upgrade runner to snapshot schema v2; v1 snapshot must trigger full fallback without error
  // and write a fresh v2 snapshot once version 4 >= interval 3 from None.
  let spy = SpyEventStore::new(mem)
  let snap_codec_v2 = runner_state_snapshot_codec(
    schema_version=@eventing.SchemaVersion(2),
  )
  let runner_v2 = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    snapshots=@eventing.SnapshotConfig(
      store=snap_store,
      codec=snap_codec_v2,
      clock=clock.clock(),
      policy=@eventing.SnapshotPolicy::every(3),
    ),
  )
  let outcome_v2 = @testing.run_async_now(() => {
    runner_v2.execute(stream_id, Deposit(10))
  })
  assert_eq(outcome_v2.state(), Some(Open(110)))
  // Fallback read started from beginning (None).
  assert_eq(spy.read_from_versions, [None])
  guard snap_store.load_sync(stream_id) is Some(snap_v2) else {
    fail("expected upgraded v2 snapshot")
  }
  assert_eq(snap_v2.schema_version(), @eventing.SchemaVersion(2))
  assert_eq(snap_v2.stream_version(), @eventing.StreamVersion(4L))
}

///|
test "DeciderRunner surfaces SnapshotStore write failure without rolling back committed events" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(70_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let spy = SpyEventStore::new(mem)
  let failing_snaps = FailingSnapshotStore::{
    inner: @memory.InMemorySnapshotStore(),
    fail_on_save: true,
  }
  let (id_gen, _) = make_seq_id_gen("snap-fail")
  let stream_id = @eventing.StreamId("account-snap-fail")
  let runner = @eventing.DeciderRunner(
    store=spy,
    decider=runner_bank_decider(),
    codec=runner_bank_codec(),
    id_generator=id_gen,
    snapshots=@eventing.SnapshotConfig(
      store=failing_snaps,
      codec=runner_state_snapshot_codec(),
      clock=clock.clock(),
      policy=@eventing.SnapshotPolicy::always(),
    ),
  )
  try {
    ignore(@testing.run_async_now(() => runner.execute(stream_id, Open(50))))
    fail("expected snapshot save failure to propagate")
  } catch {
    @eventing.EventStoreError::StorageError(_) => {
      // Committed event remains persisted and append was called only once.
      assert_eq(spy.append_calls, 1)
      assert_eq(mem.read_stream_sync(stream_id).length(), 1)
      assert_eq(
        mem.stream_version_sync(stream_id),
        Some(@eventing.StreamVersion::first()),
      )
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
}

///|
test "DeciderRunner handles no_retry, snapshot at head, corrupt snapshot fallback, and encode CodecError" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(80_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let snap_store = @memory.InMemorySnapshotStore()
  let codec = runner_bank_codec()
  let snap_codec = runner_state_snapshot_codec()
  let stream_id = @eventing.StreamId("account-edge")
  // Seed 2 events: Open(100), Deposit(50) => Open(150) at v2.
  ignore(
    mem.append_sync(stream_id, NoStream, [
      codec
      .encode(Opened(100))
      .to_proposed_event(event_id=@eventing.EventId("edge-1")),
      codec
      .encode(Deposited(amount=50, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("edge-2")),
    ]),
  )
  // 1. Snapshot at exact stream head (v2) => tail read is empty, next append expects Exact(2).
  snap_store.save_sync(
    snap_codec.encode_snapshot(
      stream_id~,
      stream_version=@eventing.StreamVersion(2L),
      state=Open(150),
      recorded_at=clock.now(),
    ),
  )
  let head_spy = SpyEventStore::new(mem)
  let (id_gen, _) = make_seq_id_gen("edge-run")
  let head_runner = @eventing.DeciderRunner(
    store=head_spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    snapshots=@eventing.SnapshotConfig::read_only(
      store=snap_store,
      codec=snap_codec,
    ),
  )
  let head_out = @testing.run_async_now(() => {
    head_runner.execute(stream_id, Deposit(25))
  })
  assert_eq(head_out.state(), Some(Open(175)))
  assert_eq(head_spy.read_from_versions, [Some(@eventing.StreamVersion(3L))])
  // 2. Corrupt snapshot payload with matching schema_version falls back cleanly to full stream fold.
  snap_store.save_sync(
    @eventing.Snapshot(
      stream_id~,
      stream_version=@eventing.StreamVersion(3L),
      schema_version=@eventing.SchemaVersion::first(),
      payload=@eventing.Payload::Json({ "status": "corrupted" }),
      recorded_at=clock.now(),
    ),
  )
  let corrupt_spy = SpyEventStore::new(mem)
  let corrupt_runner = @eventing.DeciderRunner(
    store=corrupt_spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    snapshots=@eventing.SnapshotConfig::read_only(
      store=snap_store,
      codec=snap_codec,
    ),
  )
  let corrupt_out = @testing.run_async_now(() => {
    corrupt_runner.execute(stream_id, Withdraw(25))
  })
  assert_eq(corrupt_out.state(), Some(Open(150)))
  assert_eq(corrupt_spy.read_from_versions, [None])
  // 3. RetryPolicy::no_retry() propagates ConcurrencyConflict after 1 attempt without reloading.
  let no_retry_spy = SpyEventStore::new(mem, on_before_append=(_, backing) => {
    let cur = backing.stream_version_sync(stream_id).unwrap()
    let race = (try! codec.encode(Deposited(amount=1, currency="USD"))).to_proposed_event(
      event_id=try! @eventing.EventId("edge-race"),
    )
    ignore(backing.append_sync(stream_id, Exact(cur), [race]))
  })
  let no_retry_runner = @eventing.DeciderRunner(
    store=no_retry_spy,
    decider=runner_bank_decider(),
    codec~,
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy::no_retry(),
  )
  try {
    ignore(
      @testing.run_async_now(() => {
        no_retry_runner.execute(stream_id, Deposit(5))
      }),
    )
    fail("expected ConcurrencyConflict under no_retry")
  } catch {
    @eventing.EventStoreError::ConcurrencyConflict(..) => {
      assert_eq(no_retry_spy.append_calls, 1)
      assert_eq(no_retry_spy.read_from_versions.length(), 1)
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
  // 4. Encode CodecError fails immediately without calling append.
  let failing_codec : @eventing.EventCodec[RunnerEvent] = @eventing.EventCodec(
    encode=_ => raise @eventing.CodecError::EncodeFailed(reason="cannot encode"),
    decode=(et, p) => codec.decode(et, p),
  )
  let encode_spy = SpyEventStore::new(mem)
  let encode_runner = @eventing.DeciderRunner(
    store=encode_spy,
    decider=runner_bank_decider(),
    codec=failing_codec,
    id_generator=id_gen,
    retry_policy=@eventing.RetryPolicy(max_attempts=3),
  )
  try {
    ignore(
      @testing.run_async_now(() => {
        encode_runner.execute(@eventing.StreamId("account-enc-err"), Open(10))
      }),
    )
    fail("expected EventStoreError::CodecError on encode failure")
  } catch {
    @eventing.EventStoreError::CodecError(@eventing.CodecError::EncodeFailed(_)) =>
      assert_eq(encode_spy.append_calls, 0)
    err => fail("unexpected error: \{Repr(err)}")
  }
}
