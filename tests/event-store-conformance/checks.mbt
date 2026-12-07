///|
priv enum ConfBankCmd {
  Open(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  Close
}

///|
#derive(Eq, Debug)
priv enum ConfBankEvent {
  Opened(Int32)
  Deposited(amount~ : Int32, currency~ : String)
  Withdrawn(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum ConfBankState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
priv enum ConfBankRejection {
  AlreadyOpen
  NotOpen
  NonPositive
  InsufficientFunds(balance~ : Int32, requested~ : Int32)
}

///|
#derive(Eq, Debug)
priv struct ConfBalanceView {
  balance : Int32
  event_count : Int32
}

///|
fn conf_bank_decider() -> @eventing.Decider[
  ConfBankCmd,
  ConfBankState,
  ConfBankEvent,
  ConfBankRejection,
] {
  @eventing.Decider(
    initial=ConfBankState::Unopened,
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
fn conf_balance_view() -> @eventing.View[ConfBalanceView, ConfBankEvent] {
  @eventing.View(initial=ConfBalanceView::{ balance: 0, event_count: 0, }, evolve=(
    state,
    event,
  ) => {
    match event {
      Opened(amount) =>
        ConfBalanceView::{
          balance: amount,
          event_count: state.event_count + 1,
        }
      Deposited(amount~, ..) =>
        ConfBalanceView::{
          balance: state.balance + amount,
          event_count: state.event_count + 1,
        }
      Withdrawn(amount) =>
        ConfBalanceView::{
          balance: state.balance - amount,
          event_count: state.event_count + 1,
        }
      Closed =>
        ConfBalanceView::{
          balance: state.balance,
          event_count: state.event_count + 1,
        }
    }
  })
}

///|
fn conf_bank_codec() -> @eventing.EventCodec[ConfBankEvent] raise {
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
fn conf_deposit_upcaster() -> @eventing.Upcaster raise {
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
fn conf_state_snapshot_codec(
  schema_version~ : @eventing.SchemaVersion = @eventing.SchemaVersion::first(),
) -> @eventing.SnapshotCodec[ConfBankState] raise {
  let snap_t = @eventing.EventType("conformance.bank.state")
  @eventing.SnapshotCodec(
    schema_version~,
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
fn conf_view_snapshot_codec(
  schema_version~ : @eventing.SchemaVersion = @eventing.SchemaVersion::first(),
) -> @eventing.SnapshotCodec[ConfBalanceView] raise {
  let snap_t = @eventing.EventType("conformance.balance.view")
  @eventing.SnapshotCodec(
    schema_version~,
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
              ConfBalanceView::{ balance: b.to_int(), event_count: c.to_int(), }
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
fn sample_json_event(
  event_id : String,
  event_type : String,
  amount : Int32,
) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(event_id),
    event_type=@eventing.EventType(event_type),
    payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
  )
}

///|
/// Conformance check 1: Optimistic concurrency (`ExpectedVersion::NoStream`, `Exact`,
/// `StreamExists`, `Any`), empty batches, `stream_version`, atomic conflict rejection, and
/// `StreamType` consistency on existing streams.
pub async fn[ES : @eventing.EventStore, CS, SS] check_optimistic_concurrency(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let stream = @eventing.StreamId("account-occ-1")
    let account_type = @eventing.StreamType("account")
    let order_type = @eventing.StreamType("order")

    // Absent stream reports None version.
    @expect.expect(store.stream_version(stream)).to_equal(None)

    // Empty batch on absent stream with NoStream succeeds without creating stream.
    let empty_absent = store.append(
      stream,
      NoStream,
      [],
      stream_type=Some(account_type),
    )
    @expect.expect_all(s => {
      s.expect(empty_absent.stream_id()).to_equal(stream)
      s.expect(empty_absent.next_expected_version()).to_equal(None)
      s.expect(empty_absent.recorded_events().length()).to_equal(0)
    })
    @expect.expect(store.stream_version(stream)).to_equal(None)

    // StreamExists and Exact(1) fail on absent stream (including empty batch).
    let mut saw_stream_exists_conflict = false
    try
      ignore(
        store.append(
          stream,
          StreamExists,
          [sample_json_event("occ-fail-1", "account.opened.v1", 10)],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=StreamExists,
        actual=None,
      ) => {
        @expect.expect(stream_id).to_equal(stream)
        saw_stream_exists_conflict = true
      }
      err =>
        fail("unexpected error on StreamExists absent stream: \{Repr(err)}")
    } noraise {
      _ =>
        fail("expected ConcurrencyConflict for StreamExists on absent stream")
    }
    @expect.expect(saw_stream_exists_conflict).to_be_true()

    let v1 = @eventing.StreamVersion::first()
    let mut saw_exact_absent_conflict = false
    try ignore(store.append(stream, Exact(v1), [], stream_type=None)) catch {
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected~,
        actual=None,
      ) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream)
          s.expect(expected).to_equal(@eventing.ExpectedVersion::Exact(v1))
        })
        saw_exact_absent_conflict = true
      }
      err => fail("unexpected error on Exact(1) absent stream: \{Repr(err)}")
    } noraise {
      _ => fail("expected ConcurrencyConflict for Exact(1) on absent stream")
    }
    @expect.expect(saw_exact_absent_conflict).to_be_true()

    // NoStream succeeds and assigns version 1.
    let res1 = store.append(
      stream,
      NoStream,
      [sample_json_event("occ-1", "account.opened.v1", 100)],
      stream_type=Some(account_type),
    )
    @expect.expect_all(s => {
      s.expect(res1.next_expected_version()).to_equal(Some(v1))
      s.expect(res1.recorded_events().length()).to_equal(1)
      s.expect(res1.recorded_events()[0].stream_version()).to_equal(v1)
      s
      .expect(res1.last_global_position())
      .to_equal(Some(res1.recorded_events()[0].global_position()))
    })
    @expect.expect(store.stream_version(stream)).to_equal(Some(v1))

    // NoStream fails on existing stream with distinct EventId.
    let mut saw_nostream_conflict = false
    try
      ignore(
        store.append(
          stream,
          NoStream,
          [sample_json_event("occ-conflict-ns", "account.opened.v1", 200)],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=NoStream,
        actual~,
      ) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream)
          s.expect(actual).to_equal(Some(v1))
        })
        saw_nostream_conflict = true
      }
      err => fail("unexpected error on NoStream existing stream: \{Repr(err)}")
    } noraise {
      _ => fail("expected ConcurrencyConflict for NoStream on existing stream")
    }
    @expect.expect(saw_nostream_conflict).to_be_true()

    // Exact(1) succeeds with 2 events -> advances to version 3; omitting stream_type preserves "account".
    let res2 = store.append(
      stream,
      Exact(v1),
      [
        sample_json_event("occ-2", "account.deposited.v2", 50),
        sample_json_event("occ-3", "account.deposited.v2", 25),
      ],
      stream_type=None,
    )
    let v3 = @eventing.StreamVersion(3L)
    @expect.expect_all(s => {
      s.expect(res2.next_expected_version()).to_equal(Some(v3))
      s.expect(res2.recorded_events().length()).to_equal(2)
      s
      .expect(res2.recorded_events()[0].stream_type())
      .to_equal(Some(account_type))
      s.expect(res2.recorded_events()[1].stream_version()).to_equal(v3)
    })

    // Stale Exact(1) with new events fails atomically without mutating stream.
    let mut saw_stale_conflict = false
    try
      ignore(
        store.append(
          stream,
          Exact(v1),
          [
            sample_json_event("occ-stale-1", "account.deposited.v2", 1),
            sample_json_event("occ-stale-2", "account.deposited.v2", 2),
          ],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected~,
        actual~,
      ) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream)
          s.expect(expected).to_equal(@eventing.ExpectedVersion::Exact(v1))
          s.expect(actual).to_equal(Some(v3))
        })
        saw_stale_conflict = true
      }
      err => fail("unexpected error on stale Exact(1): \{Repr(err)}")
    } noraise {
      _ => fail("expected ConcurrencyConflict for stale Exact(1)")
    }
    @expect.expect(saw_stale_conflict).to_be_true()
    @expect.expect(store.stream_version(stream)).to_equal(Some(v3))

    // Empty batch on existing stream with matching Exact(3) preserves state.
    let empty_existing = store.append(stream, Exact(v3), [], stream_type=None)
    @expect.expect_all(s => {
      s.expect(empty_existing.next_expected_version()).to_equal(Some(v3))
      s.expect(empty_existing.recorded_events().length()).to_equal(0)
    })

    // StreamExists and Any succeed on existing stream.
    let res3 = store.append(
      stream,
      StreamExists,
      [sample_json_event("occ-4", "account.deposited.v2", 10)],
      stream_type=Some(account_type),
    )
    let v4 = @eventing.StreamVersion(4L)
    @expect.expect(res3.next_expected_version()).to_equal(Some(v4))

    let res4 = store.append(
      stream,
      Any,
      [sample_json_event("occ-5", "account.deposited.v2", 5)],
      stream_type=None,
    )
    let v5 = @eventing.StreamVersion(5L)
    @expect.expect(res4.next_expected_version()).to_equal(Some(v5))

    // Any also succeeds on a brand-new stream.
    let any_stream = @eventing.StreamId("account-occ-any")
    let res_any = store.append(
      any_stream,
      Any,
      [sample_json_event("occ-any-1", "account.opened.v1", 10)],
      stream_type=None,
    )
    @expect.expect(res_any.next_expected_version()).to_equal(Some(v1))

    // Conflicting StreamType on existing stream raises InvalidStream.
    let mut saw_invalid_stream = false
    try
      ignore(
        store.append(
          stream,
          Exact(v5),
          [sample_json_event("occ-wrong-type", "account.deposited.v2", 1)],
          stream_type=Some(order_type),
        ),
      )
    catch {
      @eventing.EventStoreError::InvalidStream(stream_id~, ..) => {
        @expect.expect(stream_id).to_equal(stream)
        saw_invalid_stream = true
      }
      err => fail("unexpected error on conflicting StreamType: \{Repr(err)}")
    } noraise {
      _ =>
        fail(
          "expected InvalidStream when changing existing stream's StreamType",
        )
    }
    @expect.expect(saw_invalid_stream).to_be_true()
  })
}

///|
/// Conformance check 2: Contiguous stream ordering, `Forward` and `Backward` pagination,
/// deterministic `Clock` timestamping, and lossless JSON/Binary payload and `EventMetadata`
/// round-trips.
pub async fn[ES : @eventing.EventStore, CS, SS] check_stream_ordering_and_pagination(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let clock = fixture.clock()
    let stream = @eventing.StreamId("account-order-1")
    let account_type = @eventing.StreamType("account")

    // Absent stream reads empty.
    let absent = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(),
    )
    @expect.expect(absent.length()).to_equal(0)

    let t0 = clock.now()
    let corr = @eventing.CorrelationId("corr-42")
    let caus = @eventing.CausationId("caus-99")
    let meta = @eventing.EventMetadata::empty()
      .with_correlation_id(Some(corr))
      .with_causation_id(Some(caus))
      .with_custom("actor", "teller-7")
      .with_custom("region", "us-central")
    let bin_bytes = Bytes::from_array([b'\x00', b'\x01', b'\x7F', b'\xFF'])
    let bin_ct = @eventing.ContentType("application/octet-stream")
    let schema_v2 = @eventing.SchemaVersion(2)

    let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("ord-1"),
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "balance": 100 }),
        metadata=meta,
      ),
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("ord-2"),
        event_type=@eventing.EventType("account.attachment.v2"),
        schema_version=schema_v2,
        payload=@eventing.Payload::Binary(bin_bytes, content_type=bin_ct),
      ),
      sample_json_event("ord-3", "account.deposited.v2", 30),
    ]
    let res1 = store.append(
      stream,
      NoStream,
      batch1,
      stream_type=Some(account_type),
    )

    clock.advance(5_000L)
    let t1 = clock.now()
    let res2 = store.append(
      stream,
      Exact(@eventing.StreamVersion(3L)),
      [
        sample_json_event("ord-4", "account.deposited.v2", 40),
        sample_json_event("ord-5", "account.deposited.v2", 50),
      ],
      stream_type=Some(account_type),
    )

    // Full forward read verifies contiguous versions, strict global order, timestamps, payloads, metadata.
    let all_forward = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(),
    )
    @expect.expect(all_forward.length()).to_equal(5)
    for i in 0..<5 {
      let expected_v = @eventing.StreamVersion((i + 1).to_int64())
      @expect.expect(all_forward[i].stream_version()).to_equal(expected_v)
      if i > 0 {
        @expect.expect(
          all_forward[i - 1].global_position() <
          all_forward[i].global_position(),
        ).to_be_true()
      }
    }
    @expect.expect_all(s => {
      s.expect(all_forward[0].recorded_at()).to_equal(t0)
      s.expect(all_forward[2].recorded_at()).to_equal(t0)
      s.expect(all_forward[3].recorded_at()).to_equal(t1)
      s.expect(all_forward[4].recorded_at()).to_equal(t1)
      s.expect(all_forward[0].metadata()).to_equal(meta)
      s.expect(all_forward[1].schema_version()).to_equal(schema_v2)
      s
      .expect(all_forward[1].data())
      .to_equal(@eventing.Payload::Binary(bin_bytes, content_type=bin_ct))
      s
      .expect(res1.recorded_events()[0].global_position())
      .to_equal(all_forward[0].global_position())
      s
      .expect(res2.recorded_events()[1].global_position())
      .to_equal(all_forward[4].global_position())
    })

    // Forward pagination with batch_size=2 and from_version.
    let bs2 = @eventing.BatchSize(2)
    let f_page1 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(batch_size=bs2),
    )
    let f_page2 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(3L),
        batch_size=bs2,
      ),
    )
    let f_page3 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(5L),
        batch_size=bs2,
      ),
    )
    let f_past = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(99L),
      ),
    )
    @expect.expect_all(s => {
      s
      .expect(f_page1.map(e => e.stream_version().to_int64()))
      .to_equal([1L, 2L])
      s
      .expect(f_page2.map(e => e.stream_version().to_int64()))
      .to_equal([3L, 4L])
      s.expect(f_page3.map(e => e.stream_version().to_int64())).to_equal([5L])
      s.expect(f_past.length()).to_equal(0)
    })

    // Backward full read, clamped from_version, and backward pagination.
    let all_backward = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(direction=Backward),
    )
    let b_clamped = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(99L),
        direction=Backward,
      ),
    )
    let b_page1 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(direction=Backward, batch_size=bs2),
    )
    let b_page2 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(3L),
        direction=Backward,
        batch_size=bs2,
      ),
    )
    let b_page3 = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(
        from_version=@eventing.StreamVersion(1L),
        direction=Backward,
        batch_size=bs2,
      ),
    )
    @expect.expect_all(s => {
      s
      .expect(all_backward.map(e => e.stream_version().to_int64()))
      .to_equal([5L, 4L, 3L, 2L, 1L])
      s
      .expect(b_clamped.map(e => e.stream_version().to_int64()))
      .to_equal([5L, 4L, 3L, 2L, 1L])
      s
      .expect(b_page1.map(e => e.stream_version().to_int64()))
      .to_equal([5L, 4L])
      s
      .expect(b_page2.map(e => e.stream_version().to_int64()))
      .to_equal([3L, 2L])
      s.expect(b_page3.map(e => e.stream_version().to_int64())).to_equal([1L])
    })
  })
}

///|
/// Conformance check 3: Idempotent `EventId` append retry (at `NoStream` and `Exact(v)`, even
/// after later appends) and atomic `EventStoreError::DuplicateEventId` rejection for intra-batch
/// duplicates and conflicting `EventId` reuse.
pub async fn[ES : @eventing.EventStore, CS, SS] check_idempotent_retry_and_duplicate_ids(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let stream_a = @eventing.StreamId("account-idem-a")
    let stream_b = @eventing.StreamId("account-idem-b")
    let account_type = @eventing.StreamType("account")

    // Intra-batch duplicate EventId fails atomically before mutating storage.
    let mut saw_intra_dup = false
    try
      ignore(
        store.append(
          stream_a,
          NoStream,
          [
            sample_json_event("dup-in-batch", "account.opened.v1", 100),
            sample_json_event("dup-in-batch", "account.deposited.v2", 50),
          ],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream_a)
          s.expect(event_id).to_equal(@eventing.EventId("dup-in-batch"))
        })
        saw_intra_dup = true
      }
      err => fail("unexpected error on intra-batch duplicate: \{Repr(err)}")
    } noraise {
      _ => fail("expected DuplicateEventId for intra-batch duplicate")
    }
    @expect.expect(saw_intra_dup).to_be_true()
    @expect.expect(store.stream_version(stream_a)).to_equal(None)

    // Initial NoStream commit of 2 events.
    let batch1 : ReadOnlyArray[@eventing.ProposedEvent] = [
      sample_json_event("idem-1", "account.opened.v1", 100),
      sample_json_event("idem-2", "account.deposited.v2", 50),
    ]
    let first_res = store.append(
      stream_a,
      NoStream,
      batch1,
      stream_type=Some(account_type),
    )

    // Idempotent retry at NoStream returns identical AppendResult without duplicating.
    let retry_ns = store.append(
      stream_a,
      NoStream,
      batch1,
      stream_type=Some(account_type),
    )
    @expect.expect(retry_ns).to_equal(first_res)
    @expect.expect(store.stream_version(stream_a)).to_equal(
      Some(@eventing.StreamVersion(2L)),
    )

    // Second batch at Exact(2), followed by a third batch at Exact(4).
    let batch2 : ReadOnlyArray[@eventing.ProposedEvent] = [
      sample_json_event("idem-3", "account.deposited.v2", 20),
      sample_json_event("idem-4", "account.deposited.v2", 30),
    ]
    let second_res = store.append(
      stream_a,
      Exact(@eventing.StreamVersion(2L)),
      batch2,
      stream_type=Some(account_type),
    )
    let third_res = store.append(
      stream_a,
      Exact(@eventing.StreamVersion(4L)),
      [sample_json_event("idem-5", "account.deposited.v2", 10)],
      stream_type=Some(account_type),
    )
    @expect.expect(third_res.next_expected_version()).to_equal(
      Some(@eventing.StreamVersion(5L)),
    )

    // Retrying batch2 at Exact(2) AFTER batch3 already committed still returns second_res cleanly.
    let retry_exact = store.append(
      stream_a,
      Exact(@eventing.StreamVersion(2L)),
      batch2,
      stream_type=None,
    )
    @expect.expect(retry_exact).to_equal(second_res)
    @expect.expect(store.stream_version(stream_a)).to_equal(
      Some(@eventing.StreamVersion(5L)),
    )

    // Conflicting reuse of an already-committed EventId on another stream raises DuplicateEventId.
    let mut saw_cross_stream_dup = false
    try
      ignore(
        store.append(
          stream_b,
          NoStream,
          [sample_json_event("idem-1", "account.opened.v1", 999)],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream_b)
          s.expect(event_id).to_equal(@eventing.EventId("idem-1"))
        })
        saw_cross_stream_dup = true
      }
      err => fail("unexpected error on cross-stream duplicate: \{Repr(err)}")
    } noraise {
      _ => fail("expected DuplicateEventId for cross-stream EventId reuse")
    }
    @expect.expect(saw_cross_stream_dup).to_be_true()
    @expect.expect(store.stream_version(stream_b)).to_equal(None)

    // Conflicting reuse at current stream tip raises DuplicateEventId.
    let mut saw_tip_dup = false
    try
      ignore(
        store.append(
          stream_a,
          Exact(@eventing.StreamVersion(5L)),
          [sample_json_event("idem-2", "account.deposited.v2", 1)],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream_a)
          s.expect(event_id).to_equal(@eventing.EventId("idem-2"))
        })
        saw_tip_dup = true
      }
      err => fail("unexpected error on tip duplicate: \{Repr(err)}")
    } noraise {
      _ => fail("expected DuplicateEventId for tip EventId reuse")
    }
    @expect.expect(saw_tip_dup).to_be_true()

    // Mismatched EventId sequence at stale Exact(2) raises ConcurrencyConflict (not idempotent).
    let mut saw_mismatch_conflict = false
    try
      ignore(
        store.append(
          stream_a,
          Exact(@eventing.StreamVersion(2L)),
          [
            sample_json_event("idem-3", "account.deposited.v2", 20),
            sample_json_event("idem-DIFFERENT", "account.deposited.v2", 30),
          ],
          stream_type=Some(account_type),
        ),
      )
    catch {
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected~,
        actual~,
      ) => {
        @expect.expect_all(s => {
          s.expect(stream_id).to_equal(stream_a)
          s
          .expect(expected)
          .to_equal(
            @eventing.ExpectedVersion::Exact(@eventing.StreamVersion(2L)),
          )
          s.expect(actual).to_equal(Some(@eventing.StreamVersion(5L)))
        })
        saw_mismatch_conflict = true
      }
      err => fail("unexpected error on mismatched stale retry: \{Repr(err)}")
    } noraise {
      _ => fail("expected ConcurrencyConflict for mismatched stale retry")
    }
    @expect.expect(saw_mismatch_conflict).to_be_true()
  })
}

///|
/// Conformance check 4: Global log `read_all` strictly increasing `GlobalPosition` order,
/// exclusive `after_position` cursor pagination, and `StreamType` category filtering across
/// interleaved typed and untyped streams.
pub async fn[ES : @eventing.EventStore, CS, SS] check_read_all_ordering_and_filtering(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let account_type = @eventing.StreamType("account")
    let order_type = @eventing.StreamType("order")

    // Empty store returns no events.
    @expect.expect(store.read_all(options=@eventing.ReadAllOptions()).length()).to_equal(
      0,
    )

    ignore(
      store.append(
        @eventing.StreamId("account-g-1"),
        NoStream,
        [sample_json_event("g-a1", "account.opened.v1", 100)],
        stream_type=Some(account_type),
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("order-g-1"),
        NoStream,
        [sample_json_event("g-o1", "order.placed.v1", 50)],
        stream_type=Some(order_type),
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("audit-g-1"),
        NoStream,
        [sample_json_event("g-u1", "audit.logged.v1", 1)],
        stream_type=None,
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("account-g-2"),
        NoStream,
        [
          sample_json_event("g-a2", "account.opened.v1", 200),
          sample_json_event("g-a3", "account.deposited.v2", 40),
        ],
        stream_type=Some(account_type),
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("order-g-1"),
        Exact(@eventing.StreamVersion::first()),
        [sample_json_event("g-o2", "order.paid.v1", 50)],
        stream_type=Some(order_type),
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("account-g-1"),
        Exact(@eventing.StreamVersion::first()),
        [sample_json_event("g-a4", "account.deposited.v2", 15)],
        stream_type=Some(account_type),
      ),
    )

    // Full global log order across all streams.
    let all = store.read_all(options=@eventing.ReadAllOptions())
    @expect.expect(all.length()).to_equal(7)
    @expect.expect(all.map(e => e.event_id().as_string())).to_equal([
      "g-a1", "g-o1", "g-u1", "g-a2", "g-a3", "g-o2", "g-a4",
    ])
    for i in 1..<all.length() {
      @expect.expect(all[i - 1].global_position() < all[i].global_position()).to_be_true()
    }

    // Exclusive after_position pagination with batch_size=3.
    let bs3 = @eventing.BatchSize(3)
    let page1 = store.read_all(options=@eventing.ReadAllOptions(batch_size=bs3))
    let page2 = store.read_all(
      options=@eventing.ReadAllOptions(
        after_position=page1[page1.length() - 1].global_position(),
        batch_size=bs3,
      ),
    )
    let page3 = store.read_all(
      options=@eventing.ReadAllOptions(
        after_position=page2[page2.length() - 1].global_position(),
        batch_size=bs3,
      ),
    )
    let page4 = store.read_all(
      options=@eventing.ReadAllOptions(
        after_position=page3[page3.length() - 1].global_position(),
        batch_size=bs3,
      ),
    )
    @expect.expect_all(s => {
      s
      .expect(page1.map(e => e.event_id().as_string()))
      .to_equal(["g-a1", "g-o1", "g-u1"])
      s
      .expect(page2.map(e => e.event_id().as_string()))
      .to_equal(["g-a2", "g-a3", "g-o2"])
      s.expect(page3.map(e => e.event_id().as_string())).to_equal(["g-a4"])
      s.expect(page4.length()).to_equal(0)
    })

    // StreamType filtering + pagination skips interleaved non-matching events cleanly.
    let bs2 = @eventing.BatchSize(2)
    let acc_p1 = store.read_all(
      options=@eventing.ReadAllOptions(stream_type=account_type, batch_size=bs2),
    )
    let acc_p2 = store.read_all(
      options=@eventing.ReadAllOptions(
        after_position=acc_p1[acc_p1.length() - 1].global_position(),
        stream_type=account_type,
        batch_size=bs2,
      ),
    )
    let acc_p3 = store.read_all(
      options=@eventing.ReadAllOptions(
        after_position=acc_p2[acc_p2.length() - 1].global_position(),
        stream_type=account_type,
        batch_size=bs2,
      ),
    )
    @expect.expect_all(s => {
      s
      .expect(acc_p1.map(e => e.event_id().as_string()))
      .to_equal(["g-a1", "g-a2"])
      s
      .expect(acc_p2.map(e => e.event_id().as_string()))
      .to_equal(["g-a3", "g-a4"])
      s.expect(acc_p3.length()).to_equal(0)
    })
  })
}

///|
/// Conformance check 5: Read-time `Upcaster` schema evolution upgrades historical events during
/// decoding and Live projection without mutating the persisted event log.
pub async fn[ES : @eventing.EventStore, CS, SS] check_read_time_upcasting(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let stream = @eventing.StreamId("account-upcast-1")
    let account_type = @eventing.StreamType("account")
    let v1_type = @eventing.EventType("account.deposited.v1")
    let v1_payload = @eventing.Payload::Json({ "amount": 250 })

    ignore(
      store.append(
        stream,
        NoStream,
        [
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("up-1"),
            event_type=@eventing.EventType("account.opened.v1"),
            payload=@eventing.Payload::Json({ "balance": 100 }),
          ),
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("up-2"),
            event_type=v1_type,
            payload=v1_payload,
          ),
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("up-3"),
            event_type=@eventing.EventType("account.deposited.v2"),
            schema_version=@eventing.SchemaVersion(2),
            payload=@eventing.Payload::Json({ "amount": 50, "currency": "EUR" }),
          ),
        ],
        stream_type=Some(account_type),
      ),
    )

    let codec = conf_bank_codec()
    let upcaster = conf_deposit_upcaster()
    let upcasting_codec = codec.with_upcaster(upcaster)

    // Reading through upcasting codec decodes v1 as v2 USD without touching v2 EUR.
    let raw_before = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(),
    )
    let decoded : Array[ConfBankEvent] = []
    for raw in raw_before {
      decoded.push(upcasting_codec.decode_stored(raw).data())
    }
    @expect.expect(ReadOnlyArray::from_array(decoded)).to_equal([
      Opened(100),
      Deposited(amount=250, currency="USD"),
      Deposited(amount=50, currency="EUR"),
    ])

    // Live project_stream also applies read-time upcasting cleanly.
    let projected = @eventing.project_stream(
      store,
      stream,
      conf_balance_view(),
      codec,
      upcaster~,
    )
    @expect.expect(projected).to_equal(ConfBalanceView::{
      balance: 400,
      event_count: 3,
    })

    // Persisted raw event in both read_stream and read_all remains unmodified v1.
    let raw_stream_after = store.read_stream(
      stream,
      options=@eventing.ReadStreamOptions(),
    )
    let raw_all_after = store.read_all(options=@eventing.ReadAllOptions())
    @expect.expect_all(s => {
      s.expect(raw_stream_after[1].event_type()).to_equal(v1_type)
      s
      .expect(raw_stream_after[1].schema_version())
      .to_equal(@eventing.SchemaVersion::first())
      s.expect(raw_stream_after[1].data()).to_equal(v1_payload)
      s.expect(raw_all_after[1].event_type()).to_equal(v1_type)
      s.expect(raw_all_after[1].data()).to_equal(v1_payload)
    })
  })
}

///|
/// Conformance check 6: `CheckpointStore` persistence and isolation, plus `CatchUpRunner`
/// incremental pagination, category filtering, restart resumption without duplicate delivery, and
/// checkpoint preservation when a handler fails midway.
pub async fn[ES : @eventing.EventStore, CS : @eventing.CheckpointStore, SS] check_checkpoint_and_catch_up(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let checkpoints = fixture.checkpoint_store()
    let proj_a = @eventing.ProjectionName("balance-catch-up")
    let proj_b = @eventing.ProjectionName("other-projection")
    let account_type = @eventing.StreamType("account")
    let order_type = @eventing.StreamType("order")

    // CheckpointStore basics: absent -> None, save/overwrite, key isolation.
    let initial_a = checkpoints.load(proj_a)
    let initial_b = checkpoints.load(proj_b)
    @expect.expect_all(s => {
      s.expect(initial_a).to_equal(None)
      s.expect(initial_b).to_equal(None)
    })
    checkpoints.save(proj_b, @eventing.GlobalPosition(42L))
    let after_save_a = checkpoints.load(proj_a)
    let after_save_b = checkpoints.load(proj_b)
    @expect.expect_all(s => {
      s.expect(after_save_a).to_equal(None)
      s.expect(after_save_b).to_equal(Some(@eventing.GlobalPosition(42L)))
    })
    checkpoints.save(proj_b, @eventing.GlobalPosition(99L))
    @expect.expect(checkpoints.load(proj_b)).to_equal(
      Some(@eventing.GlobalPosition(99L)),
    )

    // Seed 3 account events interleaved with 1 order event (including a v1 deposit).
    let stream = @eventing.StreamId("account-cu-1")
    ignore(
      store.append(
        stream,
        NoStream,
        [
          @eventing.ProposedEvent(
            event_id=@eventing.EventId("cu-1"),
            event_type=@eventing.EventType("account.opened.v1"),
            payload=@eventing.Payload::Json({ "balance": 100 }),
          ),
        ],
        stream_type=Some(account_type),
      ),
    )
    ignore(
      store.append(
        @eventing.StreamId("order-cu-1"),
        NoStream,
        [sample_json_event("cu-o1", "order.placed.v1", 75)],
        stream_type=Some(order_type),
      ),
    )
    let acc_tail = store.append(
      stream,
      Exact(@eventing.StreamVersion::first()),
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("cu-2"),
          event_type=@eventing.EventType("account.deposited.v1"),
          payload=@eventing.Payload::Json({ "amount": 50 }),
        ),
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("cu-3"),
          event_type=@eventing.EventType("account.withdrawn.v1"),
          payload=@eventing.Payload::Json({ "amount": 20 }),
        ),
      ],
      stream_type=Some(account_type),
    )
    let pos_after_3 = acc_tail.last_global_position().unwrap()

    // Durable read model state surviving runner restart.
    let processed_ids : Array[String] = []
    let mut balance = 0
    let mut fail_on_event_id : String? = None
    let make_handler = () => {
      @eventing.ProjectionHandler(batch => {
        match fail_on_event_id {
          Some(bad_id) =>
            for evt in batch {
              if evt.event_id().as_string() == bad_id {
                raise @eventing.EventStoreError::StorageError(
                  reason="simulated handler failure",
                )
              }
            }
          None => ()
        }
        for evt in batch {
          processed_ids.push(evt.event_id().as_string())
          match evt.data() {
            Opened(a) => balance = a
            Deposited(amount~, ..) => balance += amount
            Withdrawn(a) => balance -= a
            Closed => ()
          }
        }
      })
    }

    let runner1 = @eventing.CatchUpRunner(
      store~,
      checkpoints~,
      projection_name=proj_a,
      batch_size=@eventing.BatchSize(2),
      codec=conf_bank_codec(),
      upcaster=conf_deposit_upcaster(),
      stream_type=account_type,
      handler=make_handler(),
    )

    // catch_up_once processes first batch of 2 account events and checkpoints after it.
    let step1 = runner1.catch_up_once()
    let cp_after_step1 = checkpoints.load(proj_a)
    @expect.expect_all(s => {
      s.expect(step1.events_processed()).to_equal(2)
      s
      .expect(ReadOnlyArray::from_array(processed_ids))
      .to_equal(["cu-1", "cu-2"])
      s.expect(balance).to_equal(150)
      s.expect(cp_after_step1).to_equal(step1.last_position())
    })

    // catch_up_all finishes the remaining account event.
    let step2 = runner1.catch_up_all()
    let cp_after_step2 = checkpoints.load(proj_a)
    @expect.expect_all(s => {
      s.expect(step2.events_processed()).to_equal(1)
      s.expect(step2.last_position()).to_equal(Some(pos_after_3))
      s.expect(cp_after_step2).to_equal(Some(pos_after_3))
      s
      .expect(ReadOnlyArray::from_array(processed_ids))
      .to_equal(["cu-1", "cu-2", "cu-3"])
      s.expect(balance).to_equal(130)
    })

    // Append 2 more account events, simulate restart with a new CatchUpRunner.
    let acc_more = store.append(
      stream,
      Exact(@eventing.StreamVersion(3L)),
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("cu-4"),
          event_type=@eventing.EventType("account.deposited.v2"),
          schema_version=@eventing.SchemaVersion(2),
          payload=@eventing.Payload::Json({ "amount": 70, "currency": "USD" }),
        ),
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("cu-5"),
          event_type=@eventing.EventType("account.closed.v1"),
          payload=@eventing.Payload::Json(Json::empty_object()),
        ),
      ],
      stream_type=Some(account_type),
    )
    let pos_after_5 = acc_more.last_global_position().unwrap()

    // Inject handler failure on cu-5: checkpoint must NOT advance.
    fail_on_event_id = Some("cu-5")
    let runner2 = @eventing.CatchUpRunner(
      store~,
      checkpoints~,
      projection_name=proj_a,
      batch_size=@eventing.BatchSize(2),
      codec=conf_bank_codec(),
      upcaster=conf_deposit_upcaster(),
      stream_type=account_type,
      handler=make_handler(),
    )
    let mut saw_handler_err = false
    try ignore(runner2.catch_up_all()) catch {
      @eventing.EventStoreError::StorageError(..) => saw_handler_err = true
      err => fail("unexpected error on handler failure: \{Repr(err)}")
    } noraise {
      _ => fail("expected StorageError when handler fails")
    }
    let cp_after_failure = checkpoints.load(proj_a)
    @expect.expect_all(s => {
      s.expect(saw_handler_err).to_be_true()
      s.expect(cp_after_failure).to_equal(Some(pos_after_3))
      s
      .expect(ReadOnlyArray::from_array(processed_ids))
      .to_equal(["cu-1", "cu-2", "cu-3"])
    })

    // Clear failure and resume: processes strictly cu-4 and cu-5 once.
    fail_on_event_id = None
    let resumed = runner2.catch_up_all()
    let cp_after_resume = checkpoints.load(proj_a)
    @expect.expect_all(s => {
      s.expect(resumed.events_processed()).to_equal(2)
      s.expect(resumed.last_position()).to_equal(Some(pos_after_5))
      s.expect(cp_after_resume).to_equal(Some(pos_after_5))
      s
      .expect(ReadOnlyArray::from_array(processed_ids))
      .to_equal(["cu-1", "cu-2", "cu-3", "cu-4", "cu-5"])
      s.expect(balance).to_equal(200)
    })
  })
}

///|
/// Conformance check 7: `SnapshotStore` persistence, overwrite, and stream isolation, plus
/// `DeciderRunner` and `project_stream` reload equivalence (including snapshot tail folding,
/// `SchemaVersion` mismatch fallback, and `Ok([])`/`Err(r)` append skipping).
pub async fn[ES : @eventing.EventStore, CS, SS : @eventing.SnapshotStore] check_snapshot_and_reload_equivalence(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  with_fixture(harness, async fn(fixture) {
    let store = fixture.event_store()
    let snapshots = fixture.snapshot_store()
    let clock = fixture.clock()
    let stream_a = @eventing.StreamId("account-snap-a")
    let stream_b = @eventing.StreamId("account-snap-b")
    let account_type = @eventing.StreamType("account")

    // SnapshotStore basics: absent -> None, save, overwrite, stream isolation.
    @expect.expect(snapshots.load(stream_a)).to_equal(None)
    let snap_b = @eventing.Snapshot(
      stream_id=stream_b,
      stream_version=@eventing.StreamVersion(2L),
      schema_version=@eventing.SchemaVersion::first(),
      payload=@eventing.Payload::Json({ "status": "open", "balance": 500 }),
      recorded_at=clock.now(),
    )
    snapshots.save(snap_b)
    let loaded_a = snapshots.load(stream_a)
    let loaded_b = snapshots.load(stream_b)
    @expect.expect_all(s => {
      s.expect(loaded_a).to_equal(None)
      s.expect(loaded_b).to_equal(Some(snap_b))
    })

    let snap_b_v2 = @eventing.Snapshot(
      stream_id=stream_b,
      stream_version=@eventing.StreamVersion(4L),
      schema_version=@eventing.SchemaVersion(2),
      payload=@eventing.Payload::Binary(
        Bytes::from_array([b'\x0A', b'\x0B']),
        content_type=@eventing.ContentType("application/octet-stream"),
      ),
      recorded_at=clock.now(),
    )
    snapshots.save(snap_b_v2)
    @expect.expect(snapshots.load(stream_b)).to_equal(Some(snap_b_v2))

    // DeciderRunner with SnapshotPolicy::every(3) saves a snapshot at version 3.
    let ids = @testing.SequentialIdGenerator(prefix="snap-evt")
    let state_codec = conf_state_snapshot_codec()
    let snap_cfg = @eventing.SnapshotConfig(
      store=snapshots,
      codec=state_codec,
      clock=clock.clock(),
      policy=@eventing.SnapshotPolicy::every(3),
    )
    let runner = @eventing.DeciderRunner(
      store~,
      decider=conf_bank_decider(),
      codec=conf_bank_codec(),
      id_generator=ids.id_generator(),
      upcaster=conf_deposit_upcaster(),
      stream_type=account_type,
      read_batch_size=@eventing.BatchSize(2),
      snapshots=snap_cfg,
    )

    ignore(runner.execute(stream_a, Open(100)))
    ignore(runner.execute(stream_a, Deposit(50)))
    @expect.expect(snapshots.load(stream_a)).to_equal(None)

    ignore(runner.execute(stream_a, Deposit(25)))
    let saved_snap = snapshots.load(stream_a)
    @expect.expect(saved_snap.map(sn => sn.stream_version())).to_equal(
      Some(@eventing.StreamVersion(3L)),
    )

    // Append tail event after snapshot (version 4), then execute version 5 reloading from snapshot + tail.
    ignore(runner.execute(stream_a, Withdraw(40)))
    let outcome_after_tail = runner.execute(stream_a, Deposit(15))
    @expect.expect_all(s => {
      s.expect(outcome_after_tail.is_accepted()).to_be_true()
      s.expect(outcome_after_tail.state()).to_equal(Some(Open(150)))
    })

    // Compare snapshot-reloaded state against full stream fold without snapshots.
    let full_raw = store.read_stream(
      stream_a,
      options=@eventing.ReadStreamOptions(),
    )
    let codec = conf_bank_codec().with_upcaster(conf_deposit_upcaster())
    let decoded_events : Array[ConfBankEvent] = []
    for raw in full_raw {
      decoded_events.push(codec.decode_stored(raw).data())
    }
    let full_folded = conf_bank_decider().fold(
      ReadOnlyArray::from_array(decoded_events),
    )
    @expect.expect(outcome_after_tail.state()).to_equal(Some(full_folded))

    // Domain rejection and accepted Ok([]) no-op do not advance stream version.
    let rejected = runner.execute(stream_a, Withdraw(999))
    let ver_after_rejected = store.stream_version(stream_a)
    @expect.expect_all(s => {
      s
      .expect(rejected.rejection())
      .to_equal(Some(InsufficientFunds(balance=150, requested=999)))
      s.expect(ver_after_rejected).to_equal(Some(@eventing.StreamVersion(5L)))
    })

    ignore(runner.execute(stream_a, Close))
    let noop = runner.execute(stream_a, Close)
    let ver_after_noop = store.stream_version(stream_a)
    @expect.expect_all(s => {
      s.expect(noop.is_no_op()).to_be_true()
      s.expect(noop.state()).to_equal(Some(Closed(150)))
      s.expect(ver_after_noop).to_equal(Some(@eventing.StreamVersion(6L)))
    })

    // project_stream with SnapshotSource matches full fold AND falls back on SchemaVersion mismatch.
    let view_stream = @eventing.StreamId("account-view-snap")
    let view_codec = conf_view_snapshot_codec()
    let view_runner = @eventing.DeciderRunner(
      store~,
      decider=conf_bank_decider(),
      codec=conf_bank_codec(),
      id_generator=ids.id_generator(),
      stream_type=account_type,
    )
    ignore(view_runner.execute(view_stream, Open(100)))
    ignore(view_runner.execute(view_stream, Deposit(50)))
    ignore(view_runner.execute(view_stream, Deposit(25)))
    ignore(view_runner.execute(view_stream, Withdraw(35)))

    let view_snap = view_codec.encode_snapshot(
      stream_id=view_stream,
      stream_version=@eventing.StreamVersion(2L),
      state=ConfBalanceView::{ balance: 150, event_count: 2, },
      recorded_at=clock.now(),
    )
    snapshots.save(view_snap)

    let from_full = @eventing.project_stream(
      store,
      view_stream,
      conf_balance_view(),
      conf_bank_codec(),
      batch_size=@eventing.BatchSize(2),
    )
    let from_snap = @eventing.project_stream(
      store,
      view_stream,
      conf_balance_view(),
      conf_bank_codec(),
      batch_size=@eventing.BatchSize(2),
      snapshots=@eventing.SnapshotSource(store=snapshots, codec=view_codec),
    )
    // Snapshot with mismatched SchemaVersion safely falls back to full stream fold.
    let v2_view_codec = conf_view_snapshot_codec(
      schema_version=@eventing.SchemaVersion(2),
    )
    let from_mismatch_fallback = @eventing.project_stream(
      store,
      view_stream,
      conf_balance_view(),
      conf_bank_codec(),
      snapshots=@eventing.SnapshotSource(store=snapshots, codec=v2_view_codec),
    )
    @expect.expect_all(s => {
      s
      .expect(from_full)
      .to_equal(ConfBalanceView::{ balance: 140, event_count: 4, })
      s.expect(from_snap).to_equal(from_full)
      s.expect(from_mismatch_fallback).to_equal(from_full)
    })
  })
}
