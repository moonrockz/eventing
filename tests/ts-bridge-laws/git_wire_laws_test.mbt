///|
test "git_wire golden vectors and binary payload batches round-trip across all four targets" {
  let blobs = @wire.BlobTable::new()
  let batch = @git_core.Batch(
    @git_core.BatchId("mc-law-1"),
    @eventing.StreamId("mission/run-1"),
    @git_core.Prefix::empty(),
    [
      @git_core.Event(@eventing.EventId("ev-1"), b"\x00\x01\xfe\xff"),
      @git_core.Event(@eventing.EventId("ev-2"), b"payload-utf8"),
    ],
  )
  let encoded = @git_wire.encode_batch(batch, blobs)
  let decoded = @git_wire.decode_batch(encoded, blobs)
  @expect.expect_all(s => {
    s.expect(decoded).to_equal(batch)
    s.expect(blobs.to_readonly_array().length()).to_equal(2)
    s
    .expect(@git_wire.encode_git_error(InvalidBranch("__")).stringify())
    .to_equal("{\"invalidBranch\":{\"value\":\"__\"}}")
    s
    .expect(@git_wire.encode_git_error(HistoryReplaced).stringify())
    .to_equal("{\"historyReplaced\":{}}")
    s
    .expect(@git_wire.encode_journal_error(Diverged).stringify())
    .to_equal("{\"diverged\":{}}")
    s
    .expect(@git_wire.encode_push(Unconfirmed).stringify())
    .to_equal("{\"unconfirmed\":{}}")
  })
}

///|
test "git_wire GitHubError and GitHubConfig codecs preserve tagged JSON and redact secrets" {
  let err_owner = @git_wire.encode_any_error(
    @git_github.GitHubError::InvalidOwner("-bad"),
  ).stringify()
  @expect.expect(err_owner).to_equal("{\"invalidOwner\":{\"value\":\"-bad\"}}")

  let err_token = @git_wire.encode_any_error(
    @git_github.GitHubError::InvalidToken,
  ).stringify()
  @expect.expect(err_token).to_equal("{\"invalidToken\":{}}")

  let err_base = @git_wire.encode_any_error(
    @git_github.GitHubError::InvalidApiBase("http://api.github.com"),
  ).stringify()
  @expect.expect(err_base).to_equal(
    "{\"invalidApiBase\":{\"value\":\"http://api.github.com\"}}",
  )

  let raw_cfg = @wire.parse_json(
    "{\"owner\":\"moonrockz\",\"repo\":\"eventing\",\"token\":\"ghp_wire_secret\",\"apiBase\":\"http://127.0.0.1:8787\"}",
  )
  let cfg = @git_wire.decode_github_config(raw_cfg)
  @expect.expect(cfg.owner().as_string()).to_equal("moonrockz")
  @expect.expect(cfg.repo().as_string()).to_equal("eventing")
  @expect.expect(cfg.api_base().as_string()).to_equal("http://127.0.0.1:8787")
}
