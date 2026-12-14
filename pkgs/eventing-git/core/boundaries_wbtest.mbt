///|
test "nonempty and size limits apply to the entire frozen batch" {
  let key = BatchId("batch")
  let stream = @eventing.StreamId("stream")
  let base = Prefix::empty()
  let empty = try {
    ignore(Batch(key, stream, base, []))
    false
  } catch {
    EmptyBatch => true
    _ => false
  }
  assert_true(empty)
  let events = []
  for n in 0..<4096 {
    events.push(Event(@eventing.EventId("event-\{n}"), b""))
  }
  let full = Batch(key, stream, base, events)
  events.push(events[0])
  let too_many = try {
    ignore(Batch(key, stream, base, events))
    false
  } catch {
    LimitExceeded("event count") => true
    _ => false
  }
  assert_true(too_many)
  let duplicate = try {
    ignore(Batch(key, stream, base, [events[0], events[0]]))
    false
  } catch {
    IdentityConflict(_) => true
    _ => false
  }
  assert_true(duplicate)
  events[0] = Event(@eventing.EventId("full"), Bytes::make(4194304, b'x'))
  assert_true(full.events[0].payload == b"")
  ignore(Batch(key, stream, base, [events[0]]))
  let extra = Event(@eventing.EventId("extra"), b"x")
  let too_large = try {
    ignore(Batch(key, stream, base, [events[0], extra]))
    false
  } catch {
    LimitExceeded("payload") => true
    _ => false
  }
  assert_true(too_large)
}

///|
test "journal and cursor records must be canonical with known versions" {
  let empty = encode([])
  for
    broken in [
      empty + " ",
      empty.replace(old="\"format\":1", new="\"format\":2"),
      "{}",
      "{",
    ] {
    assert_true(
      try {
        ignore(decode(broken))
        false
      } catch {
        _ => true
      },
    )
  }
  for broken in ["[2,[]]", "[1,[[\"a\",1,\"bad\"]]]", "[1,[]] ", "[]"] {
    assert_true(
      try {
        ignore(Cursor::decode(broken))
        false
      } catch {
        _ => true
      },
    )
  }
  assert_true(
    try {
      ignore(BatchId(""))
      false
    } catch {
      _ => true
    },
  )
  let stream = @eventing.StreamId("a")
  let event = Event(@eventing.EventId("event"), b"ok")
  let batch = Batch(BatchId("batch"), stream, Prefix::empty(), [event])
  let wrong = encode([batch]).replace(
    old=batch.base.digest,
    new=@digest.sha256_hex(b"other"),
  )
  assert_true(
    try {
      ignore(decode(wrong))
      false
    } catch {
      _ => true
    },
  )
  let history = History::from_committed([batch])
  let stale = Batch(BatchId("stale"), stream, Prefix::empty(), [
    Event(@eventing.EventId("new"), b"x"),
  ])
  let mismatch = try {
    ignore(history.append(stale))
    false
  } catch {
    ChangedPrefix(_) => true
    _ => false
  }
  assert_true(mismatch)
  let other = Batch(
    BatchId("other"),
    @eventing.StreamId("b"),
    Prefix::empty(),
    [event],
  )
  let reused = try {
    ignore(history.append(other))
    false
  } catch {
    IdentityConflict(_) => true
    _ => false
  }
  assert_true(reused)
  assert_true(
    try {
      ignore(History::from_committed([batch, batch]))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(History::empty().since(history.cursor()))
      false
    } catch {
      _ => true
    },
  )
}
