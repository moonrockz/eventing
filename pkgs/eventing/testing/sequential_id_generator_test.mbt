///|
test "SequentialIdGenerator generates deterministic sequential EventIds with custom and default prefixes" {
  let default_gen = @testing.SequentialIdGenerator::default()
  assert_eq(default_gen.prefix(), "evt")
  assert_eq(default_gen.generated_count(), 0L)
  let id_gen = default_gen.id_generator()
  assert_eq(default_gen.next(), @eventing.EventId("evt-1"))
  assert_eq(id_gen.next(), @eventing.EventId("evt-2"))
  assert_eq(default_gen.next(), @eventing.EventId("evt-3"))
  assert_eq(default_gen.generated_count(), 3L)

  let custom = @testing.SequentialIdGenerator(prefix="account")
  assert_eq(custom.prefix(), "account")
  let custom_gen = custom.id_generator()
  assert_eq(custom_gen.next(), @eventing.EventId("account-1"))
  assert_eq(custom_gen.next(), @eventing.EventId("account-2"))
  assert_eq(custom.generated_count(), 2L)
}

///|
test "SequentialIdGenerator enforces prefix boundary rules" {
  // Valid boundary: exactly 236 characters succeeds and produces a valid EventId.
  let max_valid = String::make(236, 'a')
  let max_gen = @testing.SequentialIdGenerator(prefix=max_valid)
  assert_eq(max_gen.prefix(), max_valid)
  assert_eq(max_gen.next().as_string(), "\{max_valid}-1")

  // Valid single-character and interior-space prefixes.
  let single = @testing.SequentialIdGenerator(prefix="x")
  assert_eq(single.next(), @eventing.EventId("x-1"))
  let interior = @testing.SequentialIdGenerator(prefix="bank evt")
  assert_eq(interior.next(), @eventing.EventId("bank evt-1"))

  // Invalid: empty and whitespace-only.
  try ignore(@testing.SequentialIdGenerator(prefix="")) catch {
    @testing.SequentialIdGeneratorError::EmptyPrefix(input="") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyPrefix for empty string")
  }
  try ignore(@testing.SequentialIdGenerator(prefix="   \t")) catch {
    @testing.SequentialIdGeneratorError::EmptyPrefix(input="   \t") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyPrefix for whitespace-only string")
  }

  // Invalid: leading or trailing whitespace.
  try ignore(@testing.SequentialIdGenerator(prefix=" evt")) catch {
    @testing.SequentialIdGeneratorError::SurroundingWhitespace(input=" evt") =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace for leading space")
  }
  try ignore(@testing.SequentialIdGenerator(prefix="evt ")) catch {
    @testing.SequentialIdGeneratorError::SurroundingWhitespace(input="evt ") =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace for trailing space")
  }

  // Invalid: ASCII control characters (0x00, 0x0A, 0x1F, 0x7F).
  for bad in ["ev\u{00}t", "ev\nt", "ev\u{1F}t", "ev\u{7F}t"] {
    try ignore(@testing.SequentialIdGenerator(prefix=bad)) catch {
      @testing.SequentialIdGeneratorError::ControlCharacter(input~) =>
        assert_eq(input, bad)
      err => fail("unexpected error for \{Repr(bad)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter for \{Repr(bad)}")
    }
  }

  // Invalid boundary: 237 characters exceeds max length of 236.
  let too_long = String::make(237, 'a')
  try ignore(@testing.SequentialIdGenerator(prefix=too_long)) catch {
    @testing.SequentialIdGeneratorError::PrefixTooLong(
      input~,
      max_length=236,
      actual_length=237,
    ) => assert_eq(input, too_long)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected PrefixTooLong for 237-char prefix")
  }
}
