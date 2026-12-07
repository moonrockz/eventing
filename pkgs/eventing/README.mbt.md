# moonrockz/eventing

Pure functional Event Sourcing primitives for MoonBit with zero external dependencies (MoonBit core
only), compiling and testing across all four targets (`wasm`, `wasm-gc`, `js`, and `native`).

## Packages

- `moonrockz/eventing` — validated domain primitives (`StreamId`, `StreamType`, `StreamVersion`,
  `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, `BatchSize`, `ExpectedVersion`,
  `ReadDirection`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`,
  `ContentType`, `Timestamp`, `Clock`, `IdGenerator`, `EventMetadata`, `Payload`, `ProposedEvent`,
  `StoredEvent`), pure `Decider`, `View`, `Reactor`, `Either`, bidirectional `EventCodec` and
  `Upcaster` pipelines, async `EventStore`, `CheckpointStore`, and `SnapshotStore` contracts,
  `DeciderRunner`, Live `project_stream`, and Checkpointed `CatchUpRunner`.
- `moonrockz/eventing/memory` — deterministic `InMemoryEventStore`, `InMemoryCheckpointStore`, and
  `InMemorySnapshotStore` with direct synchronous methods and async trait implementations.
- `moonrockz/eventing/testing` — zero-dependency pure BDD Given-When-Then `Decider` specification
  kit (`given`, `when`, `then_events`, `then_no_events`, `then_rejected`), deterministic
  `FakeClock`, `SequentialIdGenerator`, and `run_async_now`.

## Validated domain primitives

```mbt check
///|
test "validated primitives enforce invariants at construction" {
  let stream_id = @eventing.StreamId("account-42")
  let version = @eventing.StreamVersion::first()
  let metadata = @eventing.EventMetadata::empty()
    .with_correlation_id(Some(@eventing.CorrelationId("req-100")))
    .with_custom("tenant", "acme")
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 100 }),
    metadata~,
  )
  assert_eq(stream_id.as_string(), "account-42")
  assert_true(@eventing.ExpectedVersion::Exact(version).matches(Some(version)))
  assert_eq(proposed.event_id().as_string(), "evt-1")
  assert_eq(proposed.metadata().get("tenant"), Some("acme"))
}
```

## Pure Decider, View, Reactor, and BDD specifications

```mbt check
///|
enum ReadmeCmd {
  Open(Int32)
  Deposit(Int32)
  Close
}

///|
#derive(Eq, Debug)
enum ReadmeEvent {
  Opened(Int32)
  Deposited(amount~ : Int32, currency~ : String)
  Closed
}

///|
#derive(Eq, Debug)
enum ReadmeState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
enum ReadmeRejection {
  NotOpen
  NonPositive
}

///|
test "Decider, View, Reactor, and pure BDD kit evaluate without I/O" {
  let decider : @eventing.Decider[
    ReadmeCmd,
    ReadmeState,
    ReadmeEvent,
    ReadmeRejection,
  ] = @eventing.Decider(
    initial=Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(n), Unopened) =>
          if n < 0 {
            Err(NonPositive)
          } else {
            Ok([Opened(n)])
          }
        (Deposit(n), Open(_)) =>
          if n <= 0 {
            Err(NonPositive)
          } else {
            Ok([Deposited(amount=n, currency="USD")])
          }
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed(_)) => Ok([])
        _ => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(n)) => Open(n)
        (Open(b), Deposited(amount~, ..)) => Open(b + amount)
        (Open(b), Closed) => Closed(b)
        (s, _) => s
      }
    },
    is_terminal=state => state is Closed(_),
  )

  // Pure BDD Given-When-Then specifications with zero external dependencies.
  @testing.given(decider, []).when(Open(100)).then_events([Opened(100)])
  let deposit = @testing.given(decider, [Opened(100)]).when(Deposit(50))
  deposit.then_events([Deposited(amount=50, currency="USD")])
  assert_eq(deposit.state_after(), Open(150))
  @testing.given(decider, [Opened(100), Closed]).when(Close).then_no_events()
  @testing.given(decider, []).when(Deposit(10)).then_rejected(NotOpen)

  // Pure View fold and Reactor follow-up commands.
  let balance_view : @eventing.View[Int32, ReadmeEvent] = @eventing.View(
    initial=0,
    evolve=(total, evt) => {
      match evt {
        Opened(n) => n
        Deposited(amount~, ..) => total + amount
        Closed => total
      }
    },
  )
  let audit_reactor : @eventing.Reactor[ReadmeEvent, String] = @eventing.Reactor(react=evt => {
      match evt {
        Closed => ["archive-account"]
        _ => []
      }
    },
  )
  assert_eq(
    balance_view.fold([Opened(100), Deposited(amount=50, currency="USD")]),
    150,
  )
  assert_eq(audit_reactor.react(Closed), ["archive-account"])
}
```

## EventCodec, read-time Upcaster, DeciderRunner, and projections

```mbt check
///|
test "EventCodec, Upcaster, DeciderRunner, and projections compose end to end" {
  let opened_t = @eventing.EventType("account.opened.v1")
  let dep_v1_t = @eventing.EventType("account.deposited.v1")
  let dep_v2_t = @eventing.EventType("account.deposited.v2")
  let v2 = @eventing.SchemaVersion(2)

  let codec : @eventing.EventCodec[Int32] = @eventing.EventCodec(
    encode=amount => {
      @eventing.EncodedEvent(
        event_type=dep_v2_t,
        schema_version=v2,
        payload=@eventing.Payload::Json({
          "amount": amount.to_double(),
          "currency": "USD",
        }),
      )
    },
    decode=(event_type, payload) => {
      match (event_type, payload) {
        (t, @eventing.Payload::Json(Object(fields))) if t == opened_t ||
          t == dep_v2_t =>
          match fields.get("amount") {
            Some(Number(n, ..)) => n.to_int()
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type~,
                reason="missing amount",
              )
          }
        _ => raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )

  // Upgrade historical v1 deposits to v2 on read without mutating the event log.
  let upcaster = @eventing.Upcaster::for_event_type(dep_v1_t, payload => {
    match payload {
      @eventing.Payload::Json(Object(fields)) =>
        match fields.get("amount") {
          Some(Number(n, ..)) =>
            (
              dep_v2_t,
              @eventing.Payload::Json({ "amount": n, "currency": "USD" }),
            )
          _ =>
            raise @eventing.CodecError::UpcastFailed(
              event_type=dep_v1_t,
              reason="missing amount",
            )
        }
      _ =>
        raise @eventing.CodecError::UpcastFailed(
          event_type=dep_v1_t,
          reason="expected JSON object",
        )
    }
  })

  let fake_clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let ids = @testing.SequentialIdGenerator(prefix="evt")
  let store = @memory.InMemoryEventStore(clock=fake_clock.clock())
  let checkpoints = @memory.InMemoryCheckpointStore()
  let stream = @eventing.StreamId("account-42")
  let account_type = @eventing.StreamType("account")

  // Seed one legacy v1 event directly in the store.
  ignore(
    store.append_sync(
      stream,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=ids.next(),
          event_type=dep_v1_t,
          payload=@eventing.Payload::Json({ "amount": 100 }),
        ),
      ],
      stream_type=account_type,
    ),
  )

  // Execute a command through DeciderRunner (reads + upcasts v1 -> appends v2).
  let decider : @eventing.Decider[Int32, Int32, Int32, String] = @eventing.Decider(
    initial=0,
    decide=(delta, _balance) => {
      if delta <= 0 {
        Err("non-positive")
      } else {
        Ok([delta])
      }
    },
    evolve=(balance, delta) => balance + delta,
  )
  let runner = @eventing.DeciderRunner(
    store~,
    decider~,
    codec~,
    id_generator=ids.id_generator(),
    upcaster~,
    stream_type=account_type,
  )
  let outcome = @testing.run_async_now(() => runner.execute(stream, 50))
  assert_eq(outcome.state(), Some(150))

  // Compute a Live single-stream View projection.
  let view : @eventing.View[Int32, Int32] = @eventing.View(initial=0, evolve=(
    sum,
    delta,
  ) => sum + delta)
  let live_total = @testing.run_async_now(() => {
    @eventing.project_stream(store, stream, view, codec, upcaster~)
  })
  assert_eq(live_total, 150)

  // Catch up a durable projection with checkpoint persistence.
  let projected_total = Ref(0)
  let catch_up = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=@eventing.ProjectionName("account-totals"),
    batch_size=@eventing.BatchSize(10),
    codec~,
    upcaster~,
    stream_type=account_type,
    handler=@eventing.ProjectionHandler(batch => {
      for evt in batch {
        projected_total.val += evt.data()
      }
    }),
  )
  let summary = @testing.run_async_now(() => catch_up.catch_up_all())
  assert_eq(summary.events_processed(), 2)
  assert_eq(projected_total.val, 150)
}
```
