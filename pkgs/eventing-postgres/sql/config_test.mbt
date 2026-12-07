///|
fn repeat_char(ch : Char, count : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<count {
    sb.write_char(ch)
  }
  sb.to_string()
}

///|
test "PgSchemaName accepts valid ASCII identifiers up to 63 bytes" {
  let max_valid = "a" + repeat_char('b', 62)
  assert_eq(max_valid.length(), 63)
  let s1 = @sql.PgSchemaName("a")
  let s2 = @sql.PgSchemaName("_")
  let s3 = @sql.PgSchemaName("banking")
  let s4 = @sql.PgSchemaName("App_Schema_01")
  let s5 = @sql.PgSchemaName(max_valid)
  assert_eq(s1.as_string(), "a")
  assert_eq(s1.quoted(), "\"a\"")
  assert_eq(s2.as_string(), "_")
  assert_eq(s3.as_string(), "banking")
  assert_eq(s3.quoted(), "\"banking\"")
  assert_eq(Show::to_string(s3), "banking")
  assert_eq(s4.as_string(), "App_Schema_01")
  assert_eq(s5.as_string(), max_valid)
  assert_eq(@sql.PgSchemaName::public_schema().as_string(), "public")
  assert_eq(@sql.PgSchemaName::default(), @sql.PgSchemaName::public_schema())
}

///|
test "PgSchemaName rejects empty, over-length, digit-start, and unsafe characters" {
  try ignore(@sql.PgSchemaName("")) catch {
    @sql.PgConfigError::EmptyIdentifier(
      field=@sql.PgIdentifierField::Schema,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyIdentifier")
  }
  let overlong = "a" + repeat_char('b', 63)
  assert_eq(overlong.length(), 64)
  try ignore(@sql.PgSchemaName(overlong)) catch {
    @sql.PgConfigError::IdentifierTooLong(
      field=@sql.PgIdentifierField::Schema,
      input~,
      max_bytes=63,
      actual_bytes=64,
    ) => assert_eq(input, overlong)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected IdentifierTooLong")
  }
  try ignore(@sql.PgSchemaName("0banking")) catch {
    @sql.PgConfigError::InvalidIdentifierStart(
      field=@sql.PgIdentifierField::Schema,
      input="0banking",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected InvalidIdentifierStart")
  }
  let bad_inputs : ReadOnlyArray[(String, Char)] = [
    (" banking", ' '),
    ("banking ", ' '),
    ("a b", ' '),
    ("a;drop", ';'),
    ("a\"b", '"'),
    ("a'b", '\''),
    ("a-b", '-'),
    ("a.b", '.'),
    ("a\u{00}b", '\u{00}'),
    ("a\nb", '\n'),
    ("a\tb", '\t'),
    ("a\u{7F}b", '\u{7F}'),
    ("café", 'é'),
  ]
  for entry in bad_inputs {
    let (raw, bad_ch) = entry
    try ignore(@sql.PgSchemaName(raw)) catch {
      @sql.PgConfigError::InvalidIdentifierCharacter(
        field=@sql.PgIdentifierField::Schema,
        input~,
        ch~,
      ) => {
        assert_eq(input, raw)
        assert_eq(ch, bad_ch)
      }
      err => fail("unexpected error for \{Repr(raw)}: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidIdentifierCharacter for \{Repr(raw)}")
    }
  }
}

///|
test "TablePrefix accepts valid identifiers up to 45 bytes and provides none/default" {
  let max_prefix = "p" + repeat_char('x', 44)
  assert_eq(max_prefix.length(), 45)
  let none = @sql.TablePrefix::none()
  let def = @sql.TablePrefix::default_prefix()
  let custom = @sql.TablePrefix("bank_v1_")
  let max_p = @sql.TablePrefix(max_prefix)
  assert_true(none.is_empty())
  assert_eq(none.as_string(), "")
  assert_false(def.is_empty())
  assert_eq(def.as_string(), "eventing_")
  assert_eq(@sql.TablePrefix::default(), def)
  assert_eq(custom.as_string(), "bank_v1_")
  assert_eq(Show::to_string(custom), "bank_v1_")
  assert_eq(max_p.as_string(), max_prefix)
}

///|
test "TablePrefix smart constructor rejects empty, >45 bytes, digit-start, and unsafe characters" {
  try ignore(@sql.TablePrefix("")) catch {
    @sql.PgConfigError::EmptyIdentifier(
      field=@sql.PgIdentifierField::Prefix,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyIdentifier for TablePrefix(\"\")")
  }
  let over_45 = "p" + repeat_char('x', 45)
  assert_eq(over_45.length(), 46)
  try ignore(@sql.TablePrefix(over_45)) catch {
    @sql.PgConfigError::IdentifierTooLong(
      field=@sql.PgIdentifierField::Prefix,
      input~,
      max_bytes=45,
      actual_bytes=46,
    ) => assert_eq(input, over_45)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected IdentifierTooLong at 46 bytes")
  }
  let over_63 = "p" + repeat_char('x', 63)
  try ignore(@sql.TablePrefix(over_63)) catch {
    @sql.PgConfigError::IdentifierTooLong(
      field=@sql.PgIdentifierField::Prefix,
      input~,
      max_bytes=45,
      actual_bytes=64,
    ) => assert_eq(input, over_63)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected IdentifierTooLong at 64 bytes")
  }
  try ignore(@sql.TablePrefix("9prefix_")) catch {
    @sql.PgConfigError::InvalidIdentifierStart(
      field=@sql.PgIdentifierField::Prefix,
      input="9prefix_",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected InvalidIdentifierStart")
  }
  for raw in ["bad prefix", "bad;prefix", "bad\"prefix", "bad\u{00}prefix"] {
    try ignore(@sql.TablePrefix(raw)) catch {
      @sql.PgConfigError::InvalidIdentifierCharacter(
        field=@sql.PgIdentifierField::Prefix,
        input~,
        ch=_,
      ) => assert_eq(input, raw)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidIdentifierCharacter for \{Repr(raw)}")
    }
  }
}

///|
test "PgChannelName enforces identifier boundaries" {
  let max_valid = "c" + repeat_char('h', 62)
  let ch = @sql.PgChannelName("banking_events")
  let ch_max = @sql.PgChannelName(max_valid)
  assert_eq(ch.as_string(), "banking_events")
  assert_eq(ch.quoted(), "\"banking_events\"")
  assert_eq(Show::to_string(ch), "banking_events")
  assert_eq(ch_max.as_string(), max_valid)
  try ignore(@sql.PgChannelName("")) catch {
    @sql.PgConfigError::EmptyIdentifier(
      field=@sql.PgIdentifierField::Channel,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyIdentifier")
  }
  let over = "c" + repeat_char('h', 63)
  try ignore(@sql.PgChannelName(over)) catch {
    @sql.PgConfigError::IdentifierTooLong(
      field=@sql.PgIdentifierField::Channel,
      input~,
      max_bytes=63,
      actual_bytes=64,
    ) => assert_eq(input, over)
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected IdentifierTooLong")
  }
  try ignore(@sql.PgChannelName("1chan")) catch {
    @sql.PgConfigError::InvalidIdentifierStart(
      field=@sql.PgIdentifierField::Channel,
      input="1chan",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected InvalidIdentifierStart")
  }
  try ignore(@sql.PgChannelName("chan;notify")) catch {
    @sql.PgConfigError::InvalidIdentifierCharacter(
      field=@sql.PgIdentifierField::Channel,
      input="chan;notify",
      ch=';',
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected InvalidIdentifierCharacter")
  }
}

///|
test "DurationMillis enforces strictly positive milliseconds" {
  let one = @sql.DurationMillis(1L)
  let big = @sql.DurationMillis(9_223_372_036_854_775_807L)
  assert_eq(one.millis(), 1L)
  assert_eq(Show::to_string(one), "1ms")
  assert_eq(big.millis(), 9_223_372_036_854_775_807L)
  for bad in [0L, -1L, -9_223_372_036_854_775_808L] {
    try ignore(@sql.DurationMillis(bad)) catch {
      @sql.PgConfigError::NonPositiveDuration(millis~) => assert_eq(millis, bad)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected NonPositiveDuration for \{bad}")
    }
  }
}

///|
test "AdvisoryLockKey derives deterministic FNV-1a keys and avoids concatenation aliasing" {
  let direct = @sql.AdvisoryLockKey(42L)
  let via_fn = @sql.AdvisoryLockKey::from_int64(42L)
  assert_eq(direct, via_fn)
  assert_eq(direct.to_int64(), 42L)
  assert_eq(Show::to_string(direct), "42")
  let banking = @sql.PgSchemaName("banking")
  let audit = @eventing.ProjectionName("AuditSummaryProjection")
  let k1 = @sql.AdvisoryLockKey::for_projection(banking, audit)
  let k2 = @sql.AdvisoryLockKey::for_projection(banking, audit)
  assert_eq(k1, k2)
  // Separator byte prevents ("ab", "c") from aliasing ("a", "bc").
  let left = @sql.AdvisoryLockKey::for_projection(
    @sql.PgSchemaName("ab"),
    @eventing.ProjectionName("c"),
  )
  let right = @sql.AdvisoryLockKey::for_projection(
    @sql.PgSchemaName("a"),
    @eventing.ProjectionName("bc"),
  )
  assert_not_eq(left, right)
  let b1 = @sql.AdvisoryLockKey::for_schema_bootstrap(
    banking,
    @sql.TablePrefix::default_prefix(),
  )
  let b2 = @sql.AdvisoryLockKey::for_schema_bootstrap(
    banking,
    @sql.TablePrefix::none(),
  )
  assert_not_eq(b1, b2)
}

///|
test "PoolConfig validates min, max, and ordering bounds" {
  let def = @sql.PoolConfig::default()
  assert_eq(def.min_connections(), 0)
  assert_eq(def.max_connections(), 16)
  assert_eq(def.acquire_timeout().millis(), 30_000L)
  let exact = @sql.PoolConfig(
    min_connections=1,
    max_connections=1,
    acquire_timeout=@sql.DurationMillis(250L),
  )
  assert_eq(exact.min_connections(), 1)
  assert_eq(exact.max_connections(), 1)
  assert_eq(exact.acquire_timeout().millis(), 250L)
  let zero_min = @sql.PoolConfig(min_connections=0, max_connections=1)
  assert_eq(zero_min.min_connections(), 0)
  assert_eq(zero_min.max_connections(), 1)
  try ignore(@sql.PoolConfig(min_connections=-1, max_connections=4)) catch {
    @sql.PgConfigError::NegativeMinConnections(min_connections=-1) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected NegativeMinConnections")
  }
  for bad_max in [0, -1] {
    try
      ignore(@sql.PoolConfig(min_connections=0, max_connections=bad_max))
    catch {
      @sql.PgConfigError::NonPositiveMaxConnections(max_connections~) =>
        assert_eq(max_connections, bad_max)
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected NonPositiveMaxConnections")
    }
  }
  try ignore(@sql.PoolConfig(min_connections=5, max_connections=4)) catch {
    @sql.PgConfigError::MinExceedsMaxConnections(
      min_connections=5,
      max_connections=4,
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected MinExceedsMaxConnections")
  }
}

///|
test "GapPolicy defaults and immutable builders preserve original value" {
  let def = @sql.GapPolicy::default()
  assert_eq(def.stall_warning_threshold().millis(), 5_000L)
  assert_eq(def.max_gap_span().to_int(), 1024)
  let updated = def
    .with_stall_warning_threshold(@sql.DurationMillis(10_000L))
    .with_max_gap_span(@eventing.BatchSize(256))
  assert_eq(def.stall_warning_threshold().millis(), 5_000L)
  assert_eq(def.max_gap_span().to_int(), 1024)
  assert_eq(updated.stall_warning_threshold().millis(), 10_000L)
  assert_eq(updated.max_gap_span().to_int(), 256)
}

///|
test "PgStoreConfig builders return new immutable values without mutating original" {
  let t0 = @eventing.Timestamp(1_000L)
  let t1 = @eventing.Timestamp(2_000L)
  let base = @sql.PgStoreConfig(clock=@eventing.Clock::fixed(t0))
  assert_eq(base.schema(), @sql.PgSchemaName::public_schema())
  assert_eq(base.table_prefix(), @sql.TablePrefix::default_prefix())
  assert_eq(base.notify_channel(), None)
  assert_eq(base.pool(), @sql.PoolConfig::default())
  assert_eq(base.clock().now(), t0)
  let custom = base
    .with_schema(@sql.PgSchemaName("banking"))
    .with_table_prefix(@sql.TablePrefix::none())
    .with_notify_channel(Some(@sql.PgChannelName("banking_events")))
    .with_pool(@sql.PoolConfig(min_connections=2, max_connections=8))
    .with_clock(@eventing.Clock::fixed(t1))
  // Original remains completely unchanged.
  assert_eq(base.schema().as_string(), "public")
  assert_eq(base.table_prefix().as_string(), "eventing_")
  assert_eq(base.notify_channel(), None)
  assert_eq(base.pool().max_connections(), 16)
  assert_eq(base.clock().now(), t0)
  // Updated reflects every override.
  assert_eq(custom.schema().as_string(), "banking")
  assert_eq(custom.table_prefix().as_string(), "")
  assert_eq(
    custom.notify_channel().map(fn(ch) { ch.as_string() }),
    Some("banking_events"),
  )
  assert_eq(custom.pool().min_connections(), 2)
  assert_eq(custom.pool().max_connections(), 8)
  assert_eq(custom.clock().now(), t1)
}

///|
test "PgConnectionConfig accepts valid settings, boundary ports, immutable builders, and redacts password" {
  let cfg = @sql.PgConnectionConfig(
    host="127.0.0.1",
    user="postgres",
    password="super-secret-value",
    database="eventing_db",
  )
  assert_eq(cfg.host(), "127.0.0.1")
  assert_eq(cfg.port(), 5432)
  assert_eq(cfg.user(), "postgres")
  assert_eq(cfg.password(), "super-secret-value")
  assert_eq(cfg.database(), "eventing_db")
  let rendered = Show::to_string(cfg)
  assert_eq(rendered, "postgres://postgres:***@127.0.0.1:5432/eventing_db")
  assert_false(rendered.contains("super-secret-value"))
  // Boundary ports 1 and 65535 and empty password are valid.
  let min_port = @sql.PgConnectionConfig(
    host="db.internal",
    port=1,
    user="app",
    database="app_db",
  )
  assert_eq(min_port.port(), 1)
  assert_eq(min_port.password(), "")
  let max_port = min_port
    .with_host("pg.local")
    .with_port(65535)
    .with_user("writer")
    .with_password("pw")
    .with_database("prod")
  // Original remains unchanged.
  assert_eq(min_port.host(), "db.internal")
  assert_eq(min_port.port(), 1)
  assert_eq(min_port.user(), "app")
  assert_eq(min_port.password(), "")
  assert_eq(min_port.database(), "app_db")
  // Updated copy reflects every change.
  assert_eq(max_port.host(), "pg.local")
  assert_eq(max_port.port(), 65535)
  assert_eq(max_port.user(), "writer")
  assert_eq(max_port.password(), "pw")
  assert_eq(max_port.database(), "prod")
}

///|
test "PgConnectionConfig rejects empty, whitespace-padded, control-char fields, and out-of-range ports" {
  try
    ignore(@sql.PgConnectionConfig(host="", user="postgres", database="app"))
  catch {
    @sql.PgConnectionConfigError::EmptyField(
      field=@sql.PgConnectionField::Host,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyField for host")
  }
  try
    ignore(@sql.PgConnectionConfig(host="localhost", user="", database="app"))
  catch {
    @sql.PgConnectionConfigError::EmptyField(
      field=@sql.PgConnectionField::User,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyField for user")
  }
  try
    ignore(
      @sql.PgConnectionConfig(host="localhost", user="postgres", database=""),
    )
  catch {
    @sql.PgConnectionConfigError::EmptyField(
      field=@sql.PgConnectionField::Database,
      input="",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EmptyField for database")
  }
  try
    ignore(
      @sql.PgConnectionConfig(
        host=" localhost",
        user="postgres",
        database="app",
      ),
    )
  catch {
    @sql.PgConnectionConfigError::SurroundingWhitespace(
      field=@sql.PgConnectionField::Host,
      input=" localhost",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace for host")
  }
  try
    ignore(
      @sql.PgConnectionConfig(
        host="localhost",
        user="postgres ",
        database="app",
      ),
    )
  catch {
    @sql.PgConnectionConfigError::SurroundingWhitespace(
      field=@sql.PgConnectionField::User,
      input="postgres ",
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected SurroundingWhitespace for user")
  }
  try
    ignore(
      @sql.PgConnectionConfig(
        host="localhost",
        user="postgres",
        database="app\n",
      ),
    )
  catch {
    @sql.PgConnectionConfigError::ControlCharacter(
      field=@sql.PgConnectionField::Database,
      input="app\n",
      ch='\n',
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ControlCharacter for database")
  }
  try
    ignore(
      @sql.PgConnectionConfig(
        host="local\u{00}host",
        user="postgres",
        database="app",
      ),
    )
  catch {
    @sql.PgConnectionConfigError::ControlCharacter(
      field=@sql.PgConnectionField::Host,
      input="local\u{00}host",
      ch='\u{00}',
    ) => ()
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ControlCharacter for NUL in host")
  }
  for bad_port in [-1, 0, 65536, 100_000] {
    try
      ignore(
        @sql.PgConnectionConfig(
          host="localhost",
          port=bad_port,
          user="postgres",
          database="app",
        ),
      )
    catch {
      @sql.PgConnectionConfigError::InvalidPort(port~) =>
        assert_eq(port, bad_port)
      err => fail("unexpected error for port \{bad_port}: \{Repr(err)}")
    } noraise {
      _ => fail("expected InvalidPort for \{bad_port}")
    }
  }
}
