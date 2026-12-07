///|
#derive(Eq, Debug)
priv enum CodecLawCurrency {
  Usd
  Eur
  Gbp
}

///|
#derive(Eq, Debug)
priv enum CodecLawEvent {
  Opened(owner~ : String)
  Deposited(amount_minor~ : Int32, currency~ : CodecLawCurrency)
  Closed
}

///|
#derive(Eq, Debug)
priv struct CodecLawBinaryFrame {
  tag : Byte
  body : Array[Byte]
}

///|
#derive(Debug)
priv enum CodecLawEvolutionInput {
  V1Deposit(amount~ : Int32)
  V2Deposit(amount~ : Int32, currency~ : CodecLawCurrency)
  V3Deposit(amount_minor~ : Int32, currency~ : CodecLawCurrency)
  V4Deposit(
    amount_minor~ : Int32,
    currency~ : CodecLawCurrency,
    source~ : String,
  )
  UnmatchedEvent(label~ : String)
}

///|
fn codec_law_currency_code(currency : CodecLawCurrency) -> String {
  match currency {
    Usd => "USD"
    Eur => "EUR"
    Gbp => "GBP"
  }
}

///|
fn codec_law_parse_currency(
  event_type : @eventing.EventType,
  raw : String,
) -> CodecLawCurrency raise @eventing.CodecError {
  match raw {
    "USD" => Usd
    "EUR" => Eur
    "GBP" => Gbp
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="unknown currency",
      )
  }
}

///|
fn pick_codec_law_currency(rng : @quickcheck.RandomState) -> CodecLawCurrency {
  match rng.next_positive_int() % 3 {
    0 => Usd
    1 => Eur
    _ => Gbp
  }
}

///|
fn pick_non_empty_ascii(size : Int32, rng : @quickcheck.RandomState) -> String {
  let max_len = clamp_len(size, 1, 24)
  let len = rng.next_positive_int() % max_len + 1
  let chars : Array[Char] = []
  for _ in 0..<len {
    chars.push(pick_char(edge_chars, rng))
  }
  chars_to_string(chars)
}

///|
impl @quickcheck.Arbitrary for CodecLawEvent with fn arbitrary(size, rng) {
  match rng.next_positive_int() % 3 {
    0 => Opened(owner=pick_non_empty_ascii(size, rng))
    1 => {
      let cap = clamp_len(size, 1, 50_000)
      let amount_minor = rng.next_positive_int() % cap + 1
      Deposited(amount_minor~, currency=pick_codec_law_currency(rng))
    }
    _ => Closed
  }
}

///|
impl @quickcheck.Shrink for CodecLawEvent with fn shrink(self) {
  let out : Array[CodecLawEvent] = []
  match self {
    Opened(owner~) => if owner.length() > 1 { out.push(Opened(owner="a")) }
    Deposited(amount_minor~, currency~) => {
      if amount_minor > 1 {
        out.push(Deposited(amount_minor=1, currency~))
        let half = amount_minor / 2
        if half > 1 {
          out.push(Deposited(amount_minor=half, currency~))
        }
      }
      if currency != Usd {
        out.push(Deposited(amount_minor~, currency=Usd))
      }
    }
    Closed => ()
  }
  out.iter()
}

///|
impl @quickcheck.Arbitrary for CodecLawBinaryFrame with fn arbitrary(size, rng) {
  let tag = (rng.next_positive_int() % 256).to_byte()
  let max_len = clamp_len(size, 0, 48)
  let len = if max_len == 0 { 0 } else { rng.next_positive_int() % max_len }
  let body : Array[Byte] = []
  for _ in 0..<len {
    body.push((rng.next_positive_int() % 256).to_byte())
  }
  { tag, body, }
}

///|
impl @quickcheck.Shrink for CodecLawBinaryFrame with fn shrink(self) {
  let out : Array[CodecLawBinaryFrame] = []
  if !self.body.is_empty() {
    out.push({ tag: self.tag, body: [], })
    if self.body.length() > 1 {
      let shrunk : Array[Byte] = []
      for i in 0..<(self.body.length() / 2) {
        shrunk.push(self.body[i])
      }
      out.push({ tag: self.tag, body: shrunk, })
    }
  }
  out.iter()
}

///|
impl @quickcheck.Arbitrary for CodecLawEvolutionInput with fn arbitrary(
  size,
  rng,
) {
  let cap = clamp_len(size, 1, 10_000)
  let amount = rng.next_positive_int() % cap + 1
  let currency = pick_codec_law_currency(rng)
  match rng.next_positive_int() % 5 {
    0 => V1Deposit(amount~)
    1 => V2Deposit(amount~, currency~)
    2 => V3Deposit(amount_minor=amount * 100, currency~)
    3 =>
      V4Deposit(
        amount_minor=amount * 100,
        currency~,
        source=pick_non_empty_ascii(size, rng),
      )
    _ => UnmatchedEvent(label=pick_non_empty_ascii(size, rng))
  }
}

///|
impl @quickcheck.Shrink for CodecLawEvolutionInput with fn shrink(self) {
  let out : Array[CodecLawEvolutionInput] = []
  match self {
    V1Deposit(amount~) =>
      if amount > 1 {
        out.push(V1Deposit(amount=1))
        let half = amount / 2
        if half > 1 {
          out.push(V1Deposit(amount=half))
        }
      }
    V2Deposit(amount~, currency~) => {
      if amount > 1 {
        out.push(V2Deposit(amount=1, currency~))
      }
      if currency != Usd {
        out.push(V2Deposit(amount~, currency=Usd))
      }
    }
    V3Deposit(amount_minor~, currency~) => {
      if amount_minor > 100 {
        out.push(V3Deposit(amount_minor=100, currency~))
      }
      if currency != Usd {
        out.push(V3Deposit(amount_minor~, currency=Usd))
      }
    }
    V4Deposit(amount_minor~, currency~, source~) => {
      if amount_minor > 100 {
        out.push(V4Deposit(amount_minor=100, currency~, source~))
      }
      if source.length() > 1 {
        out.push(V4Deposit(amount_minor~, currency~, source="a"))
      }
    }
    UnmatchedEvent(label~) =>
      if label.length() > 1 {
        out.push(UnmatchedEvent(label="a"))
      }
  }
  out.iter()
}

///|
fn codec_law_require_obj(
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
fn codec_law_require_int(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  key : String,
) -> Int32 raise @eventing.CodecError {
  match fields.get(key) {
    Some(Number(n, ..)) => {
      let v = n.to_int()
      if v <= 0 || v.to_double() != n {
        raise @eventing.CodecError::MalformedPayload(
          event_type~,
          reason="field \{key} must be a positive integer",
        )
      }
      v
    }
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing or invalid integer field \{key}",
      )
  }
}

///|
fn codec_law_require_str(
  event_type : @eventing.EventType,
  fields : Map[String, Json],
  key : String,
) -> String raise @eventing.CodecError {
  match fields.get(key) {
    Some(String(s)) => s
    _ =>
      raise @eventing.CodecError::MalformedPayload(
        event_type~,
        reason="missing or invalid string field \{key}",
      )
  }
}

///|
fn codec_law_json_codec() -> @eventing.EventCodec[CodecLawEvent] raise {
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v3_t = @eventing.EventType("account.deposited.v3")
  let closed_t = @eventing.EventType("account.closed.v1")
  let v1 = @eventing.SchemaVersion::first()
  let v3 = @eventing.SchemaVersion(3)
  @eventing.EventCodec(
    encode=evt => {
      match evt {
        Opened(owner~) =>
          @eventing.EncodedEvent(
            event_type=opened_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({ "owner": owner }),
          )
        Deposited(amount_minor~, currency~) =>
          @eventing.EncodedEvent(
            event_type=deposited_v3_t,
            schema_version=v3,
            payload=@eventing.Payload::Json({
              "amount_minor": amount_minor,
              "currency": codec_law_currency_code(currency),
            }),
          )
        Closed =>
          @eventing.EncodedEvent(
            event_type=closed_t,
            schema_version=v1,
            payload=@eventing.Payload::Json({}),
          )
      }
    },
    decode=(event_type, payload) => {
      if event_type == opened_t {
        let fields = codec_law_require_obj(event_type, payload)
        Opened(owner=codec_law_require_str(event_type, fields, "owner"))
      } else if event_type == deposited_v3_t {
        let fields = codec_law_require_obj(event_type, payload)
        let amount_minor = codec_law_require_int(
          event_type, fields, "amount_minor",
        )
        let currency = codec_law_parse_currency(
          event_type,
          codec_law_require_str(event_type, fields, "currency"),
        )
        Deposited(amount_minor~, currency~)
      } else if event_type == closed_t {
        ignore(codec_law_require_obj(event_type, payload))
        Closed
      } else {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
    },
  )
}

///|
fn codec_law_binary_codec() -> @eventing.EventCodec[CodecLawBinaryFrame] raise {
  let frame_t = @eventing.EventType("frame.recorded.v1")
  let ct = @eventing.ContentType("application/vnd.eventing.frame")
  @eventing.EventCodec(
    encode=frame => {
      let bytes = Bytes::makei(frame.body.length() + 1, i => {
        if i == 0 {
          frame.tag
        } else {
          frame.body[i - 1]
        }
      })
      @eventing.EncodedEvent(
        event_type=frame_t,
        payload=@eventing.Payload::Binary(bytes, content_type=ct),
      )
    },
    decode=(event_type, payload) => {
      if event_type != frame_t {
        raise @eventing.CodecError::UnknownEventType(event_type~)
      }
      match payload {
        @eventing.Payload::Binary(bytes, content_type=actual_ct) => {
          if actual_ct != ct {
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="unexpected content type",
            )
          }
          if bytes.length() < 1 {
            raise @eventing.CodecError::MalformedPayload(
              event_type~,
              reason="empty binary frame",
            )
          }
          let body : Array[Byte] = []
          for i in 1..<bytes.length() {
            body.push(bytes[i])
          }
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
fn codec_law_upcaster_chain() -> (
  @eventing.Upcaster,
  @eventing.Upcaster,
  @eventing.Upcaster,
) raise {
  let v1 = @eventing.EventType("account.deposited.v1")
  let v2 = @eventing.EventType("account.deposited.v2")
  let v3 = @eventing.EventType("account.deposited.v3")
  let v4 = @eventing.EventType("account.deposited.v4")
  let u1 = @eventing.Upcaster::for_event_type(v1, payload => {
    let fields = codec_law_require_obj(v1, payload)
    let amount = codec_law_require_int(v1, fields, "amount")
    (v2, @eventing.Payload::Json({ "amount": amount, "currency": "USD" }))
  })
  let u2 = @eventing.Upcaster::for_event_type(v2, payload => {
    let fields = codec_law_require_obj(v2, payload)
    let amount = codec_law_require_int(v2, fields, "amount")
    let currency = codec_law_require_str(v2, fields, "currency")
    (
      v3,
      @eventing.Payload::Json({
        "amount_minor": amount * 100,
        "currency": currency,
      }),
    )
  })
  let u3 = @eventing.Upcaster::for_event_type(v3, payload => {
    let fields = codec_law_require_obj(v3, payload)
    let amount_minor = codec_law_require_int(v3, fields, "amount_minor")
    let currency = codec_law_require_str(v3, fields, "currency")
    (
      v4,
      @eventing.Payload::Json({
        "amount_minor": amount_minor,
        "currency": currency,
        "source": "legacy",
      }),
    )
  })
  (u1, u2, u3)
}

///|
fn evolution_input_to_wire(
  input : CodecLawEvolutionInput,
) -> (@eventing.EventType, @eventing.Payload) raise {
  match input {
    V1Deposit(amount~) =>
      (
        @eventing.EventType("account.deposited.v1"),
        @eventing.Payload::Json({ "amount": amount }),
      )
    V2Deposit(amount~, currency~) =>
      (
        @eventing.EventType("account.deposited.v2"),
        @eventing.Payload::Json({
          "amount": amount,
          "currency": codec_law_currency_code(currency),
        }),
      )
    V3Deposit(amount_minor~, currency~) =>
      (
        @eventing.EventType("account.deposited.v3"),
        @eventing.Payload::Json({
          "amount_minor": amount_minor,
          "currency": codec_law_currency_code(currency),
        }),
      )
    V4Deposit(amount_minor~, currency~, source~) =>
      (
        @eventing.EventType("account.deposited.v4"),
        @eventing.Payload::Json({
          "amount_minor": amount_minor,
          "currency": codec_law_currency_code(currency),
          "source": source,
        }),
      )
    UnmatchedEvent(label~) =>
      (
        @eventing.EventType("account.audit.v1"),
        @eventing.Payload::Json({ "label": label }),
      )
  }
}

///|
test "law: JSON EventCodec round-trips domain events with explicit wire EventType names" {
  let codec = codec_law_json_codec()
  let opened_t = @eventing.EventType("account.opened.v1")
  let deposited_v3_t = @eventing.EventType("account.deposited.v3")
  let closed_t = @eventing.EventType("account.closed.v1")
  @expect.for_all(
    (event : CodecLawEvent) => {
      let encoded = codec.encode(event)
      let expected_type = match event {
        Opened(..) => opened_t
        Deposited(..) => deposited_v3_t
        Closed => closed_t
      }
      let decoded_via_encoded = codec.decode_encoded(encoded)
      let decoded_via_pair = codec.decode(
        encoded.event_type(),
        encoded.payload(),
      )
      @expect.expect_all(s => {
        s.expect(encoded.event_type()).to_equal(expected_type)
        s.expect(encoded.payload().kind()).to_equal(@eventing.PayloadKind::Json)
        s.expect(decoded_via_encoded).to_equal(event)
        s.expect(decoded_via_pair).to_equal(event)
      })
    },
    count=100,
    max_size=64,
    seed=20260421UL,
  )
}

///|
test "law: binary EventCodec round-trips arbitrary byte frames" {
  let codec = codec_law_binary_codec()
  let frame_t = @eventing.EventType("frame.recorded.v1")
  @expect.for_all(
    (frame : CodecLawBinaryFrame) => {
      let encoded = codec.encode(frame)
      let decoded = codec.decode_encoded(encoded)
      @expect.expect_all(s => {
        s.expect(encoded.event_type()).to_equal(frame_t)
        s
        .expect(encoded.payload().kind())
        .to_equal(@eventing.PayloadKind::Binary)
        s.expect(decoded).to_equal(frame)
      })
    },
    count=100,
    max_size=64,
    seed=20260422UL,
  )
}

///|
test "law: unknown EventType and PayloadKind mismatch always raise typed CodecError" {
  let json_codec = codec_law_json_codec()
  let bin_codec = codec_law_binary_codec()
  let opened_t = @eventing.EventType("account.opened.v1")
  let frame_t = @eventing.EventType("frame.recorded.v1")
  let bin_ct = @eventing.ContentType("application/octet-stream")
  @expect.for_all(
    (pair : (ValidIdentifierText, CodecLawBinaryFrame)) => {
      let suffix = pair.0.text()
      let unknown_raw = if suffix.length() > 240 {
        "unregistered.evt"
      } else {
        "unregistered." + suffix
      }
      let unknown_type = @eventing.EventType(unknown_raw)
      try
        ignore(json_codec.decode(unknown_type, @eventing.Payload::Json({})))
      catch {
        @eventing.CodecError::UnknownEventType(event_type=actual) =>
          @expect.expect(actual).to_equal(unknown_type)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected UnknownEventType")
      }
      let raw_bytes = Bytes::makei(pair.1.body.length(), i => pair.1.body[i])
      try
        ignore(
          json_codec.decode(
            opened_t,
            @eventing.Payload::Binary(raw_bytes, content_type=bin_ct),
          ),
        )
      catch {
        @eventing.CodecError::PayloadMismatch(
          event_type=actual_t,
          expected=@eventing.PayloadKind::Json,
          actual=@eventing.PayloadKind::Binary,
        ) => @expect.expect(actual_t).to_equal(opened_t)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected PayloadMismatch on JSON codec")
      }
      try ignore(bin_codec.decode(frame_t, @eventing.Payload::Json({}))) catch {
        @eventing.CodecError::PayloadMismatch(
          event_type=actual_t,
          expected=@eventing.PayloadKind::Binary,
          actual=@eventing.PayloadKind::Json,
        ) => @expect.expect(actual_t).to_equal(frame_t)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected PayloadMismatch on binary codec")
      }
    },
    count=80,
    max_size=48,
    seed=20260423UL,
  )
}

///|
test "law: Upcaster::identity and empty pipeline are left and right identities" {
  let (u1, u2, _) = codec_law_upcaster_chain()
  let combined = @eventing.Upcaster::pipeline([u1, u2])
  let id = @eventing.Upcaster::identity()
  let empty = @eventing.Upcaster::pipeline([])
  let left_id_pipe = @eventing.Upcaster::pipeline([id, combined])
  let right_id_pipe = @eventing.Upcaster::pipeline([combined, id])
  let left_id_then = id.and_then(combined)
  let right_id_then = combined.and_then(id)
  @expect.for_all(
    (input : CodecLawEvolutionInput) => {
      let (et, payload) = evolution_input_to_wire(input)
      let direct = combined.apply(et, payload)
      @expect.expect_all(s => {
        s.expect(id.apply(et, payload)).to_equal((et, payload))
        s.expect(empty.apply(et, payload)).to_equal((et, payload))
        s.expect(left_id_pipe.apply(et, payload)).to_equal(direct)
        s.expect(right_id_pipe.apply(et, payload)).to_equal(direct)
        s.expect(left_id_then.apply(et, payload)).to_equal(direct)
        s.expect(right_id_then.apply(et, payload)).to_equal(direct)
      })
    },
    count=100,
    max_size=64,
    seed=20260424UL,
  )
}

///|
test "law: Upcaster pipeline and and_then composition are associative" {
  let (u1, u2, u3) = codec_law_upcaster_chain()
  let flat = @eventing.Upcaster::pipeline([u1, u2, u3])
  let left_grouped = @eventing.Upcaster::pipeline([
    @eventing.Upcaster::pipeline([u1, u2]),
    u3,
  ])
  let right_grouped = @eventing.Upcaster::pipeline([
    u1,
    @eventing.Upcaster::pipeline([u2, u3]),
  ])
  let left_then = u1.and_then(u2).and_then(u3)
  let right_then = u1.and_then(u2.and_then(u3))
  @expect.for_all(
    (input : CodecLawEvolutionInput) => {
      let (et, payload) = evolution_input_to_wire(input)
      let expected = flat.apply(et, payload)
      @expect.expect_all(s => {
        s.expect(left_grouped.apply(et, payload)).to_equal(expected)
        s.expect(right_grouped.apply(et, payload)).to_equal(expected)
        s.expect(left_then.apply(et, payload)).to_equal(expected)
        s.expect(right_then.apply(et, payload)).to_equal(expected)
      })
    },
    count=100,
    max_size=64,
    seed=20260425UL,
  )
}

///|
test "law: EventCodec::with_upcaster preserves encode and respects pipeline composition on decode" {
  let base_codec = codec_law_json_codec()
  let (u1, u2, _) = codec_law_upcaster_chain()
  let with_id = base_codec.with_upcaster(@eventing.Upcaster::identity())
  let with_pipe = base_codec.with_upcaster(
    @eventing.Upcaster::pipeline([u1, u2]),
  )
  let with_nested = base_codec.with_upcaster(u2).with_upcaster(u1)
  @expect.for_all(
    (pair : (CodecLawEvent, CodecLawEvolutionInput)) => {
      let evt = pair.0
      let base_encoded = base_codec.encode(evt)
      @expect.expect_all(s => {
        s.expect(with_id.encode(evt)).to_equal(base_encoded)
        s.expect(with_pipe.encode(evt)).to_equal(base_encoded)
        s.expect(with_nested.encode(evt)).to_equal(base_encoded)
        s.expect(with_id.decode_encoded(base_encoded)).to_equal(evt)
        s.expect(with_pipe.decode_encoded(base_encoded)).to_equal(evt)
        s.expect(with_nested.decode_encoded(base_encoded)).to_equal(evt)
      })
      match pair.1 {
        V1Deposit(..) | V2Deposit(..) | V3Deposit(..) => {
          let (et, payload) = evolution_input_to_wire(pair.1)
          let decoded_pipe = with_pipe.decode(et, payload)
          let decoded_nested = with_nested.decode(et, payload)
          @expect.expect(decoded_pipe).to_equal(decoded_nested)
        }
        V4Deposit(..) | UnmatchedEvent(..) => ()
      }
    },
    count=100,
    max_size=64,
    seed=20260426UL,
  )
}
