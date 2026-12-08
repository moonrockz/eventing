///|
fn make_proposed(id : String, amount : Int32) -> @eventing.ProposedEvent raise {
  @eventing.ProposedEvent(
    event_id=@eventing.EventId(id),
    event_type=@eventing.EventType("session.step.v1"),
    payload=@eventing.Payload::Json({ "amount": amount.to_double() }),
  )
}

///|
test "JsonlStore manifest.json guards LayoutMismatch and UnsupportedFormatVersion" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let root = @core.JsonlRootDir("/store/sessions")
    let store = @core.JsonlStore::open(
      fs,
      @core.JsonlConfig::directory(
        root,
        clock=clock.clock(),
        layout=@core.JsonlLayout::PerStream,
      ),
    )
    store.close()
    assert_true(store.is_closed())

    // Opening with SingleLog against a PerStream directory raises LayoutMismatch.
    let mut saw_layout_mismatch = false
    try
      ignore(
        @core.JsonlStore::open(
          fs,
          @core.JsonlConfig::directory(
            root,
            clock=clock.clock(),
            layout=@core.JsonlLayout::SingleLog,
          ),
        ),
      )
    catch {
      @core.JsonlOpenError::LayoutMismatch(
        expected=@core.JsonlLayout::SingleLog,
        found=@core.JsonlLayout::PerStream,
      ) => saw_layout_mismatch = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected LayoutMismatch")
    }
    assert_true(saw_layout_mismatch)

    // Higher format_version raises UnsupportedFormatVersion without modifying manifest.
    fs.inject_raw_file(
      "/store/sessions/manifest.json",
      @utf8.encode("{\"format_version\":9,\"layout\":\"per_stream\"}"),
    )
    let mut saw_unsupported = false
    try
      ignore(
        @core.JsonlStore::open(
          fs,
          @core.JsonlConfig::directory(
            root,
            clock=clock.clock(),
            layout=@core.JsonlLayout::PerStream,
          ),
        ),
      )
    catch {
      @core.JsonlOpenError::UnsupportedFormatVersion(found=9, max_supported=1) =>
        saw_unsupported = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected UnsupportedFormatVersion")
    }
    assert_true(saw_unsupported)
  })
}

///|
test "PerStream isolates canonical stream files with no global index file and supports lazy reads" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let root = @core.JsonlRootDir("/store/per-stream")
    let store = @core.JsonlStore::open(
      fs,
      @core.JsonlConfig::directory(
        root,
        clock=clock.clock(),
        layout=@core.JsonlLayout::PerStream,
      ),
    )
    let es = store.event_store()
    let s1 = @eventing.StreamId("session/Agent:1")
    let s2 = @eventing.StreamId("session/Agent:2")
    let st = @eventing.StreamType("agent_session")

    ignore(
      es.append(
        s1,
        NoStream,
        [make_proposed("e1", 10), make_proposed("e2", 20)],
        stream_type=Some(st),
      ),
    )
    ignore(
      es.append(s2, NoStream, [make_proposed("e3", 30)], stream_type=Some(st)),
    )
    ignore(
      es.append(
        s1,
        Exact(@eventing.StreamVersion(2L)),
        [make_proposed("e4", 40)],
        stream_type=None,
      ),
    )

    // Verify exact file paths: manifest.json + 2 per-stream files, NO events.jsonl or global.idx.jsonl.
    let paths = fs.all_file_paths()
    assert_eq(paths.length(), 3)
    assert_true(paths.contains("/store/per-stream/manifest.json"))
    let stem1 = @core.SafeFileStem::for_stream(s1).as_string()
    let stem2 = @core.SafeFileStem::for_stream(s2).as_string()
    assert_true(paths.contains("/store/per-stream/streams/\{stem1}.jsonl"))
    assert_true(paths.contains("/store/per-stream/streams/\{stem2}.jsonl"))

    // Lazy read_stream(batch_size=1) should read only 1 record range from disk.
    let reads_before = fs.read_range_calls()
    let page = es.read_stream(
      s1,
      options=@eventing.ReadStreamOptions(batch_size=@eventing.BatchSize(1)),
    )
    let reads_after = fs.read_range_calls()
    assert_eq(page.length(), 1)
    assert_eq(page[0].event_id(), @eventing.EventId("e1"))
    assert_eq(reads_after - reads_before, 1)

    // Reopen fresh handle: cold scan reconstructs global_position order across both streams.
    store.close()
    let reopened = @core.JsonlStore::open(
      fs,
      @core.JsonlConfig::directory(
        root,
        clock=clock.clock(),
        layout=@core.JsonlLayout::PerStream,
      ),
    )
    let all = reopened
      .event_store()
      .read_all(options=@eventing.ReadAllOptions())
    assert_eq(all.map(e => e.event_id().as_string()), ["e1", "e2", "e3", "e4"])
    reopened.close()
  })
}

///|
test "Multi-handle incremental tail sync detects external appends and enforces OCC" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let cfg = @core.JsonlConfig::directory(
      @core.JsonlRootDir("/store/shared"),
      clock=clock.clock(),
      layout=@core.JsonlLayout::SingleLog,
    )
    let handle_a = @core.JsonlStore::open(fs, cfg)
    let handle_b = @core.JsonlStore::open(fs, cfg)
    let sid = @eventing.StreamId("ledger-1")

    ignore(
      handle_a
      .event_store()
      .append(sid, NoStream, [make_proposed("a-1", 1)], stream_type=None),
    )
    // Handle B sees a-1 immediately via incremental tail sync.
    assert_eq(
      handle_b.event_store().stream_version(sid),
      Some(@eventing.StreamVersion(1L)),
    )
    ignore(
      handle_b
      .event_store()
      .append(
        sid,
        Exact(@eventing.StreamVersion(1L)),
        [make_proposed("b-2", 2)],
        stream_type=None,
      ),
    )
    // Handle A detects handle B's append and rejects stale Exact(1) with ConcurrencyConflict.
    let mut saw_conflict = false
    try
      ignore(
        handle_a
        .event_store()
        .append(
          sid,
          Exact(@eventing.StreamVersion(1L)),
          [make_proposed("a-stale", 3)],
          stream_type=None,
        ),
      )
    catch {
      @eventing.EventStoreError::ConcurrencyConflict(actual=Some(v), ..) => {
        assert_eq(v, @eventing.StreamVersion(2L))
        saw_conflict = true
      }
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected ConcurrencyConflict")
    }
    assert_true(saw_conflict)
    handle_a.close()
    handle_b.close()
  })
}

///|
test "RecoveryPolicy::RepairTornTail repairs torn EOF tail while Strict and MidFileCorruption fail" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let root = @core.JsonlRootDir("/store/recover")
    let cfg_repair = @core.JsonlConfig::directory(
      root,
      clock=clock.clock(),
      layout=@core.JsonlLayout::SingleLog,
    )
    let store = @core.JsonlStore::open(fs, cfg_repair)
    let sid = @eventing.StreamId("s1")
    ignore(
      store
      .event_store()
      .append(sid, NoStream, [make_proposed("r-1", 10)], stream_type=None),
    )
    store.close()

    // Inject torn trailing JSON bytes.
    let log_path = "/store/recover/events.jsonl"
    let clean_len = fs.raw_file(log_path).unwrap().length()
    fs.inject_raw_append(log_path, b"{\"v\":1,\"torn")

    // Strict fails without touching disk.
    let mut saw_strict_err = false
    try
      ignore(
        @core.JsonlStore::open(
          fs,
          cfg_repair.with_recovery_policy(@core.RecoveryPolicy::Strict),
        ),
      )
    catch {
      @core.JsonlOpenError::CorruptLog(..) => saw_strict_err = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected Strict open failure")
    }
    assert_true(saw_strict_err)
    assert_eq(fs.repair_calls(), 0)
    assert_true(fs.raw_file(log_path).unwrap().length() > clean_len)

    // RepairTornTail rewrites valid prefix cleanly and allows subsequent appends.
    let repaired = @core.JsonlStore::open(fs, cfg_repair)
    assert_eq(fs.repair_calls(), 1)
    assert_eq(fs.raw_file(log_path).unwrap().length(), clean_len)
    let res = repaired
      .event_store()
      .append(
        sid,
        Exact(@eventing.StreamVersion(1L)),
        [make_proposed("r-2", 20)],
        stream_type=None,
      )
    assert_eq(res.next_expected_version(), Some(@eventing.StreamVersion(2L)))
    repaired.close()

    // Mid-file corruption always fails even under RepairTornTail.
    let existing_bytes = fs.raw_file(log_path).unwrap()
    let corrupt_mid = Bytes::from_array(
      b"{bad-mid-line}\n".to_array() + existing_bytes.to_array(),
    )
    fs.inject_raw_file(log_path, corrupt_mid)
    let mut saw_mid_err = false
    try ignore(@core.JsonlStore::open(fs, cfg_repair)) catch {
      @core.JsonlOpenError::CorruptLog(..) => saw_mid_err = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected mid-file corruption error")
    }
    assert_true(saw_mid_err)
    // File was not modified on mid-file corruption.
    assert_eq(fs.repair_calls(), 1)
  })
}

///|
test "FsPath, ByteOffset, and ByteLength enforce boundaries and InMemoryFileSystem handles Int32::MAX_VALUE read length" {
  @testing.run_async_now(() => {
    // FsPath boundaries
    assert_eq(@core.FsPath("/a/b").as_string(), "/a/b")
    assert_true(
      try {
        ignore(@core.FsPath(""))
        false
      } catch {
        @core.JsonlFsError::InvalidPath(..) => true
        _ => false
      },
    )
    assert_true(
      try {
        ignore(@core.FsPath(" /a"))
        false
      } catch {
        @core.JsonlFsError::InvalidPath(..) => true
        _ => false
      },
    )
    assert_true(
      try {
        ignore(@core.FsPath("/a\u{00}b"))
        false
      } catch {
        @core.JsonlFsError::InvalidPath(..) => true
        _ => false
      },
    )
    assert_true(
      try {
        ignore(@core.FsPath("/a").join("b/c"))
        false
      } catch {
        @core.JsonlFsError::InvalidPath(..) => true
        _ => false
      },
    )

    // ByteOffset and ByteLength boundaries
    assert_eq(@core.ByteOffset(0L).as_int64(), 0L)
    assert_true(
      try {
        ignore(@core.ByteOffset(-1L))
        false
      } catch {
        @core.JsonlFsError::InvalidOffset(value=-1L) => true
        _ => false
      },
    )
    assert_eq(@core.ByteLength(0).as_int32(), 0)
    assert_true(
      try {
        ignore(@core.ByteLength(-1))
        false
      } catch {
        @core.JsonlFsError::InvalidLength(value=-1) => true
        _ => false
      },
    )

    // InMemoryFileSystem::read_range must not overflow Int32 on offset + @int.MAX_VALUE
    let fs = @core.InMemoryFileSystem()
    let p = @core.FsPath("/overflow/test.bin")
    fs.inject_raw_file("/overflow/test.bin", b"0123456789abcdef")
    let sliced = @core.JsonlFileSystem::read_range(
      fs,
      p,
      offset=@core.ByteOffset(10L),
      length=Some(@core.ByteLength(2_147_483_647)),
    )
    assert_eq(sliced, b"abcdef")
  })
}

///|
test "PerStream read_all preserves GlobalPosition sort order when Shared sync upgrades to Exclusive repair" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let cfg = @core.JsonlConfig::directory(
      @core.JsonlRootDir("/store/per-repair-sort"),
      clock=clock.clock(),
      layout=@core.JsonlLayout::PerStream,
    )
    let reader = @core.JsonlStore::open(fs, cfg)
    let writer = @core.JsonlStore::open(fs, cfg)

    // Stream names chosen so lexicographical file order differs from commit order, plus a 3rd torn file.
    let s_a = @eventing.StreamId("aaa-stream")
    let s_b = @eventing.StreamId("bbb-stream")
    let s_c = @eventing.StreamId("zzz-torn")

    // Writer commits b first (gp=1), then a (gp=2), then c (gp=3).
    ignore(
      writer.event_store().append(s_b, NoStream, [make_proposed("ev-b1", 1)]),
    )
    ignore(
      writer.event_store().append(s_a, NoStream, [make_proposed("ev-a2", 2)]),
    )
    ignore(
      writer.event_store().append(s_c, NoStream, [make_proposed("ev-c3", 3)]),
    )
    writer.close()

    // Inject torn trailing bytes onto zzz-torn so reader's Shared sync hits NeedsExclusiveRepair
    // AFTER scanning aaa-stream (gp=2) and bbb-stream (gp=1).
    let stem_c = @core.SafeFileStem::for_stream(s_c).as_string()
    fs.inject_raw_append(
      "/store/per-repair-sort/streams/\{stem_c}.jsonl",
      b"{\"v\":1,\"torn",
    )

    let all = reader.event_store().read_all()
    assert_eq(all.map(e => e.event_id().as_string()), [
      "ev-b1", "ev-a2", "ev-c3",
    ])
    assert_eq(all.map(e => e.global_position().to_int64()), [1L, 2L, 3L])
    reader.close()
  })
}

///|
test "Closed store rejects append with duplicate intra-batch EventIds as StorageError" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let store = @core.JsonlStore::open(
      fs,
      @core.JsonlConfig::directory(
        @core.JsonlRootDir("/store/closed-dup"),
        clock=clock.clock(),
        layout=@core.JsonlLayout::SingleLog,
      ),
    )
    let es = store.event_store()
    store.close()
    let dup = make_proposed("dup-id", 1)
    let mut saw_storage_err = false
    try
      ignore(es.append(@eventing.StreamId("s1"), NoStream, [dup, dup]))
    catch {
      @eventing.EventStoreError::StorageError(..) => saw_storage_err = true
      other => fail("expected StorageError, got \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected StorageError on closed store")
    }
    assert_true(saw_storage_err)
  })
}

///|
test "LockTimeout and closed store lifecycle raise EventStoreError::StorageError" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let store = @core.JsonlStore::open(
      fs,
      @core.JsonlConfig::directory(
        @core.JsonlRootDir("/store/lifecycle"),
        clock=clock.clock(),
        layout=@core.JsonlLayout::SingleLog,
      ),
    )
    let es = store.event_store()
    let cs = store.checkpoint_store()
    let ss = store.snapshot_store()
    let sid = @eventing.StreamId("s-life")

    // Simulated lock timeout raises StorageError.
    fs.set_force_lock_timeout(true)
    let mut saw_timeout = false
    try ignore(es.stream_version(sid)) catch {
      @eventing.EventStoreError::StorageError(..) => saw_timeout = true
      other => fail("unexpected error: \{@debug.to_string(other)}")
    } noraise {
      _ => fail("expected StorageError on lock timeout")
    }
    assert_true(saw_timeout)
    fs.set_force_lock_timeout(false)

    // Close is idempotent and blocks subsequent operations on all 3 stores.
    store.close()
    store.close()
    assert_true(store.is_closed())

    let mut blocked_count = 0
    try ignore(es.stream_version(sid)) catch {
      @eventing.EventStoreError::StorageError(..) => blocked_count += 1
      _ => ()
    } noraise {
      _ => ()
    }
    try ignore(cs.load(@eventing.ProjectionName("p1"))) catch {
      @eventing.EventStoreError::StorageError(..) => blocked_count += 1
      _ => ()
    } noraise {
      _ => ()
    }
    try ignore(ss.load(sid)) catch {
      @eventing.EventStoreError::StorageError(..) => blocked_count += 1
      _ => ()
    } noraise {
      _ => ()
    }
    assert_eq(blocked_count, 3)
  })
}
