///|
test "Payload, ProposedEvent, StoredEvent, and AppendResult preserve validated values" {
  let json_payload = @eventing.Payload::Json({ "amount": 50 })
  let ct = @eventing.ContentType("application/octet-stream")
  let bytes : Bytes = b"\x01\x02\x03"
  let bin_payload = @eventing.Payload::Binary(bytes, content_type=ct)
  assert_eq(
    bin_payload,
    @eventing.Payload::Binary(b"\x01\x02\x03", content_type=ct),
  )
  let event_id = @eventing.EventId("evt-1")
  let event_type = @eventing.EventType("account.deposited.v1")
  let schema_version = @eventing.SchemaVersion(2)
  let metadata = @eventing.EventMetadata(
    correlation_id=@eventing.CorrelationId("corr-1"),
    causation_id=@eventing.CausationId("caus-1"),
    custom=Map([("tenant", "acme")]),
  )
  let proposed_default = @eventing.ProposedEvent(
    event_id~,
    event_type~,
    payload=json_payload,
  )
  assert_eq(proposed_default.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(proposed_default.metadata(), @eventing.EventMetadata::empty())
  let proposed = @eventing.ProposedEvent(
    event_id~,
    event_type~,
    schema_version~,
    payload=json_payload,
    metadata~,
  )
  assert_eq(proposed.event_id(), event_id)
  assert_eq(proposed.event_type(), event_type)
  assert_eq(proposed.schema_version(), schema_version)
  assert_eq(proposed.payload(), json_payload)
  assert_eq(proposed.metadata(), metadata)
  let stream_id = @eventing.StreamId("account-1")
  let stream_type = @eventing.StreamType("account")
  let stream_version = @eventing.StreamVersion::first()
  let global_position = @eventing.GlobalPosition::first()
  let recorded_at = @eventing.Timestamp(12_345L)
  let stored_default = @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_version~,
    global_position~,
    event_type~,
    recorded_at~,
    data=bin_payload,
  )
  assert_eq(stored_default.stream_type(), None)
  assert_eq(stored_default.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(stored_default.metadata(), @eventing.EventMetadata::empty())
  let stored = @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_type~,
    stream_version~,
    global_position~,
    event_type~,
    schema_version~,
    recorded_at~,
    metadata~,
    data=bin_payload,
  )
  assert_eq(stored.event_id(), event_id)
  assert_eq(stored.stream_id(), stream_id)
  assert_eq(stored.stream_type(), Some(stream_type))
  assert_eq(stored.stream_version(), stream_version)
  assert_eq(stored.global_position(), global_position)
  assert_eq(stored.event_type(), event_type)
  assert_eq(stored.schema_version(), schema_version)
  assert_eq(stored.recorded_at(), recorded_at)
  assert_eq(stored.metadata(), metadata)
  assert_eq(stored.data(), bin_payload)
  let mapped = stored.map_data(_ => "decoded-event")
  assert_eq(mapped.event_id(), event_id)
  assert_eq(mapped.stream_id(), stream_id)
  assert_eq(mapped.stream_type(), Some(stream_type))
  assert_eq(mapped.stream_version(), stream_version)
  assert_eq(mapped.global_position(), global_position)
  assert_eq(mapped.event_type(), event_type)
  assert_eq(mapped.schema_version(), schema_version)
  assert_eq(mapped.recorded_at(), recorded_at)
  assert_eq(mapped.metadata(), metadata)
  assert_eq(mapped.data(), "decoded-event")
  let result = @eventing.AppendResult(
    stream_id~,
    next_expected_version=Some(stream_version),
    last_global_position=Some(global_position),
    recorded_events=[stored],
  )
  assert_eq(result.stream_id(), stream_id)
  assert_eq(result.next_expected_version(), Some(stream_version))
  assert_eq(result.last_global_position(), Some(global_position))
  assert_eq(result.recorded_events(), [stored])
}

///|
test "ProposedEvent and AppendResult isolate nested mutable JSON arrays and objects" {
  let nested_items : Array[Json] = [Json::number(1.0)]
  let nested_meta : Map[String, Json] = Map([("currency", Json::string("USD"))])
  let root_obj : Map[String, Json] = Map([
    ("items", Json::array(nested_items)),
    ("meta", Json::object(nested_meta)),
  ])
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-iso-1"),
    event_type=@eventing.EventType("account.deposited.v1"),
    payload=@eventing.Payload::Json(Json::object(root_obj)),
  )
  nested_items.push(Json::number(999.0))
  nested_meta["currency"] = Json::string("MUTATED")
  root_obj["injected"] = Json::boolean(true)
  let expected_payload = @eventing.Payload::Json({
    "items": [1],
    "meta": { "currency": "USD" },
  })
  assert_eq(proposed.payload(), expected_payload)
  match proposed.payload() {
    @eventing.Payload::Json(Object(out_root)) => {
      out_root["tampered"] = Json::boolean(true)
      match out_root.get("items") {
        Some(Array(out_items)) => out_items.push(Json::number(2.0))
        _ => fail("expected items array")
      }
      match out_root.get("meta") {
        Some(Object(out_meta)) => out_meta["currency"] = Json::string("EUR")
        _ => fail("expected meta object")
      }
    }
    _ => fail("expected JSON object payload")
  }
  assert_eq(proposed.payload(), expected_payload)
  let stored_in = @eventing.StoredEvent(
    event_id=@eventing.EventId("evt-iso-1"),
    stream_id=@eventing.StreamId("account-iso"),
    stream_version=@eventing.StreamVersion::first(),
    global_position=@eventing.GlobalPosition::first(),
    event_type=@eventing.EventType("account.deposited.v1"),
    recorded_at=@eventing.Timestamp::zero(),
    data=@eventing.Payload::Json(
      Json::object(Map([("items", Json::array([Json::number(1.0)]))])),
    ),
  )
  let append_res = @eventing.AppendResult(
    stream_id=@eventing.StreamId("account-iso"),
    next_expected_version=Some(@eventing.StreamVersion::first()),
    last_global_position=Some(@eventing.GlobalPosition::first()),
    recorded_events=[stored_in],
  )
  match append_res.recorded_events()[0].data() {
    @eventing.Payload::Json(Object(out_root)) =>
      match out_root.get("items") {
        Some(Array(out_items)) => out_items.push(Json::number(77.0))
        _ => fail("expected items array")
      }
    _ => fail("expected JSON object payload")
  }
  assert_eq(
    append_res.recorded_events()[0].data(),
    @eventing.Payload::Json({ "items": [1] }),
  )
}
