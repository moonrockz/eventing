///|
test "SqlState validates 5-character uppercase ASCII alphanumeric codes" {
  let uq = @sql.SqlState("23505")
  assert_eq(uq, @sql.SqlState::unique_violation())
  assert_eq(uq.as_string(), "23505")
  assert_eq(Show::to_string(uq), "23505")
  assert_eq(@sql.SqlState::in_failed_sql_transaction().as_string(), "25P02")
  assert_eq(@sql.SqlState::serialization_failure().as_string(), "40001")
  assert_eq(@sql.SqlState::deadlock_detected().as_string(), "40P01")
  assert_eq(@sql.SqlState::parse_optional(Some("23505")), Some(uq))
  assert_eq(@sql.SqlState::parse_optional(Some("bad")), None)
  assert_eq(@sql.SqlState::parse_optional(None), None)
  for bad_len in ["", "2350", "235050"] {
    try ignore(@sql.SqlState(bad_len)) catch {
      @sql.SqlStateError::InvalidLength(input~, actual_length~) => {
        assert_eq(input, bad_len)
        assert_eq(actual_length, bad_len.length())
      }
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidLength for \{Repr(bad_len)}")
    }
  }
  for entry in [("25p02", 'p'), ("23-05", '-'), ("23 05", ' ')] {
    let (raw, bad_ch) = entry
    try ignore(@sql.SqlState(raw)) catch {
      @sql.SqlStateError::InvalidCharacter(input~, ch~) => {
        assert_eq(input, raw)
        assert_eq(ch, bad_ch)
      }
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidCharacter for \{Repr(raw)}")
    }
  }
}

///|
test "classify_server_error strictly identifies SQLSTATE 23505 without message text" {
  let uq = @sql.PgServerErrorInfo::from_raw(
    kind=@sql.PgErrorKind::Integrity,
    sqlstate=Some("23505"),
    vendor_code=None,
  )
  assert_eq(@sql.classify_server_error(uq), @sql.PgErrorClass::UniqueViolation)
  // Wrong ErrorKind must NOT classify as UniqueViolation.
  let wrong_kind = @sql.PgServerErrorInfo::from_raw(
    kind=@sql.PgErrorKind::Database,
    sqlstate=Some("23505"),
    vendor_code=None,
  )
  assert_eq(
    @sql.classify_server_error(wrong_kind),
    @sql.PgErrorClass::Other(
      kind=@sql.PgErrorKind::Database,
      sqlstate=Some(@sql.SqlState::unique_violation()),
    ),
  )
  // Non-None vendor_code must NOT classify as moonpostgres UniqueViolation.
  let with_code = @sql.PgServerErrorInfo::from_raw(
    kind=@sql.PgErrorKind::Integrity,
    sqlstate=Some("23505"),
    vendor_code=Some(1062),
  )
  assert_eq(
    @sql.classify_server_error(with_code),
    @sql.PgErrorClass::Other(
      kind=@sql.PgErrorKind::Integrity,
      sqlstate=Some(@sql.SqlState::unique_violation()),
    ),
  )
  // Other Integrity SQLSTATE (e.g. 23503 FK) stays Other.
  let fk = @sql.PgServerErrorInfo::from_raw(
    kind=@sql.PgErrorKind::Integrity,
    sqlstate=Some("23503"),
    vendor_code=None,
  )
  assert_eq(
    @sql.classify_server_error(fk),
    @sql.PgErrorClass::Other(
      kind=@sql.PgErrorKind::Integrity,
      sqlstate=Some(@sql.SqlState("23503")),
    ),
  )
  // Aborted transaction (25P02) and transient concurrency (40001 / 40P01).
  assert_eq(
    @sql.classify_server_error(
      @sql.PgServerErrorInfo::from_raw(
        kind=@sql.PgErrorKind::Operational,
        sqlstate=Some("25P02"),
      ),
    ),
    @sql.PgErrorClass::AbortedTransaction,
  )
  assert_eq(
    @sql.classify_server_error(
      @sql.PgServerErrorInfo::from_raw(
        kind=@sql.PgErrorKind::Operational,
        sqlstate=Some("40001"),
      ),
    ),
    @sql.PgErrorClass::TransientConcurrency,
  )
  assert_eq(
    @sql.classify_server_error(
      @sql.PgServerErrorInfo::from_raw(
        kind=@sql.PgErrorKind::Operational,
        sqlstate=Some("40P01"),
      ),
    ),
    @sql.PgErrorClass::TransientConcurrency,
  )
}

///|
test "find_duplicate_event_id reports first repeated EventId in encounter order" {
  let e1 = @eventing.EventId("evt-1")
  let e2 = @eventing.EventId("evt-2")
  let e3 = @eventing.EventId("evt-3")
  assert_eq(@sql.find_duplicate_event_id([]), None)
  assert_eq(@sql.find_duplicate_event_id([e1, e2, e3]), None)
  assert_eq(@sql.find_duplicate_event_id([e1, e2, e1, e2]), Some(e1))
  assert_eq(@sql.find_duplicate_event_id([e1, e2, e3, e2, e1]), Some(e2))
}

///|
test "resolve_unique_violation handles Any, NoStream, Exact, and StreamExists deterministically" {
  let stream_id = @eventing.StreamId("account-42")
  let e1 = @eventing.EventId("evt-1")
  let e2 = @eventing.EventId("evt-2")
  let v1 = @eventing.StreamVersion::first()
  let v2 = v1.next()
  // ExpectedVersion::Any retries when no incoming EventId collided, else DuplicateEventId.
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::Any,
      incoming_event_ids=[e1, e2],
      snapshot=@sql.StreamConflictSnapshot(actual_version=Some(v1)),
    ),
    @sql.UniqueViolationResolution::RetryAppend,
  )
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::Any,
      incoming_event_ids=[e1, e2],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=Some(v1),
        colliding_event_id=Some(e2),
      ),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=e2),
    ),
  )
  // NoStream / Exact with exact committed prefix -> IdempotentRetry.
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::NoStream,
      incoming_event_ids=[e1, e2],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=Some(v2),
        committed_prefix_event_ids=[e1, e2],
        colliding_event_id=Some(e1),
      ),
    ),
    @sql.UniqueViolationResolution::IdempotentRetry,
  )
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::Exact(v1),
      incoming_event_ids=[e2],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=Some(v2),
        committed_prefix_event_ids=[e2],
        colliding_event_id=Some(e2),
      ),
    ),
    @sql.UniqueViolationResolution::IdempotentRetry,
  )
  // Matching expected version with colliding EventId (tip or cross-stream reuse) -> DuplicateEventId.
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::Exact(v2),
      incoming_event_ids=[e1, e2],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=Some(v2),
        colliding_event_id=Some(e1),
      ),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=e1),
    ),
  )
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::NoStream,
      incoming_event_ids=[e1],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=None,
        colliding_event_id=Some(e1),
      ),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=e1),
    ),
  )
  // Stale expected version with non-matching partial prefix -> ConcurrencyConflict (even if an ID overlaps).
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::Exact(v1),
      incoming_event_ids=[e1, e2],
      snapshot=@sql.StreamConflictSnapshot(
        actual_version=Some(v2),
        committed_prefix_event_ids=[e2],
        colliding_event_id=Some(e1),
      ),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=@eventing.ExpectedVersion::Exact(v1),
        actual=Some(v2),
      ),
    ),
  )
  // Non-matching prefix with distinct EventIds -> ConcurrencyConflict.
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::NoStream,
      incoming_event_ids=[e2],
      snapshot=@sql.StreamConflictSnapshot(actual_version=Some(v1), committed_prefix_event_ids=[
        e1,
      ]),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=@eventing.ExpectedVersion::NoStream,
        actual=Some(v1),
      ),
    ),
  )
  // StreamExists retries if stream exists with no duplicate ID, else fails appropriately.
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::StreamExists,
      incoming_event_ids=[e2],
      snapshot=@sql.StreamConflictSnapshot(actual_version=Some(v1)),
    ),
    @sql.UniqueViolationResolution::RetryAppend,
  )
  assert_eq(
    @sql.resolve_unique_violation(
      stream_id~,
      expected=@eventing.ExpectedVersion::StreamExists,
      incoming_event_ids=[e2],
      snapshot=@sql.StreamConflictSnapshot(actual_version=None),
    ),
    @sql.UniqueViolationResolution::Fail(
      @eventing.EventStoreError::ConcurrencyConflict(
        stream_id~,
        expected=@eventing.ExpectedVersion::StreamExists,
        actual=None,
      ),
    ),
  )
}

///|
test "PgTxContext emits exact savepoint and rollback recovery statements for each transaction mode" {
  let auto = @sql.PgTxContext::Autocommit
  assert_eq(auto.before_attempt_sql(), [])
  assert_eq(auto.on_success_sql(), [])
  assert_eq(auto.on_error_recovery_sql(), [])
  assert_eq(auto.on_retry_prepare_sql(), [])
  let store_tx = @sql.PgTxContext::StoreOwnedTx
  assert_eq(store_tx.before_attempt_sql(), [])
  assert_eq(store_tx.on_success_sql(), [])
  assert_eq(store_tx.on_error_recovery_sql(), ["ROLLBACK"])
  assert_eq(store_tx.on_retry_prepare_sql(), ["BEGIN"])
  let caller_sp = @sql.PgTxContext::CallerOwnedTxSavepoint
  assert_eq(caller_sp.before_attempt_sql(), ["SAVEPOINT eventing_append_sp"])
  assert_eq(caller_sp.on_success_sql(), ["RELEASE SAVEPOINT eventing_append_sp"])
  assert_eq(caller_sp.on_error_recovery_sql(), [
    "ROLLBACK TO SAVEPOINT eventing_append_sp", "RELEASE SAVEPOINT eventing_append_sp",
  ])
  assert_eq(caller_sp.on_retry_prepare_sql(), [])
}
