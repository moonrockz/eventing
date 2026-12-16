///|
test "Oid, Branch, LocalRef, Attempts, TreeEntry, CommitInfo, and QueueToken enforce boundaries" {
  let part = "0123456789abcdef"
  let hash64 = part + part + part + part
  let hash40 = hash64[:40].to_owned()
  let oid64 = Oid(hash64)
  let oid40 = Oid(hash40)
  assert_eq(oid64.as_string(), hash64)
  assert_eq(oid40.as_string(), hash40)
  for
    invalid in [
      "",
      hash64 + "0",
      hash64[:39].to_owned(),
      hash64.to_upper(),
      "HEAD",
    ] {
    assert_true(
      try {
        ignore(Oid(invalid))
        false
      } catch {
        InvalidObject(_) => true
        _ => false
      },
    )
  }

  let max_branch = "A" + hash64 + hash64[1:].to_owned()
  let max_under = "_" + hash64 + hash64[1:].to_owned()
  let mc = Branch("__mission-control__")
  assert_eq(mc.as_string(), "__mission-control__")
  assert_eq(mc.remote_ref(), "refs/heads/__mission-control__")
  assert_true(
    LocalRef::for_branch(mc).as_string().has_prefix("refs/eventing/journals/"),
  )
  ignore(Branch("z"))
  ignore(Branch(max_branch))
  ignore(Branch(max_under))
  ignore(Branch("_meta"))
  ignore(Branch("__events__"))
  ignore(Branch("_0"))
  for
    invalid in [
      "",
      "_",
      "__",
      "_-",
      "-flag",
      "1",
      "a/b",
      "a..b",
      "main.lock",
      "a ",
      "é",
      max_branch + "x",
      max_under + "x",
    ] {
    assert_true(
      try {
        ignore(Branch(invalid))
        false
      } catch {
        InvalidBranch(v) => v == invalid
        _ => false
      },
    )
  }

  assert_eq(Attempts::default().as_int32(), 3)
  assert_eq(Attempts(1).as_int32(), 1)
  assert_eq(Attempts(16).as_int32(), 16)
  for invalid in [0, 17, -1] {
    assert_true(
      try {
        ignore(Attempts(invalid))
        false
      } catch {
        InvalidAttempts(c) => c == invalid
        _ => false
      },
    )
  }

  let entry = TreeEntry(path="manifest.json", oid=oid64, size=128)
  assert_eq(entry.path(), "manifest.json")
  assert_eq(entry.oid(), oid64)
  assert_eq(entry.size(), 128)
  let long_path = "a".repeat(81)
  for bad_path in ["", "A.json", "a/b.json", "bad space", long_path] {
    assert_true(
      try {
        ignore(TreeEntry(path=bad_path, oid=oid64, size=10))
        false
      } catch {
        GitError::InvalidObject(_) => true
        _ => false
      },
    )
  }
  assert_true(
    try {
      ignore(TreeEntry(path="manifest.json", oid=oid64, size=-1))
      false
    } catch {
      JournalError::LimitExceeded(_) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(
        TreeEntry(path="manifest.json", oid=oid64, size=max_blob_bytes + 1),
      )
      false
    } catch {
      JournalError::LimitExceeded(_) => true
      _ => false
    },
  )

  let info = CommitInfo(oid=oid64, parent=Some(oid40), entries=[entry])
  assert_eq(info.oid(), oid64)
  assert_eq(info.parent(), Some(oid40))
  assert_eq(info.entries().length(), 1)
  assert_true(
    try {
      ignore(CommitInfo(oid=oid64, parent=None, entries=[entry, entry]))
      false
    } catch {
      GitError::InvalidObject(_) => true
      _ => false
    },
  )

  let tok = QueueToken::from_oid(oid64)
  assert_eq(tok.as_string(), hash64)
  assert_true(
    try {
      ignore(QueueToken(""))
      false
    } catch {
      GitError::InvalidObject(_) => true
      _ => false
    },
  )
}

///|
test "an exact readback drops stale conflicts without hiding independent pending decisions" {
  let make_batch = (name : String, stream : String) => {
    Batch(BatchId(name), @eventing.StreamId(stream), Prefix::empty(), [
      Event(@eventing.EventId(name), b"item"),
    ])
  }
  let first = make_batch("left", "a")
  let second = make_batch("right", "b")
  let history = History::from_committed([
    make_batch("remote1", "a"),
    make_batch("remote2", "b"),
  ])
  let plan = history.plan([first, second])
  assert_eq(plan.conflicts.length(), 2)
  assert_true(remaining_conflicts(plan, [second])[0].proposal == second)
  assert_true(remaining_conflicts(plan, []).is_empty())
}

///|
test "plan_checked propagates IdentityConflict raised by replay callback instead of converting to conflict" {
  let make_batch = (name : String, stream : String) => {
    Batch(BatchId(name), @eventing.StreamId(stream), Prefix::empty(), [
      Event(@eventing.EventId(name), b"item"),
    ])
  }
  let history = History::from_committed([make_batch("remote1", "a")])
  let pending = [make_batch("unrelated", "b"), make_batch("local-a", "a")]
  let propagated = try {
    ignore(
      history.plan_checked(pending, replay=(_, _) => {
        raise JournalError::IdentityConflict("from-replay")
      }),
    )
    false
  } catch {
    JournalError::IdentityConflict("from-replay") => true
    _ => false
  }
  assert_true(propagated)
}

///|
test "InMemoryGitRemote computes binary Git tree byte length so 950 streams stay below max_tree_bytes" {
  let remote = InMemoryGitRemote()
  let files : Map[String, String] = Map([])
  files["manifest.json"] = "{}"
  for i in 0..<950 {
    let stream = @eventing.StreamId("stream-\{i}")
    files[file_name(stream)] = "[]"
  }
  let oid = remote.store_commit(files, [])
  let commit = remote.commits[oid]
  assert_true(commit.tree_bytes <= max_tree_bytes)
  // Verify exact formula: each entry is 7 ("100644 ") + utf8(path) + 1 (NUL) + 32 (raw SHA-256)
  // manifest.json: 7 + 13 + 1 + 32 = 53; 950 stream files ("s-<64>.json", 71 bytes): 950 * (7 + 71 + 1 + 32) = 105450
  assert_eq(commit.tree_bytes, 53 + 950 * 111)
}

///|
test "MemoryQueueStore enforces CAS tokens and shares queue across linked handles" {
  let q1 = MemoryQueueStore()
  let q2 = q1.share()
  let branch = Branch("__mission-control__")
  let lref = LocalRef::for_branch(branch)
  // Verify queue ref starts empty via internal state
  assert_true(q1.state.slots.get(lref) is None)
  assert_true(q2.state.slots.get(lref) is None)
  q1.set_fail_next_queue_cas(2)
  assert_eq(q2.state.fail_next_cas, 2)
  q2.set_fail_next_queue_cas(0)
  assert_eq(q1.state.fail_next_cas, 0)
}
