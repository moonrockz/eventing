///|
test "EventNotification::parse_json decodes valid payloads with and without stream_type" {
  let with_type = @sql.EventNotification::parse_json(
    "{\"stream_id\":\"account-42\",\"stream_type\":\"account\",\"last_seq_id\":42,\"event_count\":3}",
  )
  assert_eq(with_type.stream_id().as_string(), "account-42")
  assert_eq(with_type.stream_type(), Some(@eventing.StreamType("account")))
  assert_eq(with_type.last_global_position().to_int64(), 42L)
  assert_eq(with_type.event_count().to_int(), 3)
  assert_eq(
    @sql.EventNotification::parse_json(with_type.to_json_string()),
    with_type,
  )

  let with_null_type = @sql.EventNotification::parse_json(
    "{\"stream_id\":\"account-99\",\"stream_type\":null,\"last_seq_id\":1,\"event_count\":1}",
  )
  assert_eq(with_null_type.stream_id().as_string(), "account-99")
  assert_eq(with_null_type.stream_type(), None)
  assert_eq(with_null_type.last_global_position().to_int64(), 1L)
  assert_eq(with_null_type.event_count().to_int(), 1)

  let omitted_type = @sql.EventNotification::parse_json(
    "{\"stream_id\":\"account-99\",\"last_seq_id\":9223372036854775807,\"event_count\":2147483647}",
  )
  assert_eq(omitted_type.stream_type(), None)
  assert_eq(
    omitted_type.last_global_position().to_int64(),
    9223372036854775807L,
  )
  assert_eq(omitted_type.event_count().to_int(), 2147483647)
}

///|
test "EventNotification::parse_json rejects malformed JSON, missing fields, and boundary violations" {
  // Malformed JSON
  try ignore(@sql.EventNotification::parse_json("{not json")) catch {
    @sql.EventNotificationError::InvalidJson(..) => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected InvalidJson")
  }

  // Non-object JSON
  try ignore(@sql.EventNotification::parse_json("[1,2,3]")) catch {
    @sql.EventNotificationError::ExpectedJsonObject(..) => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected ExpectedJsonObject")
  }

  // Missing required fields
  for
    pair in [
      ("stream_id", "{\"last_seq_id\":1,\"event_count\":1}"),
      ("last_seq_id", "{\"stream_id\":\"s1\",\"event_count\":1}"),
      ("event_count", "{\"stream_id\":\"s1\",\"last_seq_id\":1}"),
    ] {
    try ignore(@sql.EventNotification::parse_json(pair.1)) catch {
      @sql.EventNotificationError::MissingField(field~) =>
        assert_eq(field, pair.0)
      err => fail("unexpected error: \{@debug.to_string(err)}")
    } noraise {
      _ => fail("expected MissingField for \{pair.0}")
    }
  }

  // Fractional / non-integer numeric fields and wrong types
  for
    pair in [
      ("stream_id", "{\"stream_id\":123,\"last_seq_id\":1,\"event_count\":1}"),
      (
        "stream_type", "{\"stream_id\":\"s1\",\"stream_type\":42,\"last_seq_id\":1,\"event_count\":1}",
      ),
      (
        "last_seq_id", "{\"stream_id\":\"s1\",\"last_seq_id\":1.5,\"event_count\":1}",
      ),
      (
        "last_seq_id", "{\"stream_id\":\"s1\",\"last_seq_id\":9223372036854775808,\"event_count\":1}",
      ),
      (
        "event_count", "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":2147483648}",
      ),
      (
        "event_count", "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":-2147483649}",
      ),
      (
        "event_count", "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":\"2\"}",
      ),
    ] {
    try ignore(@sql.EventNotification::parse_json(pair.1)) catch {
      @sql.EventNotificationError::InvalidFieldType(field~, ..) =>
        assert_eq(field, pair.0)
      err => fail("unexpected error: \{@debug.to_string(err)}")
    } noraise {
      _ => fail("expected InvalidFieldType for \{pair.0}")
    }
  }

  // Domain validation failures: empty stream_id, empty stream_type, seq_id <= 0, event_count <= 0
  try
    ignore(
      @sql.EventNotification::parse_json(
        "{\"stream_id\":\"\",\"last_seq_id\":1,\"event_count\":1}",
      ),
    )
  catch {
    @sql.EventNotificationError::InvalidStreamId(..) => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected InvalidStreamId")
  }

  try
    ignore(
      @sql.EventNotification::parse_json(
        "{\"stream_id\":\"s1\",\"stream_type\":\"\",\"last_seq_id\":1,\"event_count\":1}",
      ),
    )
  catch {
    @sql.EventNotificationError::InvalidStreamType(..) => ()
    err => fail("unexpected error: \{@debug.to_string(err)}")
  } noraise {
    _ => fail("expected InvalidStreamType")
  }

  for bad_seq in [0L, -1L] {
    try
      ignore(
        @sql.EventNotification::parse_json(
          "{\"stream_id\":\"s1\",\"last_seq_id\":\{bad_seq},\"event_count\":1}",
        ),
      )
    catch {
      @sql.EventNotificationError::InvalidGlobalPosition(value~, ..) =>
        assert_eq(value, bad_seq)
      err => fail("unexpected error: \{@debug.to_string(err)}")
    } noraise {
      _ => fail("expected InvalidGlobalPosition for \{bad_seq}")
    }
  }

  for bad_count in [0, -1] {
    try
      ignore(
        @sql.EventNotification::parse_json(
          "{\"stream_id\":\"s1\",\"last_seq_id\":1,\"event_count\":\{bad_count}}",
        ),
      )
    catch {
      @sql.EventNotificationError::InvalidEventCount(value~, ..) =>
        assert_eq(value, bad_count)
      err => fail("unexpected error: \{@debug.to_string(err)}")
    } noraise {
      _ => fail("expected InvalidEventCount for \{bad_count}")
    }
  }
}
