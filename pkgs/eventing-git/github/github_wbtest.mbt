///|
test "GitHubOwner, GitHubRepo, GitHubToken, GitHubApiBase, and GitHubConfig enforce boundaries and redact tokens" {
  let owner = GitHubOwner("moonrockz")
  assert_eq(owner.as_string(), "moonrockz")
  ignore(GitHubOwner("a"))
  ignore(GitHubOwner("org-123"))
  for invalid in ["", "-bad", "bad-", "a--b", "bad/owner", "a".repeat(40)] {
    assert_true(
      try {
        ignore(GitHubOwner(invalid))
        false
      } catch {
        InvalidOwner(v) => v == invalid
        _ => false
      },
    )
  }

  let repo = GitHubRepo("eventing.mbt_1-2")
  assert_eq(repo.as_string(), "eventing.mbt_1-2")
  for invalid in ["", ".", "..", "a/b", "bad repo", "a".repeat(101)] {
    assert_true(
      try {
        ignore(GitHubRepo(invalid))
        false
      } catch {
        InvalidRepo(v) => v == invalid
        _ => false
      },
    )
  }

  let secret = "ghp_super_secret_token_12345"
  let token = GitHubToken(secret)
  assert_eq(token.authorization_header(), "Bearer " + secret)
  let token_dbg = @debug.to_string(token)
  assert_true(!token_dbg.contains(secret))
  assert_true(token_dbg.contains("redacted"))
  for invalid in ["", "tok with space", "tok\nnewline", "tok\t"] {
    assert_true(
      try {
        ignore(GitHubToken(invalid))
        false
      } catch {
        InvalidToken => true
        _ => false
      },
    )
  }

  let default_base = GitHubApiBase::default()
  assert_eq(default_base.as_string(), "https://api.github.com")
  ignore(GitHubApiBase("https://ghe.example.com/api/v3"))
  ignore(GitHubApiBase("http://127.0.0.1:8080"))
  ignore(GitHubApiBase("http://localhost:3000/api"))
  for
    invalid in [
      "", "http://api.github.com", "https://api.github.com/", "https://user:pass@api.github.com",
      "https://api.github.com?x=1", "https://api.github.com#frag", "ftp://api.github.com",
      "https://", "http://127.0.0.1.evil.com",
    ] {
    assert_true(
      try {
        ignore(GitHubApiBase(invalid))
        false
      } catch {
        InvalidApiBase(v) => v == invalid
        _ => false
      },
    )
  }

  let config = GitHubConfig(owner~, repo~, token~)
  let cfg_dbg = @debug.to_string(config)
  assert_true(!cfg_dbg.contains(secret))
  assert_eq(
    config.repo_url("/git/refs"),
    "https://api.github.com/repos/moonrockz/eventing.mbt_1-2/git/refs",
  )

  let req = HttpRequest(meth=Get, url=config.repo_url("/git/refs"), headers=[
    ("Authorization", token.authorization_header()),
  ])
  let req_dbg = @debug.to_string(req)
  assert_true(!req_dbg.contains(secret))
  assert_true(req_dbg.contains("redacted"))
}
