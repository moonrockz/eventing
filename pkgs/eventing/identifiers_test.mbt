///|
fn repeat_char(ch : String, count : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<count {
    buf.write_string(ch)
  }
  buf.to_string()
}

///|
test "StreamId accepts valid boundaries and round-trips canonical text" {
  let single = @eventing.StreamId("a")
  assert_eq(single.as_string(), "a")
  assert_eq(Show::to_string(single), "a")
  let typical = @eventing.StreamId("account-42")
  assert_eq(typical.as_string(), "account-42")
  let internal_space = @eventing.StreamId("account 42~")
  assert_eq(internal_space.as_string(), "account 42~")
  let max_ascii = repeat_char("x", 256)
  assert_eq(@eventing.StreamId(max_ascii).as_string(), max_ascii)
  let max_surrogates = repeat_char("😀", 128)
  assert_eq(max_surrogates.length(), 256)
  assert_eq(@eventing.StreamId(max_surrogates).as_string(), max_surrogates)
  assert_true(@eventing.StreamId("a") < @eventing.StreamId("b"))
}

///|
test "StreamId rejects empty, whitespace, control characters, and overlong text" {
  for input in ["", " ", "   ", "\t\n\r "] {
    try ignore(@eventing.StreamId(input)) catch {
      @eventing.StreamIdError::Empty(input=actual) => assert_eq(actual, input)
      err => fail("unexpected error for \{Repr(input)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected Empty error for \{Repr(input)}")
    }
  }
  for input in [" a", "a ", "\ta", "a\n", " a "] {
    try ignore(@eventing.StreamId(input)) catch {
      @eventing.StreamIdError::SurroundingWhitespace(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error for \{Repr(input)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected SurroundingWhitespace error for \{Repr(input)}")
    }
  }
  for input in ["a\u{00}b", "a\u{1F}b", "a\nb", "a\tb", "a\u{7F}b"] {
    try ignore(@eventing.StreamId(input)) catch {
      @eventing.StreamIdError::ControlCharacter(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error for \{Repr(input)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter error for \{Repr(input)}")
    }
  }
  let too_long = repeat_char("x", 257)
  try ignore(@eventing.StreamId(too_long)) catch {
    @eventing.StreamIdError::TooLong(
      input=actual,
      max_length=256,
      actual_length=257,
    ) => assert_eq(actual, too_long)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257-unit StreamId")
  }
  let too_long_surrogates = repeat_char("😀", 128) + "a"
  try ignore(@eventing.StreamId(too_long_surrogates)) catch {
    @eventing.StreamIdError::TooLong(
      input=actual,
      max_length=256,
      actual_length=257,
    ) => assert_eq(actual, too_long_surrogates)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257 UTF-16 code units")
  }
}

///|
test "EventId enforces identifier boundaries" {
  let id = @eventing.EventId("evt-001")
  assert_eq(id.as_string(), "evt-001")
  assert_eq(Show::to_string(id), "evt-001")
  assert_eq(
    @eventing.EventId(repeat_char("e", 256)).as_string(),
    repeat_char("e", 256),
  )
  try ignore(@eventing.EventId("")) catch {
    @eventing.EventIdError::Empty(input="") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Empty error")
  }
  try ignore(@eventing.EventId(" evt-1")) catch {
    @eventing.EventIdError::SurroundingWhitespace(input=" evt-1") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace error")
  }
  try ignore(@eventing.EventId("evt\u{07}1")) catch {
    @eventing.EventIdError::ControlCharacter(input="evt\u{07}1") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ControlCharacter error")
  }
  try ignore(@eventing.EventId(repeat_char("e", 257))) catch {
    @eventing.EventIdError::TooLong(max_length=256, actual_length=257, ..) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error")
  }
}

///|
test "EventType enforces identifier boundaries" {
  let ty = @eventing.EventType("account.deposited.v1")
  assert_eq(ty.as_string(), "account.deposited.v1")
  assert_eq(Show::to_string(ty), "account.deposited.v1")
  assert_eq(
    @eventing.EventType(repeat_char("t", 256)).as_string(),
    repeat_char("t", 256),
  )
  try ignore(@eventing.EventType("   ")) catch {
    @eventing.EventTypeError::Empty(input="   ") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Empty error")
  }
  try ignore(@eventing.EventType("account.opened.v1 ")) catch {
    @eventing.EventTypeError::SurroundingWhitespace(input="account.opened.v1 ") =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace error")
  }
  try ignore(@eventing.EventType("account\u{7F}opened")) catch {
    @eventing.EventTypeError::ControlCharacter(input="account\u{7F}opened") =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ControlCharacter error")
  }
  try ignore(@eventing.EventType(repeat_char("t", 257))) catch {
    @eventing.EventTypeError::TooLong(max_length=256, actual_length=257, ..) =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error")
  }
}

///|
test "ContentType enforces identifier and type/subtype rules" {
  let minimal = @eventing.ContentType("a/b")
  assert_eq(minimal.as_string(), "a/b")
  assert_eq(Show::to_string(minimal), "a/b")
  let bin = @eventing.ContentType("application/octet-stream")
  assert_eq(bin.as_string(), "application/octet-stream")
  let max_ct = "a/" + repeat_char("b", 254)
  assert_eq(max_ct.length(), 256)
  assert_eq(@eventing.ContentType(max_ct).as_string(), max_ct)
  try ignore(@eventing.ContentType("")) catch {
    @eventing.ContentTypeError::Empty(input="") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected Empty error")
  }
  try ignore(@eventing.ContentType(" text/plain")) catch {
    @eventing.ContentTypeError::SurroundingWhitespace(input=" text/plain") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace error")
  }
  try ignore(@eventing.ContentType("text/\u{00}plain")) catch {
    @eventing.ContentTypeError::ControlCharacter(input="text/\u{00}plain") => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ControlCharacter error")
  }
  try ignore(@eventing.ContentType("a/" + repeat_char("b", 255))) catch {
    @eventing.ContentTypeError::TooLong(max_length=256, actual_length=257, ..) =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error")
  }
  for
    bad in [
      "application", "/json", "application/", "/", "a/b/c", "text /plain", "text/ plain",
    ] {
    try ignore(@eventing.ContentType(bad)) catch {
      @eventing.ContentTypeError::InvalidFormat(input=actual) =>
        assert_eq(actual, bad)
      err => fail("unexpected error for \{Repr(bad)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidFormat error for \{Repr(bad)}")
    }
  }
}

///|
test "StreamType enforces identifier boundaries" {
  let single = @eventing.StreamType("a")
  assert_eq(single.as_string(), "a")
  assert_eq(Show::to_string(single), "a")
  let typical = @eventing.StreamType("account")
  assert_eq(typical.as_string(), "account")
  assert_true(single < typical)
  let max_ascii = repeat_char("s", 256)
  assert_eq(@eventing.StreamType(max_ascii).as_string(), max_ascii)
  let max_surrogates = repeat_char("😀", 128)
  assert_eq(@eventing.StreamType(max_surrogates).as_string(), max_surrogates)
  for input in ["", " ", "\t\r\n"] {
    try ignore(@eventing.StreamType(input)) catch {
      @eventing.StreamTypeError::Empty(input=actual) => assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected Empty error for \{Repr(input)}")
    }
  }
  for input in [" account", "account ", "\taccount\n"] {
    try ignore(@eventing.StreamType(input)) catch {
      @eventing.StreamTypeError::SurroundingWhitespace(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected SurroundingWhitespace error for \{Repr(input)}")
    }
  }
  for input in ["acc\u{00}ount", "acc\u{1F}ount", "acc\u{7F}ount"] {
    try ignore(@eventing.StreamType(input)) catch {
      @eventing.StreamTypeError::ControlCharacter(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter error for \{Repr(input)}")
    }
  }
  try ignore(@eventing.StreamType(repeat_char("s", 257))) catch {
    @eventing.StreamTypeError::TooLong(max_length=256, actual_length=257, ..) =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257-unit StreamType")
  }
}

///|
test "CorrelationId enforces identifier boundaries" {
  let single = @eventing.CorrelationId("c")
  assert_eq(single.as_string(), "c")
  assert_eq(Show::to_string(single), "c")
  let typical = @eventing.CorrelationId("corr-12345")
  assert_eq(typical.as_string(), "corr-12345")
  assert_true(single < typical)
  let max_ascii = repeat_char("c", 256)
  assert_eq(@eventing.CorrelationId(max_ascii).as_string(), max_ascii)
  for input in ["", "  ", "\n\t"] {
    try ignore(@eventing.CorrelationId(input)) catch {
      @eventing.CorrelationIdError::Empty(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected Empty error for \{Repr(input)}")
    }
  }
  for input in [" corr", "corr ", " corr "] {
    try ignore(@eventing.CorrelationId(input)) catch {
      @eventing.CorrelationIdError::SurroundingWhitespace(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected SurroundingWhitespace error for \{Repr(input)}")
    }
  }
  for input in ["corr\u{00}1", "corr\n1", "corr\u{7F}1"] {
    try ignore(@eventing.CorrelationId(input)) catch {
      @eventing.CorrelationIdError::ControlCharacter(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter error for \{Repr(input)}")
    }
  }
  try ignore(@eventing.CorrelationId(repeat_char("c", 257))) catch {
    @eventing.CorrelationIdError::TooLong(max_length=256, actual_length=257, ..) =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257-unit CorrelationId")
  }
}

///|
test "CausationId enforces identifier boundaries" {
  let single = @eventing.CausationId("k")
  assert_eq(single.as_string(), "k")
  assert_eq(Show::to_string(single), "k")
  let typical = @eventing.CausationId("cmd-99")
  assert_eq(typical.as_string(), "cmd-99")
  assert_true(@eventing.CausationId("a") < @eventing.CausationId("b"))
  let max_ascii = repeat_char("k", 256)
  assert_eq(@eventing.CausationId(max_ascii).as_string(), max_ascii)
  for input in ["", " ", "\r\n"] {
    try ignore(@eventing.CausationId(input)) catch {
      @eventing.CausationIdError::Empty(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected Empty error for \{Repr(input)}")
    }
  }
  for input in [" cmd", "cmd ", "\tcmd"] {
    try ignore(@eventing.CausationId(input)) catch {
      @eventing.CausationIdError::SurroundingWhitespace(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected SurroundingWhitespace error for \{Repr(input)}")
    }
  }
  for input in ["cmd\u{00}9", "cmd\t9", "cmd\u{7F}9"] {
    try ignore(@eventing.CausationId(input)) catch {
      @eventing.CausationIdError::ControlCharacter(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter error for \{Repr(input)}")
    }
  }
  try ignore(@eventing.CausationId(repeat_char("k", 257))) catch {
    @eventing.CausationIdError::TooLong(max_length=256, actual_length=257, ..) =>
      ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257-unit CausationId")
  }
}

///|
test "ProjectionName enforces identifier boundaries" {
  let single = @eventing.ProjectionName("p")
  assert_eq(single.as_string(), "p")
  assert_eq(Show::to_string(single), "p")
  let typical = @eventing.ProjectionName("account-balances-v1")
  assert_eq(typical.as_string(), "account-balances-v1")
  assert_true(@eventing.ProjectionName("a") < @eventing.ProjectionName("b"))
  let max_ascii = repeat_char("p", 256)
  assert_eq(@eventing.ProjectionName(max_ascii).as_string(), max_ascii)
  for input in ["", "   ", "\t\n"] {
    try ignore(@eventing.ProjectionName(input)) catch {
      @eventing.ProjectionNameError::Empty(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected Empty error for \{Repr(input)}")
    }
  }
  for input in [" proj", "proj ", "proj\n"] {
    try ignore(@eventing.ProjectionName(input)) catch {
      @eventing.ProjectionNameError::SurroundingWhitespace(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected SurroundingWhitespace error for \{Repr(input)}")
    }
  }
  for input in ["proj\u{00}1", "proj\u{1F}1", "proj\u{7F}1"] {
    try ignore(@eventing.ProjectionName(input)) catch {
      @eventing.ProjectionNameError::ControlCharacter(input=actual) =>
        assert_eq(actual, input)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected ControlCharacter error for \{Repr(input)}")
    }
  }
  try ignore(@eventing.ProjectionName(repeat_char("p", 257))) catch {
    @eventing.ProjectionNameError::TooLong(
      max_length=256,
      actual_length=257,
      ..
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected TooLong error for 257-unit ProjectionName")
  }
}
