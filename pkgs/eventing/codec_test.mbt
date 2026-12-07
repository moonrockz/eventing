///|
#derive(Eq, Debug)
priv enum BankCurrency {
  Usd
  Eur
}

///|
#derive(Eq, Debug)
priv enum BankEvent {
  AccountOpened(owner~ : String)
  MoneyDeposited(amount~ : Int32, currency~ : BankCurrency)
  AccountClosed
}

///|
#derive(Eq, Debug)
priv enum RenamedLedgerEvent {
  LedgerOpened(holder~ : String)
}

///|
#derive(Eq, Debug)
priv struct BinaryNote {
  tag : Byte
  body : Bytes
}

///|
fn parse_currency(
  event_type : @eventing.EventType,
  raw : String,
) -> BankCurrency raise @eventing.CodecError {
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
fn currency_code(currency : BankCurrency) -> String {
  match currency {
    Usd => "USD"
    Eur => "EUR"
  }
}

///|
fn require_json_object(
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
fn require_string_field(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  name : String,
) -> String raise @eventing.CodecError {
  match fields.get(name) {
    Some(String(value)) => value
    Some(_) =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="field \{name} must be a string",
      )
    None =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing required field \{name}",
      )
  }
}

///|
fn require_positive_int_field(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  name : String,
) -> Int32 raise @eventing.CodecError {
  match fields.get(name) {
    Some(Number(raw, ..)) => {
      let amount = raw.to_int()
      if amount <= 0 || amount.to_double() != raw {
        raise @eventing.CodecError::MalformedPayload(
          event_type~,
          reason="field \{name} must be a positive integer",
        )
      }
      amount
    }
    Some(_) =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="field \{name} must be a number",
      )
    None =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing required field \{name}",
      )
  }
}

///|
fn bank_event_codec() -> @eventing.EventCodec[BankEvent] raise {
  let opened_type = @eventing.EventType("account.opened.v1")
  let deposited_v2_type = @eventing.EventType("account.deposited.v2")
  let closed_type = @eventing.EventType("account.closed.v1")
  let v1 = @eventing.SchemaVersion::first()
  let v2 = @eventing.SchemaVersion(2)
  @eventing.EventCodec(
    encode=event => {
      match event {
        AccountOpened(owner~) => {
          if owner.is_empty() {
            raise @eventing.CodecError::EncodeFailed(
              reason="owner must not be empty",
            )
          }
          @eventing.EncodedEvent(
            event_type=opened_type,
            schema_version=v1,
            payload=@eventing.Payload::Json({ "owner": owner }),
          )
        }
        MoneyDeposited(amount~, currency~) => {
          if amount <= 0 {
            raise @eventing.CodecError::EncodeFailed(
              reason="amount must be positive",
            )
          }
          @eventing.EncodedEvent(
            event_type=deposited_v2_type,
            schema_version=v2,
            payload=@eventing.Payload::Json({
              "amount": amount,
              "currency": currency_code(currency),
            }),
          )
        }
        AccountClosed =>
          @eventing.EncodedEvent(
            event_type=closed_type,
            schema_version=v1,
            payload=@eventing.Payload::Json({}),
          )
      }
    },
    decode=(event_type, payload) => {
      if event_type == opened_type {
        let fields = require_json_object(event_type, payload)
        let owner = require_string_field(event_type, fields, "owner")
        if owner.is_empty() {
          raise @eventing.CodecError::MalformedPayload(
            event_type~,
            reason="owner must not be empty",
          )
        }
        AccountOpened(owner~)
      } else if event_type == deposited_v2_type {
        let fields = require_json_object(event_type, payload)
        let amount = require_positive_int_field(event_type, fields, "amount")
        let raw_currency = require_string_field(event_type, fields, "currency")
        let currency = parse_currency(event_type, raw_currency)
        MoneyDeposited(amount~, currency~)
      } else if event_type == closed_type {
        ignore(require_json_object(event_type, payload))
        AccountClosed
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )
}

///|
fn binary_note_codec() -> @eventing.EventCodec[BinaryNote] raise {
  let note_type = @eventing.EventType("note.recorded.v1")
  let content_type = @eventing.ContentType("application/vnd.eventing.note")
  @eventing.EventCodec(
    encode=note => {
      let bytes = Bytes::makei(note.body.length() + 1, i => {
        if i == 0 {
          note.tag
        } else {
          note.body[i - 1]
        }
      })
      @eventing.EncodedEvent(
        event_type=note_type,
        payload=@eventing.Payload::Binary(bytes, content_type~),
      )
    },
    decode=(event_type, payload) => {
      if event_type != note_type {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
      match payload {
        @eventing.Payload::Binary(bytes, content_type=actual_ct) => {
          if actual_ct != content_type {
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="unexpected content type",
            )
          }
          if bytes.length() < 1 {
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="binary note requires at least 1 header byte",
            )
          }
          let body = Bytes::makei(bytes.length() - 1, i => bytes[i + 1])
          { tag: bytes[0], body, }
        }
        @eventing.Payload::Json(_) =>
          raise @eventing.CodecError::PayloadMismatch(
            event_type~,
            expected=@eventing.PayloadKind::Binary,
            actual=payload.kind(),
          )
      }
    },
  )
}

///|
test "Payload::kind and EncodedEvent preserve wire values and isolate nested JSON" {
  let ct = @eventing.ContentType("application/octet-stream")
  assert_eq(
    @eventing.Payload::Json({ "ok": true }).kind(),
    @eventing.PayloadKind::Json,
  )
  assert_eq(
    @eventing.Payload::Binary(b"\x01", content_type=ct).kind(),
    @eventing.PayloadKind::Binary,
  )
  let nested : Array[Json] = [Json::number(1.0)]
  let root : Map[String, Json] = Map([("items", Json::array(nested))])
  let event_type = @eventing.EventType("account.opened.v1")
  let encoded_default = @eventing.EncodedEvent(
    event_type~,
    payload=@eventing.Payload::Json(Json::object(root)),
  )
  assert_eq(encoded_default.event_type(), event_type)
  assert_eq(encoded_default.schema_version(), @eventing.SchemaVersion::first())
  nested.push(Json::number(99.0))
  root["tampered"] = Json::boolean(true)
  assert_eq(
    encoded_default.payload(),
    @eventing.Payload::Json({ "items": [1] }),
  )
  match encoded_default.payload() {
    @eventing.Payload::Json(Object(out_root)) =>
      out_root["mutated"] = Json::boolean(true)
    _ => fail("expected JSON object payload")
  }
  assert_eq(
    encoded_default.payload(),
    @eventing.Payload::Json({ "items": [1] }),
  )
  let v3 = @eventing.SchemaVersion(3)
  let encoded = @eventing.EncodedEvent(
    event_type~,
    schema_version=v3,
    payload=@eventing.Payload::Json({ "owner": "Ada" }),
  )
  let event_id = @eventing.EventId("evt-10")
  let metadata = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-10"),
  )
  let proposed_default = encoded.to_proposed_event(event_id~)
  assert_eq(proposed_default.event_id(), event_id)
  assert_eq(proposed_default.event_type(), event_type)
  assert_eq(proposed_default.schema_version(), v3)
  assert_eq(proposed_default.metadata(), @eventing.EventMetadata::empty())
  let proposed = encoded.to_proposed_event(event_id~, metadata~)
  assert_eq(proposed.metadata(), metadata)
  assert_eq(proposed.payload(), @eventing.Payload::Json({ "owner": "Ada" }))
}

///|
test "EventCodec round-trips JSON and binary events with explicit wire names independent of type names" {
  let codec = bank_event_codec()
  let opened = AccountOpened(owner="Ada")
  let deposited = MoneyDeposited(amount=500, currency=Eur)
  let closed = AccountClosed
  let encoded_opened = codec.encode(opened)
  assert_eq(
    encoded_opened.event_type(),
    @eventing.EventType("account.opened.v1"),
  )
  assert_eq(encoded_opened.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(codec.decode_encoded(encoded_opened), opened)
  let encoded_deposited = codec.encode(deposited)
  assert_eq(
    encoded_deposited.event_type(),
    @eventing.EventType("account.deposited.v2"),
  )
  assert_eq(encoded_deposited.schema_version(), @eventing.SchemaVersion(2))
  assert_eq(
    codec.decode(encoded_deposited.event_type(), encoded_deposited.payload()),
    deposited,
  )
  assert_eq(codec.decode_encoded(codec.encode(closed)), closed)
  // A differently named domain type decodes the exact same wire format.
  let opened_wire_type = @eventing.EventType("account.opened.v1")
  let renamed_codec : @eventing.EventCodec[RenamedLedgerEvent] = @eventing.EventCodec(
    encode=evt => {
      match evt {
        LedgerOpened(holder~) =>
          @eventing.EncodedEvent(
            event_type=opened_wire_type,
            payload=@eventing.Payload::Json({ "owner": holder }),
          )
      }
    },
    decode=(event_type, payload) => {
      if event_type != opened_wire_type {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
      let fields = require_json_object(event_type, payload)
      let holder = require_string_field(event_type, fields, "owner")
      LedgerOpened(holder~)
    },
  )
  assert_eq(
    renamed_codec.decode_encoded(encoded_opened),
    LedgerOpened(holder="Ada"),
  )
  let bin_codec = binary_note_codec()
  let note : BinaryNote = { tag: b'\x2A', body: b"\x10\x20\x30", }
  let encoded_note = bin_codec.encode(note)
  assert_eq(encoded_note.event_type(), @eventing.EventType("note.recorded.v1"))
  assert_eq(encoded_note.payload().kind(), @eventing.PayloadKind::Binary)
  assert_eq(bin_codec.decode_encoded(encoded_note), note)
}

///|
test "EventCodec reports typed CodecError values without panicking" {
  let codec = bank_event_codec()
  let unknown = @eventing.EventType("account.unknown.v1")
  try ignore(codec.decode(unknown, @eventing.Payload::Json({}))) catch {
    @eventing.CodecError::UnknownEventType(event_type=actual) =>
      assert_eq(actual, unknown)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected UnknownEventType")
  }
  let opened_type = @eventing.EventType("account.opened.v1")
  let ct = @eventing.ContentType("application/octet-stream")
  try
    ignore(
      codec.decode(
        opened_type,
        @eventing.Payload::Binary(b"\x01\x02", content_type=ct),
      ),
    )
  catch {
    @eventing.CodecError::PayloadMismatch(
      event_type=actual_type,
      expected=@eventing.PayloadKind::Json,
      actual=@eventing.PayloadKind::Binary,
    ) => assert_eq(actual_type, opened_type)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected PayloadMismatch for binary input to JSON codec")
  }
  let deposited_type = @eventing.EventType("account.deposited.v2")
  for
    bad_payload in [
      @eventing.Payload::Json(Json::string("not-an-object")),
      @eventing.Payload::Json({ "currency": "USD" }),
      @eventing.Payload::Json({ "amount": -5, "currency": "USD" }),
      @eventing.Payload::Json({ "amount": 100, "currency": "JPY" }),
    ] {
    try ignore(codec.decode(deposited_type, bad_payload)) catch {
      @eventing.CodecError::MalformedPayload(event_type=actual_type, reason~) => {
        assert_eq(actual_type, deposited_type)
        assert_false(reason.is_empty())
      }
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected MalformedPayload")
    }
  }
  try ignore(codec.encode(AccountOpened(owner=""))) catch {
    @eventing.CodecError::EncodeFailed(reason~) =>
      assert_false(reason.is_empty())
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EncodeFailed")
  }
  let bin_codec = binary_note_codec()
  let note_type = @eventing.EventType("note.recorded.v1")
  try ignore(bin_codec.decode(note_type, @eventing.Payload::Json({}))) catch {
    @eventing.CodecError::PayloadMismatch(
      event_type=actual_type,
      expected=@eventing.PayloadKind::Binary,
      actual=@eventing.PayloadKind::Json,
    ) => assert_eq(actual_type, note_type)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected PayloadMismatch for JSON input to binary codec")
  }
  let wrong_ct = @eventing.ContentType("application/octet-stream")
  try
    ignore(
      bin_codec.decode(
        note_type,
        @eventing.Payload::Binary(b"\x01", content_type=wrong_ct),
      ),
    )
  catch {
    @eventing.CodecError::MalformedPayload(event_type=actual_type, ..) =>
      assert_eq(actual_type, note_type)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected MalformedPayload for wrong content type")
  }
  let note_ct = @eventing.ContentType("application/vnd.eventing.note")
  try
    ignore(
      bin_codec.decode(
        note_type,
        @eventing.Payload::Binary(b"", content_type=note_ct),
      ),
    )
  catch {
    @eventing.CodecError::MalformedPayload(event_type=actual_type, ..) =>
      assert_eq(actual_type, note_type)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected MalformedPayload for empty binary payload")
  }
}

///|
test "Upcaster identity, for_event_type, and ordered v1 -> v2 -> v3 pipeline" {
  let v1 = @eventing.EventType("account.deposited.v1")
  let v2 = @eventing.EventType("account.deposited.v2")
  let v3 = @eventing.EventType("account.deposited.v3")
  let other = @eventing.EventType("account.closed.v1")
  let id_upcaster = @eventing.Upcaster::identity()
  let empty_pipeline = @eventing.Upcaster::pipeline([])
  let v1_payload = @eventing.Payload::Json({ "amount": 500 })
  assert_eq(id_upcaster.apply(v1, v1_payload), (v1, v1_payload))
  assert_eq(empty_pipeline.apply(v1, v1_payload), (v1, v1_payload))
  let mut v1_calls = 0
  let u_v1_to_v2 = @eventing.Upcaster::for_event_type(v1, payload => {
    v1_calls += 1
    let fields = require_json_object(v1, payload)
    let amount = require_positive_int_field(v1, fields, "amount")
    (v2, @eventing.Payload::Json({ "amount": amount, "currency": "USD" }))
  })
  let u_v2_to_v3 = @eventing.Upcaster::for_event_type(v2, payload => {
    let fields = require_json_object(v2, payload)
    let amount = require_positive_int_field(v2, fields, "amount")
    let currency = require_string_field(v2, fields, "currency")
    (
      v3,
      @eventing.Payload::Json({
        "amount_minor": amount * 100,
        "currency": currency,
      }),
    )
  })
  // Unmatched event passes through without running transform.
  let closed_payload = @eventing.Payload::Json({})
  assert_eq(u_v1_to_v2.apply(other, closed_payload), (other, closed_payload))
  assert_eq(v1_calls, 0)
  // Ordered pipeline chains v1 -> v2 -> v3 in a single pass.
  let pipeline = @eventing.Upcaster::pipeline([u_v1_to_v2, u_v2_to_v3])
  let expected_v3_payload = @eventing.Payload::Json({
    "amount_minor": 50000,
    "currency": "USD",
  })
  assert_eq(pipeline.apply(v1, v1_payload), (v3, expected_v3_payload))
  assert_eq(v1_calls, 1)
  assert_eq(
    pipeline.apply(
      v2,
      @eventing.Payload::Json({ "amount": 25, "currency": "EUR" }),
    ),
    (v3, @eventing.Payload::Json({ "amount_minor": 2500, "currency": "EUR" })),
  )
  assert_eq(pipeline.apply(v3, expected_v3_payload), (v3, expected_v3_payload))
  assert_eq(pipeline.apply(other, closed_payload), (other, closed_payload))
  // Pairwise and_then matches pipeline.
  assert_eq(
    u_v1_to_v2.and_then(u_v2_to_v3).apply(v1, v1_payload),
    (v3, expected_v3_payload),
  )
  // Reversed registration order stops at v2 because v2->v3 already ran before v1->v2.
  let reversed = @eventing.Upcaster::pipeline([u_v2_to_v3, u_v1_to_v2])
  assert_eq(
    reversed.apply(v1, v1_payload),
    (v2, @eventing.Payload::Json({ "amount": 500, "currency": "USD" })),
  )
}

///|
test "Upcaster pipeline stops immediately and propagates CodecError from failing step" {
  let v1 = @eventing.EventType("account.deposited.v1")
  let v2 = @eventing.EventType("account.deposited.v2")
  let mut step3_called = false
  let step1 = @eventing.Upcaster::for_event_type(v1, payload => (v2, payload))
  let step2 = @eventing.Upcaster::for_event_type(v2, _ => {
    raise @eventing.CodecError::UpcastFailed(
      event_type=v2,
      reason="corrupt v2 field",
    )
  })
  let step3 = @eventing.Upcaster((et, payload) => {
    step3_called = true
    (et, payload)
  })
  let pipeline = @eventing.Upcaster::pipeline([step1, step2, step3])
  try
    ignore(pipeline.apply(v1, @eventing.Payload::Json({ "amount": 10 })))
  catch {
    @eventing.CodecError::UpcastFailed(event_type=actual_type, reason~) => {
      assert_eq(actual_type, v2)
      assert_eq(reason, "corrupt v2 field")
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected UpcastFailed")
  }
  assert_false(step3_called)
}

///|
test "EventCodec::with_upcaster upgrades reads, keeps encode unchanged, and isolates stored JSON" {
  let v1 = @eventing.EventType("account.deposited.v1")
  let v2 = @eventing.EventType("account.deposited.v2")
  let base_codec = bank_event_codec()
  // Deliberately mutates the received JSON map to prove EventCodec/Upcaster isolate caller data.
  let mutating_upcaster = @eventing.Upcaster::for_event_type(v1, payload => {
    match payload {
      @eventing.Payload::Json(Object(fields)) => {
        fields["currency"] = Json::string("USD")
        (v2, @eventing.Payload::Json(Json::object(fields)))
      }
      _ =>
        raise @eventing.CodecError::UpcastFailed(
          event_type=v1,
          reason="expected JSON object",
        )
    }
  })
  let codec = base_codec.with_upcaster(mutating_upcaster)
  // Encode stays unchanged (still emits v2).
  let encoded = codec.encode(MoneyDeposited(amount=75, currency=Eur))
  assert_eq(encoded, base_codec.encode(MoneyDeposited(amount=75, currency=Eur)))
  // Decode upgrades v1 payload without mutating caller's JSON map.
  let raw_map : Map[String, Json] = Map([("amount", Json::number(500.0))])
  let raw_payload = @eventing.Payload::Json(Json::object(raw_map))
  assert_eq(
    codec.decode(v1, raw_payload),
    MoneyDeposited(amount=500, currency=Usd),
  )
  assert_eq(raw_map.get("currency"), None)
  // decode_stored decodes while keeping original persistence coordinates and raw payload intact.
  let stored = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-v1"),
    stream_id=@eventing.StreamId("account-42"),
    stream_type=@eventing.StreamType("account"),
    stream_version=@eventing.StreamVersion::first(),
    global_position=@eventing.GlobalPosition::first(),
    event_type=v1,
    schema_version=@eventing.SchemaVersion::first(),
    recorded_at=@eventing.Timestamp(1_000L),
    metadata=@eventing.EventMetadata(
      correlation_id=@eventing.CorrelationId("corr-42"),
    ),
    data=raw_payload,
  )
  let decoded_stored = codec.decode_stored(stored)
  assert_eq(decoded_stored.data(), MoneyDeposited(amount=500, currency=Usd))
  assert_eq(decoded_stored.event_id(), stored.event_id())
  assert_eq(decoded_stored.stream_id(), stored.stream_id())
  assert_eq(decoded_stored.stream_type(), stored.stream_type())
  assert_eq(decoded_stored.stream_version(), stored.stream_version())
  assert_eq(decoded_stored.global_position(), stored.global_position())
  assert_eq(decoded_stored.event_type(), v1)
  assert_eq(decoded_stored.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(decoded_stored.recorded_at(), stored.recorded_at())
  assert_eq(decoded_stored.metadata(), stored.metadata())
  // Stored payload remains unmodified v1 JSON.
  assert_eq(stored.data(), @eventing.Payload::Json({ "amount": 500 }))
}
