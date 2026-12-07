///|
priv enum RpCmd {
  Open(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  Close
}

///|
#derive(Eq, Debug)
priv enum RpEvent {
  Opened(Int32)
  Deposited(amount~ : Int32, currency~ : String)
  Withdrawn(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum RpState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
priv enum RpRejection {
  AlreadyOpen
  NotOpen
  NonPositive
  InsufficientFunds(balance~ : Int32, requested~ : Int32)
}

///|
#derive(Eq, Debug)
priv struct RpBalanceViewState {
  balance : Int32
  event_count : Int32
}

///|
fn rp_decider() -> @eventing.Decider[RpCmd, RpState, RpEvent, RpRejection] {
  @eventing.Decider(
    initial=RpState::Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(amount), Unopened) =>
          if amount < 0 {
            Err(NonPositive)
          } else {
            Ok([Opened(amount)])
          }
        (Open(_), _) => Err(AlreadyOpen)
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositive)
          } else {
            Ok([Deposited(amount~, currency="USD")])
          }
        (Deposit(_), _) => Err(NotOpen)
        (Withdraw(amount), Open(balance)) =>
          if amount <= 0 {
            Err(NonPositive)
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
fn rp_balance_view() -> @eventing.View[RpBalanceViewState, RpEvent] {
  @eventing.View(initial=RpBalanceViewState::{ balance: 0, event_count: 0, }, evolve=(
    state,
    event,
  ) => {
    match event {
      Opened(amount) =>
        RpBalanceViewState::{
          balance: amount,
          event_count: state.event_count + 1,
        }
      Deposited(amount~, ..) =>
        RpBalanceViewState::{
          balance: state.balance + amount,
          event_count: state.event_count + 1,
        }
      Withdrawn(amount) =>
        RpBalanceViewState::{
          balance: state.balance - amount,
          event_count: state.event_count + 1,
        }
      Closed =>
        RpBalanceViewState::{
          balance: state.balance,
          event_count: state.event_count + 1,
        }
    }
  })
}

///|
fn rp_codec() -> @eventing.EventCodec[RpEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v2_t = @eventing.EventType("account.deposited.v2")
  let withdrawn_t = @eventing.EventType("account.withdrawn.v1")
  let closed_t = @eventing.EventType("account.closed.v1")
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
        Closed =>
          @eventing.EncodedEvent(
            event_type=closed_t,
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
fn rp_upcaster() -> @eventing.Upcaster raise {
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
fn rp_state_snapshot_codec() -> @eventing.SnapshotCodec[RpState] raise {
  let snap_t = @eventing.EventType("rp.state.snapshot")
  @eventing.SnapshotCodec(
    encode=state => {
      match state {
        Unopened => @eventing.Payload::Json({ "status": "unopened" })
        Open(b) =>
          @eventing.Payload::Json({ "status": "open", "balance": b.to_double() })
        Closed(b) =>
          @eventing.Payload::Json({
            "status": "closed",
            "balance": b.to_double(),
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
                    reason="missing balance",
                  )
              }
            Some(String("closed")) =>
              match fields.get("balance") {
                Some(Number(n, ..)) => Closed(n.to_int())
                _ =>
                  raise @eventing.CodecError::MalformedPayload(
                    event_type=snap_t,
                    reason="missing balance",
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
fn rp_view_snapshot_codec() -> @eventing.SnapshotCodec[RpBalanceViewState] raise {
  let snap_t = @eventing.EventType("rp.view.snapshot")
  @eventing.SnapshotCodec(
    encode=state => {
      @eventing.Payload::Json({
        "balance": state.balance.to_double(),
        "event_count": state.event_count.to_double(),
      })
    },
    decode=payload => {
      match payload {
        @eventing.Payload::Json(Object(fields)) =>
          match (fields.get("balance"), fields.get("event_count")) {
            (Some(Number(b, ..)), Some(Number(c, ..))) =>
              RpBalanceViewState::{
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
priv struct RpSpyStore {
  inner : @memory.InMemoryEventStore
  mut append_calls : Int32
  read_from_versions : Array[@eventing.StreamVersion?]
  mut conflict_once_amount : Int32?
  mut conflict_always_amount : Int32?
  mut conflict_stream : @eventing.StreamId?
  mut conflict_counter : Int32
}

///|
fn RpSpyStore::new(inner : @memory.InMemoryEventStore) -> RpSpyStore {
  RpSpyStore::{
    inner,
    append_calls: 0,
    read_from_versions: [],
    conflict_once_amount: None,
    conflict_always_amount: None,
    conflict_stream: None,
    conflict_counter: 0,
  }
}

///|
impl @eventing.EventStore for RpSpyStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
  stream_type~,
) {
  self.append_calls += 1
  let inject_amount : Int32? = match self.conflict_always_amount {
    Some(amt) => Some(amt)
    None =>
      if self.append_calls == 1 {
        self.conflict_once_amount
      } else {
        None
      }
  }
  match (inject_amount, self.conflict_stream) {
    (Some(amount), Some(target_stream)) if target_stream == stream_id => {
      self.conflict_counter += 1
      let cur = self.inner.stream_version_sync(stream_id).unwrap()
      let prop = @eventing.ProposedEvent(
        event_id=try! @eventing.EventId("race-\{self.conflict_counter}"),
        event_type=try! @eventing.EventType("account.deposited.v2"),
        schema_version=try! @eventing.SchemaVersion(2),
        payload=@eventing.Payload::Json({
          "amount": amount.to_double(),
          "currency": "USD",
        }),
      )
      ignore(self.inner.append_sync(stream_id, Exact(cur), [prop]))
    }
    _ => ()
  }
  self.inner.append_sync(stream_id, expected_version, events, stream_type?)
}

///|
impl @eventing.EventStore for RpSpyStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_from_versions.push(options.from_version())
  self.inner.read_stream_sync(stream_id, options~)
}

///|
impl @eventing.EventStore for RpSpyStore with fn read_all(self, options~) {
  self.inner.read_all_sync(options~)
}

///|
impl @eventing.EventStore for RpSpyStore with fn stream_version(self, stream_id) {
  self.inner.stream_version_sync(stream_id)
}

///|
priv struct RpDurableProjection {
  positions : Array[@eventing.GlobalPosition]
  mut fail_on_position : @eventing.GlobalPosition?
}

///|
fn RpDurableProjection::new() -> RpDurableProjection {
  RpDurableProjection::{ positions: [], fail_on_position: None, }
}

///|
fn RpDurableProjection::handler(
  self : RpDurableProjection,
) -> @eventing.ProjectionHandler[RpEvent] {
  @eventing.ProjectionHandler(batch => {
    match self.fail_on_position {
      Some(fail_pos) =>
        for event in batch {
          if event.global_position() == fail_pos {
            raise @eventing.EventStoreError::StorageError(
              reason="durable write failed",
            )
          }
        }
      None => ()
    }
    for event in batch {
      self.positions.push(event.global_position())
    }
  })
}

///|
priv struct RunnersProjectionsWorld {
  clock : @testing.FakeClock
  mem : @memory.InMemoryEventStore
  spy : RpSpyStore
  checkpoints : @memory.InMemoryCheckpointStore
  snapshots : @memory.InMemorySnapshotStore
  durable : RpDurableProjection
  id_counter : Ref[Int32]
  mut retry_limit : Int32
  mut appends_before_action : Int32
  mut last_outcome : @eventing.CommandOutcome[RpState, RpEvent, RpRejection]?
  mut last_store_error : @eventing.EventStoreError?
  mut last_live_state : RpBalanceViewState?
  mut extra_seq : Int32
}

///|
fn RunnersProjectionsWorld::create() -> RunnersProjectionsWorld {
  let clock = @testing.FakeClock(initial=try! @eventing.Timestamp(10_000L))
  let mem = @memory.InMemoryEventStore(clock=clock.clock())
  let spy = RpSpyStore::new(mem)
  RunnersProjectionsWorld::{
    clock,
    mem,
    spy,
    checkpoints: @memory.InMemoryCheckpointStore(),
    snapshots: @memory.InMemorySnapshotStore(),
    durable: RpDurableProjection::new(),
    id_counter: { val: 0, },
    retry_limit: 3,
    appends_before_action: 0,
    last_outcome: None,
    last_store_error: None,
    last_live_state: None,
    extra_seq: 0,
  }
}

///|
fn RunnersProjectionsWorld::next_id_gen(
  self : RunnersProjectionsWorld,
) -> @eventing.IdGenerator {
  let counter = self.id_counter
  @eventing.IdGenerator(() => {
    counter.val += 1
    try! @eventing.EventId("acc-evt-\{counter.val}")
  })
}

///|
fn RunnersProjectionsWorld::run_command(
  self : RunnersProjectionsWorld,
  stream_name : String,
  cmd : RpCmd,
  use_snapshots~ : Bool = false,
) -> Unit raise {
  self.appends_before_action = self.spy.append_calls
  self.spy.read_from_versions.clear()
  self.last_outcome = None
  self.last_store_error = None
  let stream_id = @eventing.StreamId(stream_name)
  let retry_policy = @eventing.RetryPolicy(max_attempts=self.retry_limit)
  let snapshots : @eventing.SnapshotConfig[RpState]? = if use_snapshots {
    Some(
      @eventing.SnapshotConfig::read_only(
        store=self.snapshots,
        codec=rp_state_snapshot_codec(),
      ),
    )
  } else {
    None
  }
  let runner = @eventing.DeciderRunner(
    store=self.spy,
    decider=rp_decider(),
    codec=rp_codec(),
    id_generator=self.next_id_gen(),
    upcaster=rp_upcaster(),
    stream_type=@eventing.StreamType("account"),
    retry_policy~,
    snapshots?,
  )
  try {
    let outcome = @testing.run_async_now(() => runner.execute(stream_id, cmd))
    self.last_outcome = Some(outcome)
  } catch {
    @eventing.EventStoreError::ConcurrencyConflict(..) as err =>
      self.last_store_error = Some(err)
    @eventing.EventStoreError::StorageError(..) as err =>
      self.last_store_error = Some(err)
    @eventing.EventStoreError::CodecError(_) as err =>
      self.last_store_error = Some(err)
    @eventing.EventStoreError::DuplicateEventId(..) as err =>
      self.last_store_error = Some(err)
    @eventing.EventStoreError::InvalidStream(..) as err =>
      self.last_store_error = Some(err)
    err => raise err
  }
}

///|
fn RunnersProjectionsWorld::run_catch_up(
  self : RunnersProjectionsWorld,
  proj_name : String,
  batch_size : Int32,
) -> Unit raise {
  self.last_store_error = None
  let runner = @eventing.CatchUpRunner(
    store=self.mem,
    checkpoints=self.checkpoints,
    projection_name=@eventing.ProjectionName(proj_name),
    batch_size=@eventing.BatchSize(batch_size),
    codec=rp_codec(),
    upcaster=rp_upcaster(),
    stream_type=@eventing.StreamType("account"),
    handler=self.durable.handler(),
  )
  ignore(@testing.run_async_now(() => runner.catch_up_all())) catch {
    @eventing.EventStoreError::StorageError(..) as err =>
      self.last_store_error = Some(err)
    @eventing.EventStoreError::CodecError(_) as err =>
      self.last_store_error = Some(err)
    err => raise err
  }
}

///|
impl @moonspec.World for RunnersProjectionsWorld with fn configure(self, setup) {
  setup.given2(
    "a bank account runner with stream {string} opened with {int} and closed",
    fn(stream_name : String, amount : Int32) raise {
      self.run_command(stream_name, Open(amount))
      self.run_command(stream_name, Close)
      self.spy.append_calls = 0
    },
  )
  setup.given2("a bank account runner with stream {string} opened with {int}", fn(
    stream_name : String,
    amount : Int32,
  ) raise {
    self.run_command(stream_name, Open(amount))
    self.spy.append_calls = 0
  })
  setup.given3(
    "a bank account runner with stream {string} opened with {int} and retry limit {int}",
    fn(stream_name : String, amount : Int32, limit : Int32) raise {
      self.run_command(stream_name, Open(amount))
      self.spy.append_calls = 0
      self.retry_limit = limit
      self.spy.conflict_stream = Some(@eventing.StreamId(stream_name))
    },
  )
  setup.given1(
    "a concurrent deposit of {int} occurs before the first append attempt",
    fn(amount : Int32) { self.spy.conflict_once_amount = Some(amount) },
  )
  setup.given1("every append attempt faces a concurrent deposit of {int}", fn(
    amount : Int32,
  ) {
    self.spy.conflict_always_amount = Some(amount)
  })
  setup.given4(
    "stream {string} has {int} persisted events starting from {int} with seven deposits of {int}",
    fn(
      stream_name : String,
      total : Int32,
      initial : Int32,
      step_deposit : Int32,
    ) raise {
      let codec = rp_codec()
      let proposed : Array[@eventing.ProposedEvent] = [
        codec
        .encode(Opened(initial))
        .to_proposed_event(event_id=@eventing.EventId("seed-1")),
      ]
      for i in 2..<=total {
        proposed.push(
          codec
          .encode(Deposited(amount=step_deposit, currency="USD"))
          .to_proposed_event(event_id=@eventing.EventId("seed-\{i}")),
        )
      }
      ignore(
        self.mem.append_sync(
          @eventing.StreamId(stream_name),
          NoStream,
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          stream_type=@eventing.StreamType("account"),
        ),
      )
    },
  )
  setup.given3(
    "a Decider snapshot exists for {string} at version {int} with open balance {int}",
    fn(stream_name : String, ver : Int32, balance : Int32) raise {
      let snap = rp_state_snapshot_codec().encode_snapshot(
        stream_id=@eventing.StreamId(stream_name),
        stream_version=@eventing.StreamVersion(ver.to_int64()),
        state=Open(balance),
        recorded_at=self.clock.now(),
      )
      self.snapshots.save_sync(snap)
    },
  )
  setup.given4(
    "stream {string} has events opening with {int}, depositing {int} via v1, and withdrawing {int}",
    fn(
      stream_name : String,
      open_amt : Int32,
      dep_amt : Int32,
      wd_amt : Int32,
    ) raise {
      ignore(
        self.mem.append_sync(
          @eventing.StreamId(stream_name),
          NoStream,
          [
            @eventing.ProposedEvent(
              event_id=@eventing.EventId("live-1"),
              event_type=@eventing.EventType("account.opened.v1"),
              payload=@eventing.Payload::Json({
                "balance": open_amt.to_double(),
              }),
            ),
            @eventing.ProposedEvent(
              event_id=@eventing.EventId("live-2"),
              event_type=@eventing.EventType("account.deposited.v1"),
              payload=@eventing.Payload::Json({ "amount": dep_amt.to_double() }),
            ),
            @eventing.ProposedEvent(
              event_id=@eventing.EventId("live-3"),
              event_type=@eventing.EventType("account.withdrawn.v1"),
              payload=@eventing.Payload::Json({ "amount": wd_amt.to_double() }),
            ),
          ],
          stream_type=@eventing.StreamType("account"),
        ),
      )
    },
  )
  setup.given4(
    "stream {string} has {int} persisted events starting from {int} with four deposits of {int}",
    fn(
      stream_name : String,
      total : Int32,
      initial : Int32,
      step_deposit : Int32,
    ) raise {
      let codec = rp_codec()
      let proposed : Array[@eventing.ProposedEvent] = [
        codec
        .encode(Opened(initial))
        .to_proposed_event(event_id=@eventing.EventId("lv-1")),
      ]
      for i in 2..<=total {
        proposed.push(
          codec
          .encode(Deposited(amount=step_deposit, currency="USD"))
          .to_proposed_event(event_id=@eventing.EventId("lv-\{i}")),
        )
      }
      ignore(
        self.mem.append_sync(
          @eventing.StreamId(stream_name),
          NoStream,
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          stream_type=@eventing.StreamType("account"),
        ),
      )
    },
  )
  setup.given4(
    "a Live balance snapshot exists for {string} at version {int} with balance {int} and {int} events",
    fn(
      stream_name : String,
      ver : Int32,
      balance : Int32,
      event_count : Int32,
    ) raise {
      let snap = rp_view_snapshot_codec().encode_snapshot(
        stream_id=@eventing.StreamId(stream_name),
        stream_version=@eventing.StreamVersion(ver.to_int64()),
        state=RpBalanceViewState::{ balance, event_count, },
        recorded_at=self.clock.now(),
      )
      self.snapshots.save_sync(snap)
    },
  )
  setup.given2(
    "an event store with {int} account events and {int} order event",
    fn(account_count : Int32, order_count : Int32) raise {
      let codec = rp_codec()
      let acc_stream = @eventing.StreamId("account-cu")
      let acc_type = @eventing.StreamType("account")
      let ord_type = @eventing.StreamType("order")
      ignore(
        self.mem.append_sync(
          acc_stream,
          NoStream,
          [
            codec
            .encode(Opened(100))
            .to_proposed_event(event_id=@eventing.EventId("cu-a-1")),
          ],
          stream_type=acc_type,
        ),
      )
      for o in 1..<=order_count {
        ignore(
          self.mem.append_sync(
            @eventing.StreamId("order-\{o}"),
            NoStream,
            [
              @eventing.ProposedEvent(
                event_id=@eventing.EventId("cu-o-\{o}"),
                event_type=@eventing.EventType("order.placed.v1"),
                payload=@eventing.Payload::Json({ "total": 10 }),
              ),
            ],
            stream_type=ord_type,
          ),
        )
      }
      for i in 2..<=account_count {
        let ver = self.mem.stream_version_sync(acc_stream).unwrap()
        ignore(
          self.mem.append_sync(
            acc_stream,
            Exact(ver),
            [
              codec
              .encode(Deposited(amount=10, currency="USD"))
              .to_proposed_event(event_id=@eventing.EventId("cu-a-\{i}")),
            ],
            stream_type=acc_type,
          ),
        )
      }
    },
  )
  setup.given2(
    "an event store with {int} account events processed by {string}",
    fn(account_count : Int32, proj_name : String) raise {
      let codec = rp_codec()
      let acc_stream = @eventing.StreamId("account-fail-cu")
      let acc_type = @eventing.StreamType("account")
      let proposed : Array[@eventing.ProposedEvent] = [
        codec
        .encode(Opened(100))
        .to_proposed_event(event_id=@eventing.EventId("fc-1")),
      ]
      for i in 2..<=account_count {
        proposed.push(
          codec
          .encode(Deposited(amount=10, currency="USD"))
          .to_proposed_event(event_id=@eventing.EventId("fc-\{i}")),
        )
      }
      ignore(
        self.mem.append_sync(
          acc_stream,
          NoStream,
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          stream_type=acc_type,
        ),
      )
      self.run_catch_up(proj_name, 2)
    },
  )
  setup.given2(
    "{int} more account events are appended while the durable handler fails on global position {int}",
    fn(count : Int32, fail_pos : Int32) raise {
      let codec = rp_codec()
      let acc_stream = @eventing.StreamId("account-fail-cu")
      let acc_type = @eventing.StreamType("account")
      let ver = self.mem.stream_version_sync(acc_stream).unwrap()
      let proposed : Array[@eventing.ProposedEvent] = []
      for _ in 1..<=count {
        self.extra_seq += 1
        proposed.push(
          codec
          .encode(Deposited(amount=20, currency="USD"))
          .to_proposed_event(
            event_id=@eventing.EventId("fc-extra-\{self.extra_seq}"),
          ),
        )
      }
      ignore(
        self.mem.append_sync(
          acc_stream,
          Exact(ver),
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          stream_type=acc_type,
        ),
      )
      self.durable.fail_on_position = Some(
        @eventing.GlobalPosition(fail_pos.to_int64()),
      )
    },
  )
  setup.when1("I execute Close on stream {string}", fn(
    stream_name : String,
  ) raise {
    self.run_command(stream_name, Close)
  })
  setup.when2("I execute Withdraw of {int} on stream {string}", fn(
    amount : Int32,
    stream_name : String,
  ) raise {
    self.run_command(stream_name, Withdraw(amount))
  })
  setup.when2("I execute Deposit of {int} on stream {string}", fn(
    amount : Int32,
    stream_name : String,
  ) raise {
    self.run_command(stream_name, Deposit(amount))
  })
  setup.when2(
    "I execute Deposit of {int} on stream {string} with snapshots enabled",
    fn(amount : Int32, stream_name : String) raise {
      self.run_command(stream_name, Deposit(amount), use_snapshots=true)
    },
  )
  setup.when1("I run a Live balance projection over stream {string}", fn(
    stream_name : String,
  ) raise {
    self.spy.read_from_versions.clear()
    let state = @testing.run_async_now(() => {
      @eventing.project_stream(
        self.spy,
        @eventing.StreamId(stream_name),
        rp_balance_view(),
        rp_codec(),
        upcaster=rp_upcaster(),
        batch_size=@eventing.BatchSize(2),
      )
    })
    self.last_live_state = Some(state)
  })
  setup.when1(
    "I run a Live balance projection over stream {string} with snapshots enabled",
    fn(stream_name : String) raise {
      self.spy.read_from_versions.clear()
      let source = @eventing.SnapshotSource(
        store=self.snapshots,
        codec=rp_view_snapshot_codec(),
      )
      let state = @testing.run_async_now(() => {
        @eventing.project_stream(
          self.spy,
          @eventing.StreamId(stream_name),
          rp_balance_view(),
          rp_codec(),
          upcaster=rp_upcaster(),
          snapshots=source,
        )
      })
      self.last_live_state = Some(state)
    },
  )
  setup.when2("I run the {string} catch-up projection with batch size {int}", fn(
    proj_name : String,
    batch_size : Int32,
  ) raise {
    self.run_catch_up(proj_name, batch_size)
  })
  setup.when1(
    "{int} more account events are appended and the projection restarts",
    fn(count : Int32) raise {
      let codec = rp_codec()
      let acc_stream = @eventing.StreamId("account-cu")
      let acc_type = @eventing.StreamType("account")
      let ver = self.mem.stream_version_sync(acc_stream).unwrap()
      let proposed : Array[@eventing.ProposedEvent] = []
      for _ in 0..<count {
        self.extra_seq += 1
        proposed.push(
          codec
          .encode(Deposited(amount=15, currency="USD"))
          .to_proposed_event(
            event_id=@eventing.EventId("cu-more-\{self.extra_seq}"),
          ),
        )
      }
      ignore(
        self.mem.append_sync(
          acc_stream,
          Exact(ver),
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          stream_type=acc_type,
        ),
      )
    },
  )
  setup.when1("the handler failure is cleared and I re-run {string}", fn(
    proj_name : String,
  ) raise {
    self.durable.fail_on_position = None
    self.run_catch_up(proj_name, 2)
  })
  setup.then1("the command outcome is NoOp with balance {int}", fn(
    balance : Int32,
  ) raise {
    @expect.expect(self.last_outcome).to_equal(
      Some(@eventing.CommandOutcome::NoOp(state=Closed(balance))),
    )
  })
  setup.then1(
    "the command outcome is Rejected for insufficient funds with balance {int}",
    fn(balance : Int32) raise {
      guard self.last_outcome
        is Some(Rejected(rejection=InsufficientFunds(balance=b, ..))) else {
        fail("expected InsufficientFunds rejection")
      }
      @expect.expect(b).to_equal(balance)
    },
  )
  setup.then1("the command outcome is Accepted with open balance {int}", fn(
    balance : Int32,
  ) raise {
    guard self.last_outcome is Some(Accepted(state=Open(b), events~)) else {
      fail("expected Accepted Open state")
    }
    @expect.expect_all(s => {
      s.expect(b).to_equal(balance)
      s.expect(events.length()).to_equal(1)
    })
  })
  setup.then0("the event store recorded no additional append", fn() raise {
    @expect.expect(self.spy.append_calls).to_equal(self.appends_before_action)
  })
  setup.then1("the runner attempted {int} appends", fn(expected : Int32) raise {
    @expect.expect(self.spy.append_calls).to_equal(expected)
  })
  setup.then1(
    "command execution fails with ConcurrencyConflict on stream {string}",
    fn(stream_name : String) raise {
      guard self.last_store_error is Some(ConcurrencyConflict(stream_id~, ..)) else {
        fail("expected ConcurrencyConflict")
      }
      @expect.expect(stream_id).to_equal(@eventing.StreamId(stream_name))
    },
  )
  setup.then1("stream reads started from version {int}", fn(
    expected_ver : Int32,
  ) raise {
    @expect.expect(self.spy.read_from_versions.length()).to_equal(1)
    @expect.expect(self.spy.read_from_versions[0]).to_equal(
      Some(@eventing.StreamVersion(expected_ver.to_int64())),
    )
  })
  setup.then2("the Live balance is {int} across {int} events", fn(
    balance : Int32,
    event_count : Int32,
  ) raise {
    @expect.expect(self.last_live_state).to_equal(
      Some(RpBalanceViewState::{ balance, event_count, }),
    )
  })
  setup.then2("the checkpoint for {string} is at global position {int}", fn(
    proj_name : String,
    pos : Int32,
  ) raise {
    @expect.expect(
      self.checkpoints.load_sync(@eventing.ProjectionName(proj_name)),
    ).to_equal(Some(@eventing.GlobalPosition(pos.to_int64())))
  })
  setup.then1(
    "the durable projection processed {int} account events without replaying prior positions",
    fn(expected_count : Int32) raise {
      @expect.expect(self.durable.positions.length()).to_equal(expected_count)
      // Verify strictly increasing global positions (no duplicates/replays).
      for i in 1..<self.durable.positions.length() {
        @expect.expect(
          self.durable.positions[i] > self.durable.positions[i - 1],
        ).to_be_true()
      }
    },
  )
  setup.then2(
    "catch-up fails with StorageError and checkpoint for {string} remains {int}",
    fn(proj_name : String, expected_pos : Int32) raise {
      let is_storage_err = match self.last_store_error {
        Some(StorageError(_)) => true
        _ => false
      }
      @expect.expect_all(s => {
        s.expect(is_storage_err).to_be_true()
        s
        .expect(self.checkpoints.load_sync(@eventing.ProjectionName(proj_name)))
        .to_equal(Some(@eventing.GlobalPosition(expected_pos.to_int64())))
      })
    },
  )
}

///|
let runners_and_projections_feature : String =
  #|Feature: DeciderRunner command execution and Live and Checkpointed projection runners
  #|
  #|  Scenario: Accepted idempotent no-op skips store append
  #|    Given a bank account runner with stream "account-42" opened with 100 and closed
  #|    When I execute Close on stream "account-42"
  #|    Then the command outcome is NoOp with balance 100
  #|    And the event store recorded no additional append
  #|
  #|  Scenario: Domain rejection skips store append
  #|    Given a bank account runner with stream "account-42" opened with 100
  #|    When I execute Withdraw of 250 on stream "account-42"
  #|    Then the command outcome is Rejected for insufficient funds with balance 100
  #|    And the event store recorded no additional append
  #|
  #|  Scenario: Concurrency conflict retries within configured RetryPolicy and succeeds
  #|    Given a bank account runner with stream "account-42" opened with 100 and retry limit 2
  #|    And a concurrent deposit of 25 occurs before the first append attempt
  #|    When I execute Deposit of 50 on stream "account-42"
  #|    Then the command outcome is Accepted with open balance 175
  #|    And the runner attempted 2 appends
  #|
  #|  Scenario: Concurrency conflict propagates once RetryPolicy is exhausted
  #|    Given a bank account runner with stream "account-42" opened with 100 and retry limit 2
  #|    And every append attempt faces a concurrent deposit of 1
  #|    When I execute Deposit of 50 on stream "account-42"
  #|    Then command execution fails with ConcurrencyConflict on stream "account-42"
  #|    And the runner attempted 2 appends
  #|
  #|  Scenario: Snapshot accelerates DeciderRunner reload without changing folded state
  #|    Given stream "account-42" has 8 persisted events starting from 100 with seven deposits of 10
  #|    And a Decider snapshot exists for "account-42" at version 5 with open balance 140
  #|    When I execute Deposit of 30 on stream "account-42" with snapshots enabled
  #|    Then the command outcome is Accepted with open balance 200
  #|    And stream reads started from version 6
  #|
  #|  Scenario: Live projection computes current read state without checkpointing
  #|    Given stream "account-42" has events opening with 100, depositing 50 via v1, and withdrawing 20
  #|    When I run a Live balance projection over stream "account-42"
  #|    Then the Live balance is 130 across 3 events
  #|
  #|  Scenario: Live projection resumes from a Snapshot carrying state and version
  #|    Given stream "account-42" has 5 persisted events starting from 100 with four deposits of 25
  #|    And a Live balance snapshot exists for "account-42" at version 3 with balance 150 and 3 events
  #|    When I run a Live balance projection over stream "account-42" with snapshots enabled
  #|    Then the Live balance is 200 across 5 events
  #|    And stream reads started from version 4
  #|
  #|  Scenario: Catch-up projection resumes strictly after its saved checkpoint with durable handler state
  #|    Given an event store with 3 account events and 1 order event
  #|    When I run the "account-balances" catch-up projection with batch size 2
  #|    And 2 more account events are appended and the projection restarts
  #|    And I run the "account-balances" catch-up projection with batch size 2
  #|    Then the checkpoint for "account-balances" is at global position 6
  #|    And the durable projection processed 5 account events without replaying prior positions
  #|
  #|  Scenario: Failed catch-up batch does not advance checkpoint
  #|    Given an event store with 3 account events processed by "account-balances"
  #|    And 2 more account events are appended while the durable handler fails on global position 5
  #|    When I run the "account-balances" catch-up projection with batch size 2
  #|    Then catch-up fails with StorageError and checkpoint for "account-balances" remains 3
  #|    When the handler failure is cleared and I re-run "account-balances"
  #|    Then the checkpoint for "account-balances" is at global position 5
  #|    And the durable projection processed 5 account events without replaying prior positions
  #|

///|
test "acceptance: DeciderRunner and Live and Checkpointed projection runners" {
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(
      "features/runners_and_projections.feature", runners_and_projections_feature,
    ),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(RunnersProjectionsWorld::create, options)
}
