///|
test "JsonlRootDir accepts valid paths and rejects empty, whitespace, and control chars" {
  let valid = @core.JsonlRootDir("/var/lib/eventing/sessions")
  assert_eq(valid.as_string(), "/var/lib/eventing/sessions")
  assert_eq(Show::to_string(valid), "/var/lib/eventing/sessions")

  let rel = @core.JsonlRootDir("data/my sessions")
  assert_eq(rel.as_string(), "data/my sessions")

  assert_true(
    try {
      ignore(@core.JsonlRootDir(""))
      false
    } catch {
      @core.JsonlConfigError::EmptyRootDir => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.JsonlRootDir(" /tmp/sessions"))
      false
    } catch {
      @core.JsonlConfigError::InvalidRootDirWhitespace(input=" /tmp/sessions") =>
        true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.JsonlRootDir("/tmp/sessions "))
      false
    } catch {
      @core.JsonlConfigError::InvalidRootDirWhitespace(input="/tmp/sessions ") =>
        true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.JsonlRootDir("/tmp/\u{00}bad"))
      false
    } catch {
      @core.JsonlConfigError::InvalidRootDirControlChar(input="/tmp/\u{00}bad") =>
        true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.JsonlRootDir("/tmp/\nbad"))
      false
    } catch {
      @core.JsonlConfigError::InvalidRootDirControlChar(input="/tmp/\nbad") =>
        true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.JsonlRootDir("/tmp/\u{7F}bad"))
      false
    } catch {
      @core.JsonlConfigError::InvalidRootDirControlChar(input="/tmp/\u{7F}bad") =>
        true
      _ => false
    },
  )
}

///|
test "LockTimeout enforces inclusive 0..=3_600_000 ms boundaries" {
  assert_eq(@core.LockTimeout::default().millis(), 5_000)
  assert_eq((Default::default() : @core.LockTimeout).millis(), 5_000)
  assert_eq(@core.LockTimeout(0).millis(), 0)
  assert_eq(@core.LockTimeout(3_600_000).millis(), 3_600_000)

  assert_true(
    try {
      ignore(@core.LockTimeout(-1))
      false
    } catch {
      @core.JsonlConfigError::NegativeLockTimeout(millis=-1) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.LockTimeout(3_600_001))
      false
    } catch {
      @core.JsonlConfigError::LockTimeoutTooLarge(
        millis=3_600_001,
        max_millis=3_600_000,
      ) => true
      _ => false
    },
  )
}

///|
test "StaleLockTtl enforces inclusive 1_000..=3_600_000 ms boundaries" {
  assert_eq(@core.StaleLockTtl::default().millis(), 30_000)
  assert_eq((Default::default() : @core.StaleLockTtl).millis(), 30_000)
  assert_eq(@core.StaleLockTtl(1_000).millis(), 1_000)
  assert_eq(@core.StaleLockTtl(3_600_000).millis(), 3_600_000)

  assert_true(
    try {
      ignore(@core.StaleLockTtl(999))
      false
    } catch {
      @core.JsonlConfigError::StaleLockTtlTooSmall(millis=999, min_millis=1_000) =>
        true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(@core.StaleLockTtl(3_600_001))
      false
    } catch {
      @core.JsonlConfigError::StaleLockTtlTooLarge(
        millis=3_600_001,
        max_millis=3_600_000,
      ) => true
      _ => false
    },
  )
}

///|
test "JsonlLayout string tokens round-trip and reject unknown values" {
  assert_eq(@core.JsonlLayout::SingleLog.as_string(), "single_log")
  assert_eq(@core.JsonlLayout::PerStream.as_string(), "per_stream")
  assert_eq(
    @core.JsonlLayout::parse("single_log"),
    Some(@core.JsonlLayout::SingleLog),
  )
  assert_eq(
    @core.JsonlLayout::parse("per_stream"),
    Some(@core.JsonlLayout::PerStream),
  )
  assert_eq(@core.JsonlLayout::parse("unknown"), None)
}

///|
test "JsonlConfig builders preserve immutability and explicit layout" {
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let root = @core.JsonlRootDir("/tmp/jsonl-store")
  let base = @core.JsonlConfig::directory(
    root,
    clock=clock.clock(),
    layout=@core.JsonlLayout::PerStream,
  )
  assert_eq(base.root_dir(), root)
  assert_eq(base.layout(), @core.JsonlLayout::PerStream)
  assert_eq(base.sync_policy(), @core.SyncPolicy::Data)
  assert_eq(base.recovery_policy(), @core.RecoveryPolicy::RepairTornTail)
  assert_eq(base.lock_timeout().millis(), 5_000)
  assert_eq(base.stale_lock_ttl().millis(), 30_000)

  let updated = base
    .with_sync_policy(@core.SyncPolicy::Full)
    .with_recovery_policy(@core.RecoveryPolicy::Strict)
    .with_lock_timeout(@core.LockTimeout(1_250))
    .with_stale_lock_ttl(@core.StaleLockTtl(12_000))
  assert_eq(updated.sync_policy(), @core.SyncPolicy::Full)
  assert_eq(updated.recovery_policy(), @core.RecoveryPolicy::Strict)
  assert_eq(updated.lock_timeout().millis(), 1_250)
  assert_eq(updated.stale_lock_ttl().millis(), 12_000)
  // Original config remains unchanged.
  assert_eq(base.sync_policy(), @core.SyncPolicy::Data)
  assert_eq(base.recovery_policy(), @core.RecoveryPolicy::RepairTornTail)
  assert_eq(base.lock_timeout().millis(), 5_000)
  assert_eq(base.stale_lock_ttl().millis(), 30_000)
}
