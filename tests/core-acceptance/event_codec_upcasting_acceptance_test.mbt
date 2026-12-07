///|
#derive(Eq, Debug)
priv enum AccCurrency {
  Usd
  Eur
}

///|
#derive(Eq, Debug)
priv enum AccBankEvent {
  AccountOpened(owner~ : String)
  MoneyDeposited(amount~ : Int32, currency~ : AccCurrency)
  AccountClosed
}

///|
#derive(Eq, Debug)
priv enum AccRenamedLedgerEvent {
  LedgerOpened(holder~ : String)
}

///|
fn acc_parse_currency(
  event_type : @eventing.EventType,
  raw : String,
) -> AccCurrency raise @eventing.CodecError {
  match raw {
    "USD" => Usd
    "EUR" => Eur
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="unsupported currency",
      )
  }
}

///|
fn acc_currency_code(currency : AccCurrency) -> String {
  match currency {
    Usd => "USD"
    Eur => "EUR"
  }
}

///|
fn acc_require_object(
  event_type : @eventing.EventType,
  payload : @eventing.Payload,
) -> Map[String, Json] raise @eventing.CodecError {
  match payload {
    @eventing.Payload::Json(Object(fields)) => fields
    @eventing.Payload::Json(_) =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="expected JSON object",
      )
    @eventing.Payload::Binary(_, ..) =>
      raise @eventing.CodecError::PayloadMismatch(
        event_type~,
        expected=@eventing.PayloadKind::Json,
        actual=payload.kind(),
      )
  }
}

///|
fn acc_require_positive_int(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  key : String,
) -> Int32 raise @eventing.CodecError {
  match fields.get(key) {
    Some(Number(n, ..)) => {
      let value = n.to_int()
      if value <= 0 || value.to_double() != n {
        raise @eventing.CodecError::MalformedPayload(
          event_type~,
          reason="field \{key} must be a positive integer",
        )
      }
      value
    }
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing or invalid field \{key}",
      )
  }
}

///|
fn acc_require_string(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  key : String,
) -> String raise @eventing.CodecError {
  match fields.get(key) {
    Some(String(value)) => value
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing or invalid field \{key}",
      )
  }
}

///|
fn acc_bank_codec() -> @eventing.EventCodec[AccBankEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v2_t = @eventing.EventType("account.deposited.v2")
  let closed_t = @eventing.EventType("account.closed.v1")
  let v1 = @eventing.SchemaVersion::first()
  let v2 = @eventing.SchemaVersion(2)
  @eventing.EventCodec(
    encode=evt => {
      match evt {
        AccountOpened(owner~) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({ "owner": owner }),
          )
        MoneyDeposited(amount~, currency~) =>
          @eventing.EncodedEvent(
            event_type=deposited_v2_t,
            schema_version=v2,
            payload=@eventing.Payload::Json({
              "amount": amount,
              "currency": acc_currency_code(currency),
            }),
          )
        AccountClosed =>
          @eventing.EncodedEvent(
            event_type=closed_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({}),
          )
      }
    },
    decode=(event_type, payload) => {
      if event_type == opened_t {
        let fields = acc_require_object(event_type, payload)
        AccountOpened(owner=acc_require_string(event_type, fields, "owner"))
      } else if event_type == deposited_v2_t {
        let fields = acc_require_object(event_type, payload)
        let amount = acc_require_positive_int(event_type, fields, "amount")
        let currency = acc_parse_currency(
          event_type,
          acc_require_string(event_type, fields, "currency"),
        )
        MoneyDeposited(amount~, currency~)
      } else if event_type == closed_t {
        ignore(acc_require_object(event_type, payload))
        AccountClosed
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )
}

///|
fn acc_renamed_ledger_codec() -> @eventing.EventCodec[AccRenamedLedgerEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  @eventing.EventCodec(
    encode=evt => {
      match evt {
        LedgerOpened(holder~) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
            payload=@eventing.Payload::Json({ "owner": holder }),
          )
      }
    },
    decode=(event_type, payload) => {
      if event_type != opened_t {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
      let fields = acc_require_object(event_type, payload)
      LedgerOpened(holder=acc_require_string(event_type, fields, "owner"))
    },
  )
}

///|
fn acc_v1_to_v2_upcaster() -> @eventing.Upcaster raise {
  let v1 = @eventing.EventType("account.deposited.v1")
  let v2 = @eventing.EventType("account.deposited.v2")
  @eventing.Upcaster::for_event_type(v1, payload => {
    let fields = acc_require_object(v1, payload)
    let amount = acc_require_positive_int(v1, fields, "amount")
    (v2, @eventing.Payload::Json({ "amount": amount, "currency": "USD" }))
  })
}

///|
fn acc_v2_to_v3_upcaster() -> @eventing.Upcaster raise {
  let v2 = @eventing.EventType("account.deposited.v2")
  let v3 = @eventing.EventType("account.deposited.v3")
  @eventing.Upcaster::for_event_type(v2, payload => {
    let fields = acc_require_object(v2, payload)
    let amount = acc_require_positive_int(v2, fields, "amount")
    let currency = acc_require_string(v2, fields, "currency")
    (
      v3,
      @eventing.Payload::Json({
        "amount_minor": amount * 100,
        "currency": currency,
      }),
    )
  })
}

///|
priv struct CodecUpcastingWorld {
  mut codec : @eventing.EventCodec[AccBankEvent]?
  mut upcaster : @eventing.Upcaster?
  mut store : @memory.InMemoryEventStore?
  mut encoded : @eventing.EncodedEvent?
  mut decoded : AccBankEvent?
  mut decoded_stream : Array[@eventing.StoredEvent[AccBankEvent]]
  mut codec_error : @eventing.CodecError?
  mut upcast_result : (@eventing.EventType, @eventing.Payload)?
}

///|
fn CodecUpcastingWorld::create() -> CodecUpcastingWorld {
  {
    codec: None,
    upcaster: None,
    store: None,
    encoded: None,
    decoded: None,
    decoded_stream: [],
    codec_error: None,
    upcast_result: None,
  }
}

///|
impl @moonspec.World for CodecUpcastingWorld with fn configure(self, setup) {
  setup.given0("the bank account event codec", fn() raise {
    self.codec = Some(acc_bank_codec())
  })
  setup.given0("a v1 to v2 deposit upcaster", fn() raise {
    self.upcaster = Some(acc_v1_to_v2_upcaster())
  })
  setup.given0("an ordered v1 to v2 to v3 deposit upcaster pipeline", fn() raise {
    self.upcaster = Some(
      @eventing.Upcaster::pipeline([
        acc_v1_to_v2_upcaster(),
        acc_v2_to_v3_upcaster(),
      ]),
    )
  })
  setup.given0("an empty upcaster pipeline", fn() {
    self.upcaster = Some(@eventing.Upcaster::pipeline([]))
  })
  setup.given2(
    "an in-memory event store with a v1 deposit of {int} in stream {string}",
    fn(amount : Int32, stream_name : String) raise {
      let clock = @eventing.Clock::fixed(@eventing.Timestamp(1_000L))
      let store = @memory.InMemoryEventStore(clock~)
      let stream_id = @eventing.StreamId(stream_name)
      let proposed = @eventing.ProposedEvent(
        event_id=@eventing.EventId("evt-v1-1"),
        event_type=@eventing.EventType("account.deposited.v1"),
        schema_version=@eventing.SchemaVersion::first(),
        payload=@eventing.Payload::Json({ "amount": amount }),
      )
      ignore(
        store.append_sync(stream_id, @eventing.ExpectedVersion::NoStream, [
          proposed,
        ]),
      )
      self.store = Some(store)
    },
  )
  setup.given0(
    "the bank account event codec paired with a v1 to v2 deposit upcaster",
    fn() raise {
      let base = acc_bank_codec()
      self.codec = Some(base.with_upcaster(acc_v1_to_v2_upcaster()))
    },
  )
  setup.when1("I encode and decode a deposit of {int} EUR", fn(
    amount : Int32,
  ) raise {
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    let encoded = codec.encode(MoneyDeposited(amount~, currency=Eur))
    self.encoded = Some(encoded)
    self.decoded = Some(codec.decode(encoded.event_type(), encoded.payload()))
  })
  setup.when1("I encode an opened event for {string}", fn(
    owner : String,
  ) raise {
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    self.encoded = Some(codec.encode(AccountOpened(owner~)))
  })
  setup.when1("I decode an event with unknown type {string}", fn(
    raw_type : String,
  ) raise {
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    let event_type = @eventing.EventType(raw_type)
    try ignore(codec.decode(event_type, @eventing.Payload::Json({}))) catch {
      err => self.codec_error = Some(err)
    } noraise {
      _ => self.codec_error = None
    }
  })
  setup.when1("I decode an {string} event with a binary payload", fn(
    raw_type : String,
  ) raise {
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    let event_type = @eventing.EventType(raw_type)
    let ct = @eventing.ContentType("application/octet-stream")
    try
      ignore(
        codec.decode(
          event_type,
          @eventing.Payload::Binary(b"\x01\x02", content_type=ct),
        ),
      )
    catch {
      err => self.codec_error = Some(err)
    } noraise {
      _ => self.codec_error = None
    }
  })
  setup.when0("I decode a v2 deposit missing the amount field", fn() raise {
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    let event_type = @eventing.EventType("account.deposited.v2")
    try
      ignore(
        codec.decode(event_type, @eventing.Payload::Json({ "currency": "USD" })),
      )
    catch {
      err => self.codec_error = Some(err)
    } noraise {
      _ => self.codec_error = None
    }
  })
  setup.when1("I apply the upcaster to an unmatched {string} event", fn(
    raw_type : String,
  ) raise {
    guard self.upcaster is Some(upcaster) else {
      fail("upcaster not initialized")
    }
    let event_type = @eventing.EventType(raw_type)
    self.upcast_result = Some(
      upcaster.apply(event_type, @eventing.Payload::Json({ "closed": true })),
    )
  })
  setup.when1("I apply the upcaster to a v1 deposit of {int}", fn(
    amount : Int32,
  ) raise {
    guard self.upcaster is Some(upcaster) else {
      fail("upcaster not initialized")
    }
    let event_type = @eventing.EventType("account.deposited.v1")
    self.upcast_result = Some(
      upcaster.apply(event_type, @eventing.Payload::Json({ "amount": amount })),
    )
  })
  setup.when1("I load and decode stream {string}", fn(
    stream_name : String,
  ) raise {
    guard self.store is Some(store) else { fail("store not initialized") }
    guard self.codec is Some(codec) else { fail("codec not initialized") }
    let stream_id = @eventing.StreamId(stream_name)
    let raw_events = store.read_stream_sync(stream_id)
    let decoded_events : Array[@eventing.StoredEvent[AccBankEvent]] = []
    for raw in raw_events {
      decoded_events.push(codec.decode_stored(raw))
    }
    self.decoded_stream = decoded_events
  })
  setup.then1("the decoded event is a deposit of {int} EUR", fn(
    amount : Int32,
  ) raise {
    @expect.expect(self.decoded).to_equal(
      Some(MoneyDeposited(amount~, currency=Eur)),
    )
  })
  setup.then1("the encoded wire event type is {string}", fn(
    expected : String,
  ) raise {
    guard self.encoded is Some(encoded) else { fail("missing encoded event") }
    @expect.expect(encoded.event_type()).to_equal(@eventing.EventType(expected))
  })
  setup.then1(
    "the renamed ledger codec decodes the wire event for holder {string}",
    fn(holder : String) raise {
      guard self.encoded is Some(encoded) else { fail("missing encoded event") }
      let renamed = acc_renamed_ledger_codec()
      @expect.expect(renamed.decode_encoded(encoded)).to_equal(
        LedgerOpened(holder~),
      )
    },
  )
  setup.then1("decoding fails with UnknownEventType {string}", fn(
    expected : String,
  ) raise {
    let expected_type = @eventing.EventType(expected)
    @expect.expect(self.codec_error).to_equal(
      Some(@eventing.CodecError::UnknownEventType(event_type=expected_type)),
    )
  })
  setup.then1(
    "decoding fails with PayloadMismatch expecting Json instead of Binary for {string}",
    fn(expected : String) raise {
      let expected_type = @eventing.EventType(expected)
      @expect.expect(self.codec_error).to_equal(
        Some(
          @eventing.CodecError::PayloadMismatch(
            event_type=expected_type,
            expected=@eventing.PayloadKind::Json,
            actual=@eventing.PayloadKind::Binary,
          ),
        ),
      )
    },
  )
  setup.then1("decoding fails with MalformedPayload for {string}", fn(
    expected : String,
  ) raise {
    let expected_type = @eventing.EventType(expected)
    match self.codec_error {
      Some(@eventing.CodecError::MalformedPayload(event_type=actual, reason~)) =>
        @expect.expect_all(s => {
          s.expect(actual).to_equal(expected_type)
          s.expect(reason.is_empty()).to_be_false()
        })
      other => fail("expected MalformedPayload, got \{Repr(other)}")
    }
  })
  setup.then1("the upcasted event type remains {string}", fn(
    expected : String,
  ) raise {
    guard self.upcast_result is Some((actual_type, _)) else {
      fail("missing upcast result")
    }
    @expect.expect(actual_type).to_equal(@eventing.EventType(expected))
  })
  setup.then1("the upcasted event type is {string}", fn(
    expected : String,
  ) raise {
    guard self.upcast_result is Some((actual_type, _)) else {
      fail("missing upcast result")
    }
    @expect.expect(actual_type).to_equal(@eventing.EventType(expected))
  })
  setup.then2("the upcasted minor amount is {int} in {string}", fn(
    expected_minor : Int32,
    expected_currency : String,
  ) raise {
    guard self.upcast_result is Some((_, payload)) else {
      fail("missing upcast result")
    }
    @expect.expect(payload).to_equal(
      @eventing.Payload::Json({
        "amount_minor": expected_minor,
        "currency": expected_currency,
      }),
    )
  })
  setup.then1("the upcasted raw amount remains {int}", fn(
    expected_amount : Int32,
  ) raise {
    guard self.upcast_result is Some((_, payload)) else {
      fail("missing upcast result")
    }
    @expect.expect(payload).to_equal(
      @eventing.Payload::Json({ "amount": expected_amount }),
    )
  })
  setup.then1("the caller receives a decoded deposit of {int} USD", fn(
    amount : Int32,
  ) raise {
    @expect.expect(self.decoded_stream.length()).to_equal(1)
    @expect.expect(self.decoded_stream[0].data()).to_equal(
      MoneyDeposited(amount~, currency=Usd),
    )
  })
  setup.then3(
    "a raw read of stream {string} still has event type {string} and amount {int}",
    fn(
      stream_name : String,
      expected_type : String,
      expected_amount : Int32,
    ) raise {
      guard self.store is Some(store) else { fail("store not initialized") }
      let raw = store.read_stream_sync(@eventing.StreamId(stream_name))
      @expect.expect(raw.length()).to_equal(1)
      @expect.expect_all(s => {
        s
        .expect(raw[0].event_type())
        .to_equal(@eventing.EventType(expected_type))
        s
        .expect(raw[0].data())
        .to_equal(@eventing.Payload::Json({ "amount": expected_amount }))
      })
    },
  )
}

///|
let event_codec_upcasting_feature : String =
  #|Feature: EventCodec serialization and read-time Upcaster schema evolution
  #|
  #|  Scenario: Encoded event round-trips through decode
  #|    Given the bank account event codec
  #|    When I encode and decode a deposit of 500 EUR
  #|    Then the decoded event is a deposit of 500 EUR
  #|
  #|  Scenario: Renamed internal type retains wire compatibility
  #|    Given the bank account event codec
  #|    When I encode an opened event for "Ada"
  #|    Then the encoded wire event type is "account.opened.v1"
  #|    And the renamed ledger codec decodes the wire event for holder "Ada"
  #|
  #|  Scenario: Unknown event type fails with typed error
  #|    Given the bank account event codec
  #|    When I decode an event with unknown type "account.unknown.v9"
  #|    Then decoding fails with UnknownEventType "account.unknown.v9"
  #|
  #|  Scenario: Incompatible payload variant fails with typed error
  #|    Given the bank account event codec
  #|    When I decode an "account.opened.v1" event with a binary payload
  #|    Then decoding fails with PayloadMismatch expecting Json instead of Binary for "account.opened.v1"
  #|
  #|  Scenario: Malformed payload fails with typed error
  #|    Given the bank account event codec
  #|    When I decode a v2 deposit missing the amount field
  #|    Then decoding fails with MalformedPayload for "account.deposited.v2"
  #|
  #|  Scenario: Unmatched event passes through unchanged
  #|    Given a v1 to v2 deposit upcaster
  #|    When I apply the upcaster to an unmatched "account.closed.v1" event
  #|    Then the upcasted event type remains "account.closed.v1"
  #|
  #|  Scenario: Multi-step schema evolution chains in order
  #|    Given an ordered v1 to v2 to v3 deposit upcaster pipeline
  #|    When I apply the upcaster to a v1 deposit of 500
  #|    Then the upcasted event type is "account.deposited.v3"
  #|    And the upcasted minor amount is 50000 in "USD"
  #|
  #|  Scenario: Empty upcaster pipeline acts as identity
  #|    Given an empty upcaster pipeline
  #|    When I apply the upcaster to a v1 deposit of 250
  #|    Then the upcasted event type remains "account.deposited.v1"
  #|    And the upcasted raw amount remains 250
  #|
  #|  Scenario: Historical v1 event decodes as current domain event without mutating the store
  #|    Given an in-memory event store with a v1 deposit of 500 in stream "account-42"
  #|    And the bank account event codec paired with a v1 to v2 deposit upcaster
  #|    When I load and decode stream "account-42"
  #|    Then the caller receives a decoded deposit of 500 USD
  #|    And a raw read of stream "account-42" still has event type "account.deposited.v1" and amount 500
  #|

///|
test "acceptance: EventCodec serialization and read-time Upcaster schema evolution" {
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(
      "features/event_codec_upcasting.feature", event_codec_upcasting_feature,
    ),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(CodecUpcastingWorld::create, options)
}
