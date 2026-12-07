///|
test "ReadStreamOptions defaults, constructors, accessors, and immutable builders" {
  let default_opts = @eventing.ReadStreamOptions::default()
  let empty_opts = @eventing.ReadStreamOptions()
  let trait_default : @eventing.ReadStreamOptions = Default::default()
  assert_eq(default_opts, empty_opts)
  assert_eq(default_opts, trait_default)
  assert_eq(default_opts.from_version(), None)
  assert_eq(default_opts.direction(), @eventing.ReadDirection::Forward)
  assert_eq(default_opts.batch_size(), None)
  let v3 = @eventing.StreamVersion(3L)
  let b10 = @eventing.BatchSize(10)
  let constructed = @eventing.ReadStreamOptions(
    from_version=v3,
    direction=Backward,
    batch_size=b10,
  )
  assert_eq(constructed.from_version(), Some(v3))
  assert_eq(constructed.direction(), @eventing.ReadDirection::Backward)
  assert_eq(constructed.batch_size(), Some(b10))
  let updated = default_opts
    .with_from_version(Some(v3))
    .with_direction(Backward)
    .with_batch_size(Some(b10))
  assert_eq(updated, constructed)
  assert_eq(default_opts.from_version(), None)
  assert_eq(default_opts.direction(), @eventing.ReadDirection::Forward)
  assert_eq(default_opts.batch_size(), None)
  let cleared = updated
    .with_from_version(None)
    .with_direction(Forward)
    .with_batch_size(None)
  assert_eq(cleared, default_opts)
}

///|
test "ReadAllOptions defaults, constructors, accessors, and immutable builders" {
  let default_opts = @eventing.ReadAllOptions::default()
  let empty_opts = @eventing.ReadAllOptions()
  let trait_default : @eventing.ReadAllOptions = Default::default()
  assert_eq(default_opts, empty_opts)
  assert_eq(default_opts, trait_default)
  assert_eq(default_opts.after_position(), None)
  assert_eq(default_opts.stream_type(), None)
  assert_eq(default_opts.batch_size(), None)
  let pos = @eventing.GlobalPosition(42L)
  let stream_type = @eventing.StreamType("account")
  let batch_size = @eventing.BatchSize(25)
  let constructed = @eventing.ReadAllOptions(
    after_position=pos,
    stream_type~,
    batch_size~,
  )
  assert_eq(constructed.after_position(), Some(pos))
  assert_eq(constructed.stream_type(), Some(stream_type))
  assert_eq(constructed.batch_size(), Some(batch_size))
  let updated = default_opts
    .with_after_position(Some(pos))
    .with_stream_type(Some(stream_type))
    .with_batch_size(Some(batch_size))
  assert_eq(updated, constructed)
  assert_eq(default_opts.after_position(), None)
  assert_eq(default_opts.stream_type(), None)
  assert_eq(default_opts.batch_size(), None)
  let cleared = updated
    .with_after_position(None)
    .with_stream_type(None)
    .with_batch_size(None)
  assert_eq(cleared, default_opts)
}

///|
test "Snapshot preserves validated coordinates and isolates mutable JSON payloads" {
  let stream_id = @eventing.StreamId("account-42")
  let stream_version = @eventing.StreamVersion(10L)
  let recorded_at = @eventing.Timestamp(50_000L)
  let nested : Array[Json] = [Json::string("open")]
  let obj : Map[String, Json] = Map([
    ("balance", Json::number(250.0)),
    ("flags", Json::array(nested)),
  ])
  let snap_default = @eventing.Snapshot(
    stream_id~,
    stream_version~,
    payload=@eventing.Payload::Json(Json::object(obj)),
    recorded_at~,
  )
  nested.push(Json::string("mutated-input"))
  obj["balance"] = Json::number(0.0)
  assert_eq(snap_default.stream_id(), stream_id)
  assert_eq(snap_default.stream_version(), stream_version)
  assert_eq(snap_default.schema_version(), @eventing.SchemaVersion::first())
  assert_eq(snap_default.recorded_at(), recorded_at)
  let expected_payload = @eventing.Payload::Json({
    "balance": 250,
    "flags": ["open"],
  })
  assert_eq(snap_default.payload(), expected_payload)
  match snap_default.payload() {
    @eventing.Payload::Json(Object(out)) => {
      out["balance"] = Json::number(999.0)
      match out.get("flags") {
        Some(Array(flags)) => flags.push(Json::string("mutated-output"))
        _ => fail("expected flags array")
      }
    }
    _ => fail("expected JSON object payload")
  }
  assert_eq(snap_default.payload(), expected_payload)
  let ct = @eventing.ContentType("application/octet-stream")
  let bin_snap = @eventing.Snapshot(
    stream_id~,
    stream_version=@eventing.StreamVersion(20L),
    schema_version=@eventing.SchemaVersion(2),
    payload=@eventing.Payload::Binary(b"\xCA\xFE", content_type=ct),
    recorded_at=@eventing.Timestamp(60_000L),
  )
  assert_eq(bin_snap.schema_version(), @eventing.SchemaVersion(2))
  assert_eq(
    bin_snap.payload(),
    @eventing.Payload::Binary(b"\xCA\xFE", content_type=ct),
  )
}

///|
test "EventStoreError variants including CodecError support exhaustive pattern matching" {
  let stream_id = @eventing.StreamId("account-1")
  let event_id = @eventing.EventId("evt-1")
  let event_type = @eventing.EventType("account.opened.v1")
  let codec_errors : ReadOnlyArray[@eventing.CodecError] = [
    @eventing.CodecError::UnknownEventType(event_type~),
    @eventing.CodecError::PayloadMismatch(
      event_type~,
      expected=Json,
      actual=Binary,
    ),
    @eventing.CodecError::MalformedPayload(
      event_type~,
      reason="missing balance",
    ),
    @eventing.CodecError::EncodeFailed(reason="unsupported variant"),
    @eventing.CodecError::UpcastFailed(event_type~, reason="missing v1 field"),
  ]
  assert_eq(codec_errors.length(), 5)
  let store_errors : ReadOnlyArray[@eventing.EventStoreError] = [
    @eventing.EventStoreError::ConcurrencyConflict(
      stream_id~,
      expected=NoStream,
      actual=Some(@eventing.StreamVersion::first()),
    ),
    @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id~),
    @eventing.EventStoreError::CodecError(codec_errors[0]),
    @eventing.EventStoreError::InvalidStream(
      stream_id~,
      reason="stream is archived",
    ),
    @eventing.EventStoreError::StorageError(reason="disk full"),
  ]
  let tags : Array[String] = []
  for err in store_errors {
    let tag = match err {
      ConcurrencyConflict(stream_id=s, expected=NoStream, actual=Some(_)) => {
        assert_eq(s, stream_id)
        "conflict"
      }
      ConcurrencyConflict(_) => "conflict-other"
      DuplicateEventId(stream_id=s, event_id=id) => {
        assert_eq(s, stream_id)
        assert_eq(id, event_id)
        "duplicate"
      }
      CodecError(UnknownEventType(event_type=et)) => {
        assert_eq(et, event_type)
        "codec"
      }
      CodecError(_) => "codec-other"
      InvalidStream(stream_id=s, reason=_) => {
        assert_eq(s, stream_id)
        "invalid-stream"
      }
      StorageError(reason=_) => "storage"
    }
    tags.push(tag)
  }
  assert_eq(tags, [
    "conflict", "duplicate", "codec", "invalid-stream", "storage",
  ])
}
