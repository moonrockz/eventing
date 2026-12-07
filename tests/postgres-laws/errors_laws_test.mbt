///|
let sqlstate_chars : ReadOnlyArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
  'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V',
  'W', 'X', 'Y', 'Z',
]

///|
let all_pg_error_kinds : ReadOnlyArray[@sql.PgErrorKind] = [
  @sql.PgErrorKind::Interface,
  @sql.PgErrorKind::Database,
  @sql.PgErrorKind::Data,
  @sql.PgErrorKind::Operational,
  @sql.PgErrorKind::Integrity,
  @sql.PgErrorKind::Programming,
  @sql.PgErrorKind::Internal,
  @sql.PgErrorKind::NotSupported,
]

///|
/// Valid 5-character `[0-9A-Z]{5}` SQLSTATE code.
#derive(Debug)
priv struct ValidSqlStateText {
  code : String
}

///|
impl @quickcheck.Arbitrary for ValidSqlStateText with fn arbitrary(_size, rng) {
  let sb = StringBuilder()
  for _ in 0..<5 {
    sb.write_char(pick_char(sqlstate_chars, rng))
  }
  { code: sb.to_string(), }
}

///|
impl @quickcheck.Shrink for ValidSqlStateText with fn shrink(_self) {
  [].iter()
}

///|
/// Arbitrary structured server error input for `classify_server_error` law.
#derive(Debug)
priv struct ServerErrorInput {
  kind_idx : Int32
  state_mode : Int32
  random_state : ValidSqlStateText
  vendor_code : Int32?
}

///|
impl @quickcheck.Arbitrary for ServerErrorInput with fn arbitrary(size, rng) {
  let kind_idx = rng.next_positive_int() % all_pg_error_kinds.length()
  let state_mode = rng.next_positive_int() % 6
  let random_state : ValidSqlStateText = @quickcheck.Arbitrary::arbitrary(
    size, rng,
  )
  let vendor_code : Int32? = if rng.next_positive_int() % 3 == 0 {
    Some(rng.next_positive_int() % 5000)
  } else {
    None
  }
  { kind_idx, state_mode, random_state, vendor_code, }
}

///|
impl @quickcheck.Shrink for ServerErrorInput with fn shrink(self) {
  let out : Array[ServerErrorInput] = []
  if self.vendor_code is Some(_) {
    out.push({ ..self, vendor_code: None, })
  }
  out.iter()
}

///|
/// Generated distinct event-id batch (`1..=8` unique IDs).
#derive(Debug)
priv struct DistinctBatchInput {
  count : Int32
  prefix : Int32
  stream_version : Int64
}

///|
impl @quickcheck.Arbitrary for DistinctBatchInput with fn arbitrary(size, rng) {
  let cap = clamp_int(size, 1, 8)
  let count = rng.next_positive_int() % cap + 1
  let prefix = rng.next_positive_int() % 1000
  let stream_version = (rng.next_positive_int() % 100 + 1).to_int64()
  { count, prefix, stream_version, }
}

///|
impl @quickcheck.Shrink for DistinctBatchInput with fn shrink(self) {
  let out : Array[DistinctBatchInput] = []
  if self.count > 1 {
    out.push({ ..self, count: self.count - 1, })
  }
  if self.stream_version > 1L {
    out.push({ ..self, stream_version: 1L, })
  }
  out.iter()
}

///|
fn make_distinct_ids(
  prefix : Int32,
  count : Int32,
) -> ReadOnlyArray[@eventing.EventId] raise @eventing.EventIdError {
  let out : Array[@eventing.EventId] = Array(capacity=count)
  for i in 0..<count {
    out.push(@eventing.EventId("evt-\{prefix}-\{i}"))
  }
  ReadOnlyArray::from_array(out)
}

///|
test "law: SqlState accepts all 5-char [0-9A-Z] codes and rejects wrong lengths" {
  @expect.for_all(
    (input : ValidSqlStateText) => {
      let state = @sql.SqlState(input.code)
      let short_text = input.code[0:4].to_owned()
      let long_text = input.code + "0"
      @expect.expect_all(s => {
        s.expect(state.as_string()).to_equal(input.code)
        s.expect(Show::to_string(state)).to_equal(input.code)
        s
        .expect(@sql.SqlState::parse_optional(Some(input.code)))
        .to_equal(Some(state))
        s.expect(@sql.SqlState::parse_optional(Some(short_text))).to_equal(None)
        s.expect(@sql.SqlState::parse_optional(Some(long_text))).to_equal(None)
      })
      try ignore(@sql.SqlState(short_text)) catch {
        @sql.SqlStateError::InvalidLength(input=actual, actual_length=4) =>
          @expect.expect(actual).to_equal(short_text)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidLength for 4-char SQLSTATE")
      }
      try ignore(@sql.SqlState(long_text)) catch {
        @sql.SqlStateError::InvalidLength(input=actual, actual_length=6) =>
          @expect.expect(actual).to_equal(long_text)
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected InvalidLength for 6-char SQLSTATE")
      }
    },
    count=80,
    max_size=16,
    seed=20260730UL,
  )
}

///|
test "law: classify_server_error yields UniqueViolation iff Integrity + 23505 + vendor_code=None" {
  @expect.for_all(
    (input : ServerErrorInput) => {
      let kind = all_pg_error_kinds[input.kind_idx]
      let raw_state : String? = match input.state_mode {
        0 => Some("23505")
        1 => Some("25P02")
        2 => Some("40001")
        3 => Some("40P01")
        4 => None
        _ => Some(input.random_state.code)
      }
      let info = @sql.PgServerErrorInfo::from_raw(
        kind~,
        sqlstate=raw_state,
        vendor_code=input.vendor_code,
      )
      let classified = @sql.classify_server_error(info)
      let is_exact_unique = kind == @sql.PgErrorKind::Integrity &&
        raw_state == Some("23505") &&
        input.vendor_code is None
      @expect.expect_all(s => {
        s
        .expect(classified == @sql.PgErrorClass::UniqueViolation)
        .to_equal(is_exact_unique)
        if !is_exact_unique && raw_state == Some("25P02") {
          s.expect(classified).to_equal(@sql.PgErrorClass::AbortedTransaction)
        }
        if !is_exact_unique &&
          (raw_state == Some("40001") || raw_state == Some("40P01")) {
          s.expect(classified).to_equal(@sql.PgErrorClass::TransientConcurrency)
        }
      })
    },
    count=120,
    max_size=16,
    seed=20260731UL,
  )
}

///|
test "law: resolve_unique_violation and find_duplicate_event_id preserve concurrency and idempotency invariants" {
  @expect.for_all(
    (input : DistinctBatchInput) => {
      let stream_id = @eventing.StreamId("account-\{input.prefix}")
      let ids = make_distinct_ids(input.prefix, input.count)
      let actual_v = @eventing.StreamVersion(input.stream_version)
      let other_id = @eventing.EventId("other-\{input.prefix}")
      // Distinct batch has no internal duplicate; appending ids[0] creates one at ids[0].
      let with_dup_arr : Array[@eventing.EventId] = []
      for id in ids {
        with_dup_arr.push(id)
      }
      with_dup_arr.push(ids[0])
      let with_dup = ReadOnlyArray::from_array(with_dup_arr)
      // ExpectedVersion::Any without colliding EventId always retries (never ConcurrencyConflict).
      let any_retry = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::Any,
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(actual_version=Some(actual_v)),
      )
      // ExpectedVersion::Any with colliding EventId always fails with DuplicateEventId.
      let any_dup = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::Any,
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(
          actual_version=Some(actual_v),
          colliding_event_id=Some(ids[0]),
        ),
      )
      // NoStream & Exact with exact committed prefix always return IdempotentRetry.
      let nostream_idem = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::NoStream,
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(
          actual_version=Some(actual_v),
          committed_prefix_event_ids=ids,
          colliding_event_id=Some(ids[0]),
        ),
      )
      let exact_idem = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::Exact(actual_v),
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(
          actual_version=Some(actual_v),
          committed_prefix_event_ids=ids,
          colliding_event_id=Some(ids[0]),
        ),
      )
      // Cross-stream EventId collision on absent stream under NoStream always fails with DuplicateEventId.
      let cross_stream_dup = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::NoStream,
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(
          actual_version=None,
          colliding_event_id=Some(ids[0]),
        ),
      )
      // Non-matching prefix with no colliding ID always returns ConcurrencyConflict.
      let conflict = @sql.resolve_unique_violation(
        stream_id~,
        expected=@eventing.ExpectedVersion::Exact(actual_v),
        incoming_event_ids=ids,
        snapshot=@sql.StreamConflictSnapshot(actual_version=Some(actual_v), committed_prefix_event_ids=[
          other_id,
        ]),
      )
      @expect.expect_all(s => {
        s.expect(@sql.find_duplicate_event_id(ids)).to_equal(None)
        s.expect(@sql.find_duplicate_event_id(with_dup)).to_equal(Some(ids[0]))
        s
        .expect(any_retry)
        .to_equal(@sql.UniqueViolationResolution::RetryAppend)
        s
        .expect(any_dup)
        .to_equal(
          @sql.UniqueViolationResolution::Fail(
            @eventing.EventStoreError::DuplicateEventId(
              stream_id~,
              event_id=ids[0],
            ),
          ),
        )
        s
        .expect(nostream_idem)
        .to_equal(@sql.UniqueViolationResolution::IdempotentRetry)
        s
        .expect(exact_idem)
        .to_equal(@sql.UniqueViolationResolution::IdempotentRetry)
        s
        .expect(cross_stream_dup)
        .to_equal(
          @sql.UniqueViolationResolution::Fail(
            @eventing.EventStoreError::DuplicateEventId(
              stream_id~,
              event_id=ids[0],
            ),
          ),
        )
        s
        .expect(conflict)
        .to_equal(
          @sql.UniqueViolationResolution::Fail(
            @eventing.EventStoreError::ConcurrencyConflict(
              stream_id~,
              expected=@eventing.ExpectedVersion::Exact(actual_v),
              actual=Some(actual_v),
            ),
          ),
        )
      })
    },
    count=80,
    max_size=8,
    seed=20260732UL,
  )
}
