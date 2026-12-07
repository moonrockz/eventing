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
  let proposed = @eventing.ProposedEvent(
    event_id~,
    event_type~,
    payload=json_payload,
  )
  assert_eq(proposed.event_id(), event_id)
  assert_eq(proposed.event_type(), event_type)
  assert_eq(proposed.payload(), json_payload)
  let stream_id = @eventing.StreamId("account-1")
  let stream_version = @eventing.StreamVersion::first()
  let global_position = @eventing.GlobalPosition::first()
  let recorded_at = @eventing.Timestamp(12_345L)
  let stored = @eventing.StoredEvent(
    event_id~,
    stream_id~,
    stream_version~,
    global_position~,
    event_type~,
    recorded_at~,
    data=bin_payload,
  )
  assert_eq(stored.event_id(), event_id)
  assert_eq(stored.stream_id(), stream_id)
  assert_eq(stored.stream_version(), stream_version)
  assert_eq(stored.global_position(), global_position)
  assert_eq(stored.event_type(), event_type)
  assert_eq(stored.recorded_at(), recorded_at)
  assert_eq(stored.data(), bin_payload)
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
