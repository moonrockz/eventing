///|
test "branch and object names accept only portable spellings within their bounds" {
  let part = "0123456789abcdef"
  let hash = part + part + part + part
  let branch = "A" + hash + hash[1:].to_owned()
  let underscore_branch = "_" + hash + hash[1:].to_owned()
  ignore(Branch("z"))
  ignore(Branch(branch))
  ignore(Branch(underscore_branch))
  ignore(Branch("eventing-Journal_1"))
  ignore(Branch("__mission-control__"))
  ignore(Branch("_meta"))
  ignore(Branch("__events__"))
  ignore(Branch("_0"))
  for
    invalid in [
      "",
      "_",
      "__",
      "___",
      "_-",
      "_--_",
      "a..b",
      "-flag",
      "-bad",
      "--bad",
      "main.lock",
      "1",
      "a/b",
      "a ",
      "é",
      branch + "x",
      underscore_branch + "x",
    ] {
    assert_true(
      try {
        ignore(Branch(invalid))
        false
      } catch {
        InvalidBranch(rejected) => rejected == invalid
        _ => false
      },
    )
  }
  ignore(oid(hash))
  ignore(oid(hash[:40].to_owned()))
  for invalid in [hash + "0", hash[:39].to_owned(), hash.to_upper(), "HEAD", ""] {
    assert_true(
      try {
        ignore(oid(invalid))
        false
      } catch {
        InvalidObject(_) => true
        _ => false
      },
    )
  }
}

///|
test "publication retries are bounded" {
  ignore(Attempts(1))
  ignore(Attempts(16))
  assert_true(
    try {
      ignore(Attempts(0))
      false
    } catch {
      _ => true
    },
  )
  assert_true(
    try {
      ignore(Attempts(17))
      false
    } catch {
      _ => true
    },
  )
}

///|
test "an exact readback drops stale conflicts without hiding independent pending decisions" {
  let make_batch = (name : String, stream : String) => {
    @journal.Batch(
      @journal.BatchId(name),
      @eventing.StreamId(stream),
      @journal.Prefix::empty(),
      [@journal.Event(@eventing.EventId(name), b"item")],
    )
  }
  let first = make_batch("left", "a")
  let second = make_batch("right", "b")
  let history = @journal.History::from_committed([
    make_batch("remote1", "a"),
    make_batch("remote2", "b"),
  ])
  let plan = history.plan([first, second])
  assert_eq(plan.conflicts.length(), 2)
  assert_true(remaining_conflicts(plan, [second])[0].proposal == second)
  assert_true(remaining_conflicts(plan, []).is_empty())
}
