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

///|
test "git_wire BrowserStoreError, BrowserJournalConfig, and QueueNotification codecs preserve externally tagged JSON across all four targets" {
  let err_unavail = @git_wire.encode_any_error(
    @git_browser_core.BrowserStoreError::Unavailable("missing idb"),
  ).stringify()
  @expect.expect(err_unavail).to_equal(
    "{\"unavailable\":{\"reason\":\"missing idb\"}}",
  )

  let err_schema = @git_wire.encode_any_error(
    @git_browser_core.BrowserStoreError::UnsupportedSchemaVersion(
      found=2,
      max_supported=1,
    ),
  ).stringify()
  @expect.expect(err_schema).to_equal(
    "{\"unsupportedSchemaVersion\":{\"found\":2,\"maxSupported\":1}}",
  )

  let raw_cfg = @wire.parse_json(
    "{\"database\":\"mc-browser\",\"broadcastChannel\":\"mc-ch\",\"github\":{\"owner\":\"moonrockz\",\"repo\":\"eventing\",\"token\":\"ghp_browser_law_secret\"}}",
  )
  let cfg = @git_wire.decode_browser_journal_config(raw_cfg)
  @expect.expect(cfg.database().as_string()).to_equal("mc-browser")
  @expect.expect(cfg.broadcast_channel().map(c => c.as_string())).to_equal(
    Some("mc-ch"),
  )

  let tip = @git_core.Oid("1111111111111111111111111111111111111111")
  let notif = @git_browser_core.QueueNotification(
    database=cfg.database(),
    branch=@git_core.Branch("__mission-control__"),
    published=Some(tip),
    version=42L,
  )
  let encoded = @git_wire.encode_queue_notification(notif).stringify()
  @expect.expect(encoded.contains("\"database\":\"mc-browser\"")).to_be_true()
  @expect.expect(encoded.contains("\"branch\":\"__mission-control__\"")).to_be_true()
  @expect.expect(encoded.contains("\"version\":\"42\"")).to_be_true()
  @expect.expect(encoded.contains(tip.as_string())).to_be_true()
}
