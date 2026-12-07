///|
priv enum ProjEvent {
  Opened(Int32)
  Deposited(amount~ : Int32, currency~ : String)
  Withdrawn(Int32)
}

///|
#derive(Eq, Debug)
priv struct BalanceReadModel {
  balance : Int32
  event_count : Int32
}

///|
fn proj_balance_view() -> @eventing.View[BalanceReadModel, ProjEvent] {
  @eventing.View(initial=BalanceReadModel::{ balance: 0, event_count: 0, }, evolve=(
    state,
    event,
  ) => {
    match event {
      Opened(amount) =>
        BalanceReadModel::{
          balance: amount,
          event_count: state.event_count + 1,
        }
      Deposited(amount~, ..) =>
        BalanceReadModel::{
          balance: state.balance + amount,
          event_count: state.event_count + 1,
        }
      Withdrawn(amount) =>
        BalanceReadModel::{
          balance: state.balance - amount,
          event_count: state.event_count + 1,
        }
    }
  })
}

///|
fn proj_event_codec() -> @eventing.EventCodec[ProjEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v2_t = @eventing.EventType("account.deposited.v2")
  let withdrawn_t = @eventing.EventType("account.withdrawn.v1")
  let v2 = @eventing.SchemaVersion(2)
  @eventing.EventCodec(
    encode=evt => {
      match evt {
        Opened(amount) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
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
            payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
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
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )
}

///|
fn proj_deposit_upcaster() -> @eventing.Upcaster raise {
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
              reason="missing amount",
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
fn balance_snapshot_codec(
  schema_version~ : @eventing.SchemaVersion = @eventing.SchemaVersion::first(),
) -> @eventing.SnapshotCodec[BalanceReadModel] raise {
  let snap_t = @eventing.EventType("balance.view.snapshot")
  @eventing.SnapshotCodec(
    schema_version~,
    encode=model => {
      @eventing.Payload::Json({
        "balance": model.balance.to_double(),
        "event_count": model.event_count.to_double(),
      })
    },
    decode=payload => {
      match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match (fields.get("balance"), fields.get("event_count")) {
            (Some(Number(b, ..)), Some(Number(c, ..))) =>
              BalanceReadModel::{
                balance: b.to_int(),
                event_count: c.to_int(),
              }
            _ =>
              raise @eventing.CodecError::MalformedPayload(
                event_type=snap_t,
                reason="missing fields",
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
priv struct ReadSpyStore {
  inner : @memory.InMemoryEventStore
  from_versions : Array[@eventing.StreamVersion?]
}

///|
impl @eventing.EventStore for ReadSpyStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.inner.append_sync(stream_id, expected_version, events, stream_type?)
}

///|
impl @eventing.EventStore for ReadSpyStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.from_versions.push(options.from_version())
  self.inner.read_stream_sync(stream_id, options~)
}

///|
impl @eventing.EventStore for ReadSpyStore with fn read_all(self, options~) {
  self.inner.read_all_sync(options~)
}

///|
impl @eventing.EventStore for ReadSpyStore with fn stream_version(
  self,
  stream_id,
) {
  self.inner.stream_version_sync(stream_id)
}

///|
priv struct DurableLedgerStore {
  balances : Map[@eventing.StreamId, Int32]
  delivered_positions : Array[@eventing.GlobalPosition]
  mut fail_on_position : @eventing.GlobalPosition?
}

///|
fn DurableLedgerStore::new() -> DurableLedgerStore {
  DurableLedgerStore::{
    balances: Map([]),
    delivered_positions: [],
    fail_on_position: None,
  }
}

///|
fn DurableLedgerStore::handler(
  self : DurableLedgerStore,
) -> @eventing.ProjectionHandler[ProjEvent] {
  @eventing.ProjectionHandler(batch => {
    match self.fail_on_position {
      Some(fail_pos) =>
        for event in batch {
          if event.global_position() == fail_pos {
            raise @eventing.EventStoreError::StorageError(
              reason="simulated durable projection write failure",
            )
          }
        }
      None => ()
    }
    for event in batch {
      let sid = event.stream_id()
      let current = self.balances.get(sid).unwrap_or(0)
      let next = match event.data() {
        Opened(amount) => amount
        Deposited(amount~, ..) => current + amount
        Withdrawn(amount) => current - amount
      }
      self.balances[sid] = next
      self.delivered_positions.push(event.global_position())
    }
  })
}

///|
test "Live project_stream folds pure View from initial with pagination and upcasting" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let stream_id = @eventing.StreamId("account-live")
  let view = proj_balance_view()
  let codec = proj_event_codec()
  let upcaster = proj_deposit_upcaster()
  // Absent stream returns initial state.
  let empty_state = @testing.run_async_now(() => {
    @eventing.project_stream(store, stream_id, view, codec, upcaster~)
  })
  assert_eq(empty_state, BalanceReadModel::{ balance: 0, event_count: 0, })
  // Append 5 events including a legacy v1 deposit.
  let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("l-1"),
      event_type=@eventing.EventType("account.opened.v1"),
      payload=@eventing.Payload::Json({ "balance": 100 }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("l-2"),
      event_type=@eventing.EventType("account.deposited.v1"),
      payload=@eventing.Payload::Json({ "amount": 50 }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("l-3"),
      event_type=@eventing.EventType("account.withdrawn.v1"),
      payload=@eventing.Payload::Json({ "amount": 20 }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("l-4"),
      event_type=@eventing.EventType("account.deposited.v2"),
      schema_version=@eventing.SchemaVersion(2),
      payload=@eventing.Payload::Json({ "amount": 70, "currency": "USD" }),
    ),
    @eventing.ProposedEvent(
      event_id=@eventing.EventId("l-5"),
      event_type=@eventing.EventType("account.withdrawn.v1"),
      payload=@eventing.Payload::Json({ "amount": 10 }),
    ),
  ]
  ignore(store.append_sync(stream_id, NoStream, batch))
  let unpaginated = @testing.run_async_now(() => {
    @eventing.project_stream(store, stream_id, view, codec, upcaster~)
  })
  let paginated = @testing.run_async_now(() => {
    @eventing.project_stream(
      store,
      stream_id,
      view,
      codec,
      upcaster~,
      batch_size=@eventing.BatchSize(2),
    )
  })
  assert_eq(unpaginated, BalanceReadModel::{ balance: 190, event_count: 5, })
  assert_eq(paginated, unpaginated)
  // Historical v1 deposit in store was not mutated by upcasting.
  assert_eq(
    store.read_stream_sync(stream_id)[1].event_type(),
    @eventing.EventType("account.deposited.v1"),
  )
}

///|
test "Live project_stream resumes from Snapshot (state, version) and falls back on schema mismatch" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(2_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let snap_store = @memory.InMemorySnapshotStore()
  let stream_id = @eventing.StreamId("account-live-snap")
  let view = proj_balance_view()
  let codec = proj_event_codec()
  let batch : ReadOnlyArray[@eventing.ProposedEvent] = [
    codec
    .encode(Opened(100))
    .to_proposed_event(event_id=@eventing.EventId("s-1")),
    codec
    .encode(Deposited(amount=50, currency="USD"))
    .to_proposed_event(event_id=@eventing.EventId("s-2")),
    codec
    .encode(Withdrawn(20))
    .to_proposed_event(event_id=@eventing.EventId("s-3")),
    codec
    .encode(Deposited(amount=30, currency="USD"))
    .to_proposed_event(event_id=@eventing.EventId("s-4")),
    codec
    .encode(Withdrawn(10))
    .to_proposed_event(event_id=@eventing.EventId("s-5")),
  ]
  ignore(mem.append_sync(stream_id, NoStream, batch))
  let snap_codec = balance_snapshot_codec()
  // Snapshot at version 3 holds balance 130, event_count 3.
  snap_store.save_sync(
    snap_codec.encode_snapshot(
      stream_id~,
      stream_version=@eventing.StreamVersion(3L),
      state=BalanceReadModel::{ balance: 130, event_count: 3, },
      recorded_at=clock.now(),
    ),
  )
  let spy = ReadSpyStore::{ inner: mem, from_versions: [], }
  let source = @eventing.SnapshotSource(store=snap_store, codec=snap_codec)
  assert_eq(source.codec().schema_version(), @eventing.SchemaVersion::first())
  let from_snap = @testing.run_async_now(() => {
    @eventing.project_stream(
      spy,
      stream_id,
      view,
      codec,
      batch_size=@eventing.BatchSize(2),
      snapshots=source,
    )
  })
  let from_initial = @testing.run_async_now(() => {
    @eventing.project_stream(mem, stream_id, view, codec)
  })
  assert_eq(from_snap, from_initial)
  assert_eq(from_snap, BalanceReadModel::{ balance: 150, event_count: 5, })
  // Only events 4..=5 were read after snapshot v3.
  assert_eq(spy.from_versions, [
    Some(@eventing.StreamVersion(4L)),
    Some(@eventing.StreamVersion(6L)),
  ])
  // Incompatible snapshot schema falls back cleanly to folding from initial.
  let spy_fallback = ReadSpyStore::{ inner: mem, from_versions: [], }
  let v2_source = @eventing.SnapshotSource(
    store=snap_store,
    codec=balance_snapshot_codec(schema_version=@eventing.SchemaVersion(2)),
  )
  let fallback_res = @testing.run_async_now(() => {
    @eventing.project_stream(
      spy_fallback,
      stream_id,
      view,
      codec,
      snapshots=v2_source,
    )
  })
  assert_eq(fallback_res, from_initial)
  assert_eq(spy_fallback.from_versions, [None])
}

///|
test "CatchUpRunner resumes across restarts with durable handler state and filters by StreamType" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(3_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let checkpoints = @memory.InMemoryCheckpointStore()
  let durable = DurableLedgerStore::new()
  let proj_name = @eventing.ProjectionName("account-balances")
  let account_type = @eventing.StreamType("account")
  let order_type = @eventing.StreamType("order")
  let codec = proj_event_codec()
  let upcaster = proj_deposit_upcaster()
  let runner1 = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(2),
    codec~,
    upcaster~,
    stream_type=account_type,
    handler=durable.handler(),
  )
  assert_eq(runner1.projection_name(), proj_name)
  assert_eq(runner1.batch_size(), @eventing.BatchSize(2))
  assert_eq(runner1.stream_type(), Some(account_type))
  // Empty store does not call handler or save a checkpoint.
  let empty_summary = @testing.run_async_now(() => runner1.catch_up_all())
  assert_eq(empty_summary.events_processed(), 0)
  assert_eq(empty_summary.last_position(), None)
  assert_eq(checkpoints.load_sync(proj_name), None)
  // Append interleaved account and order events (global positions 1..=4).
  let acc_a = @eventing.StreamId("account-a")
  let acc_b = @eventing.StreamId("account-b")
  let order_1 = @eventing.StreamId("order-1")
  ignore(
    store.append_sync(
      acc_a,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("p-1"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 100 }),
        ),
      ],
      stream_type=account_type,
    ),
  )
  ignore(
    store.append_sync(
      order_1,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("ord-1"),
          event_type=@eventing.EventType("order.placed.v1"),
          payload=@eventing.Payload::Json({ "total": 999 }),
        ),
      ],
      stream_type=order_type,
    ),
  )
  ignore(
    store.append_sync(
      acc_a,
      Exact(@eventing.StreamVersion::first()),
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("p-2"),
          event_type=@eventing.EventType("account.deposited.v1"),
          payload=@eventing.Payload::Json({ "amount": 50 }),
        ),
      ],
      stream_type=account_type,
    ),
  )
  ignore(
    store.append_sync(
      acc_b,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("p-3"),
          event_type=@eventing.EventType("account.opened.v1"),
          payload=@eventing.Payload::Json({ "balance": 200 }),
        ),
      ],
      stream_type=account_type,
    ),
  )
  // First catch_up_once delivers 2 account events (global positions 1 and 3, skipping order at 2).
  let step1 = @testing.run_async_now(() => runner1.catch_up_once())
  assert_eq(step1.events_processed(), 2)
  assert_eq(step1.last_position(), Some(@eventing.GlobalPosition(3L)))
  assert_eq(
    checkpoints.load_sync(proj_name),
    Some(@eventing.GlobalPosition(3L)),
  )
  // Finish remaining account event at global position 4.
  let step2 = @testing.run_async_now(() => runner1.catch_up_all())
  assert_eq(step2.events_processed(), 1)
  assert_eq(step2.last_position(), Some(@eventing.GlobalPosition(4L)))
  assert_eq(durable.balances.get(acc_a), Some(150))
  assert_eq(durable.balances.get(acc_b), Some(200))
  // Simulate process restart: append new events 5 and 6 and construct a brand-new CatchUpRunner.
  ignore(
    store.append_sync(
      acc_a,
      Exact(@eventing.StreamVersion(2L)),
      [
        codec
        .encode(Withdrawn(40))
        .to_proposed_event(event_id=@eventing.EventId("p-4")),
      ],
      stream_type=account_type,
    ),
  )
  ignore(
    store.append_sync(
      acc_b,
      Exact(@eventing.StreamVersion::first()),
      [
        codec
        .encode(Deposited(amount=75, currency="USD"))
        .to_proposed_event(event_id=@eventing.EventId("p-5")),
      ],
      stream_type=account_type,
    ),
  )
  let runner_restarted = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(2),
    codec~,
    upcaster~,
    stream_type=account_type,
    handler=durable.handler(),
  )
  let after_restart = @testing.run_async_now(() => {
    runner_restarted.catch_up_all()
  })
  assert_eq(after_restart.events_processed(), 2)
  assert_eq(after_restart.last_position(), Some(@eventing.GlobalPosition(6L)))
  assert_eq(
    checkpoints.load_sync(proj_name),
    Some(@eventing.GlobalPosition(6L)),
  )
  // Prior read-model state through pos 4 was preserved and updated with pos 5 & 6.
  assert_eq(durable.balances.get(acc_a), Some(110))
  assert_eq(durable.balances.get(acc_b), Some(275))
  assert_eq(durable.delivered_positions, [
    @eventing.GlobalPosition(1L),
    @eventing.GlobalPosition(3L),
    @eventing.GlobalPosition(4L),
    @eventing.GlobalPosition(5L),
    @eventing.GlobalPosition(6L),
  ])
}

///|
test "CatchUpRunner preserves checkpoint when handler or codec fails on a batch" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(4_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let checkpoints = @memory.InMemoryCheckpointStore()
  let durable = DurableLedgerStore::new()
  let proj_name = @eventing.ProjectionName("resilient-balances")
  let codec = proj_event_codec()
  let stream_id = @eventing.StreamId("account-fail")
  // Seed events 1..=3 and process them.
  ignore(
    store.append_sync(stream_id, NoStream, [
      codec
      .encode(Opened(100))
      .to_proposed_event(event_id=@eventing.EventId("f-1")),
      codec
      .encode(Deposited(amount=20, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("f-2")),
      codec
      .encode(Deposited(amount=30, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("f-3")),
    ]),
  )
  let runner = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(2),
    codec~,
    handler=durable.handler(),
  )
  let initial = @testing.run_async_now(() => runner.catch_up_all())
  assert_eq(initial.events_processed(), 3)
  assert_eq(
    checkpoints.load_sync(proj_name),
    Some(@eventing.GlobalPosition(3L)),
  )
  assert_eq(durable.balances.get(stream_id), Some(150))
  // Append events 4..=5 and arm handler failure on position 5.
  ignore(
    store.append_sync(stream_id, Exact(@eventing.StreamVersion(3L)), [
      codec
      .encode(Deposited(amount=10, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("f-4")),
      codec
      .encode(Deposited(amount=40, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("f-5")),
    ]),
  )
  durable.fail_on_position = Some(@eventing.GlobalPosition(5L))
  try {
    ignore(@testing.run_async_now(() => runner.catch_up_all()))
    fail("expected handler failure on batch 4..=5")
  } catch {
    @eventing.EventStoreError::StorageError(_) => {
      // Checkpoint MUST remain at 3.
      assert_eq(
        checkpoints.load_sync(proj_name),
        Some(@eventing.GlobalPosition(3L)),
      )
      assert_eq(durable.balances.get(stream_id), Some(150))
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
  // Clear failure and re-run; events 4..=5 are retried cleanly and checkpoint advances to 5.
  durable.fail_on_position = None
  let recovered = @testing.run_async_now(() => runner.catch_up_all())
  assert_eq(recovered.events_processed(), 2)
  assert_eq(recovered.last_position(), Some(@eventing.GlobalPosition(5L)))
  assert_eq(
    checkpoints.load_sync(proj_name),
    Some(@eventing.GlobalPosition(5L)),
  )
  assert_eq(durable.balances.get(stream_id), Some(200))
  // Append an unknown event type at position 6 => CodecError leaves checkpoint at 5.
  ignore(
    store.append_sync(stream_id, Exact(@eventing.StreamVersion(5L)), [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("f-6"),
        event_type=@eventing.EventType("account.unknown.v9"),
        payload=@eventing.Payload::Json({ "x": 1 }),
      ),
    ]),
  )
  try {
    ignore(@testing.run_async_now(() => runner.catch_up_once()))
    fail("expected CodecError on unknown event type")
  } catch {
    @eventing.EventStoreError::CodecError(
      @eventing.CodecError::UnknownEventType(..),
    ) => {
      assert_eq(
        checkpoints.load_sync(proj_name),
        Some(@eventing.GlobalPosition(5L)),
      )
      assert_eq(durable.balances.get(stream_id), Some(200))
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
}

///|
test "CatchUpRunner catch_up_all commits succeeded batch before later batch fails" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(5_000L))
  let store = @memory.InMemoryEventStore(clock=clock.clock())
  let checkpoints = @memory.InMemoryCheckpointStore()
  let durable = DurableLedgerStore::new()
  let proj_name = @eventing.ProjectionName("partial-progress")
  let codec = proj_event_codec()
  let stream_id = @eventing.StreamId("account-partial")
  ignore(
    store.append_sync(stream_id, NoStream, [
      codec
      .encode(Opened(100))
      .to_proposed_event(event_id=@eventing.EventId("pp-1")),
      codec
      .encode(Deposited(amount=10, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("pp-2")),
      codec
      .encode(Deposited(amount=20, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("pp-3")),
      codec
      .encode(Deposited(amount=30, currency="USD"))
      .to_proposed_event(event_id=@eventing.EventId("pp-4")),
    ]),
  )
  // Batch 1 (pos 1..=2) succeeds; batch 2 (pos 3..=4) fails on pos 4.
  durable.fail_on_position = Some(@eventing.GlobalPosition(4L))
  let runner = @eventing.CatchUpRunner(
    store~,
    checkpoints~,
    projection_name=proj_name,
    batch_size=@eventing.BatchSize(2),
    codec~,
    handler=durable.handler(),
  )
  try {
    ignore(@testing.run_async_now(() => runner.catch_up_all()))
    fail("expected batch 2 to fail")
  } catch {
    @eventing.EventStoreError::StorageError(_) => {
      assert_eq(
        checkpoints.load_sync(proj_name),
        Some(@eventing.GlobalPosition(2L)),
      )
      assert_eq(durable.balances.get(stream_id), Some(110))
    }
    err => fail("unexpected error: \{Repr(err)}")
  }
  // Clear failure and resume: only batch 2 (pos 3..=4) runs; pos 1..=2 are never replayed.
  durable.fail_on_position = None
  let res = @testing.run_async_now(() => runner.catch_up_all())
  assert_eq(res.events_processed(), 2)
  assert_eq(res.last_position(), Some(@eventing.GlobalPosition(4L)))
  assert_eq(durable.balances.get(stream_id), Some(160))
  assert_eq(durable.delivered_positions, [
    @eventing.GlobalPosition(1L),
    @eventing.GlobalPosition(2L),
    @eventing.GlobalPosition(3L),
    @eventing.GlobalPosition(4L),
  ])
}
