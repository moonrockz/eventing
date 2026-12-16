///|
test "re-exported branch, oid, and attempts constructors enforce portable bounds" {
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
  ignore(Oid(hash))
  ignore(Oid(hash[:40].to_owned()))
  for invalid in [hash + "0", hash[:39].to_owned(), hash.to_upper(), "HEAD", ""] {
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
  ignore(Attempts(1))
  ignore(Attempts(16))
  assert_true(
    try {
      ignore(Attempts(0))
      false
    } catch {
      InvalidAttempts(0) => true
      _ => false
    },
  )
  assert_true(
    try {
      ignore(Attempts(17))
      false
    } catch {
      InvalidAttempts(17) => true
      _ => false
    },
  )
}

///|
test "Journal::with_backend constructs a journal backed by InMemoryGitBackend" {
  let remote = InMemoryGitRemote()
  let backend = InMemoryGitBackend::connect(remote)
  let journal = Journal::with_backend(Branch("__mission-control__"), backend)
  assert_eq(journal.as_core().branch().as_string(), "__mission-control__")
}
