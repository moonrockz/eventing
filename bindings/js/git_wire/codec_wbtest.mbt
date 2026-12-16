///|
test "git_wire codecs round-trip batches, prefixes, receipts, conflicts, outcomes, decisions, and errors" {
  let blobs = @wire.BlobTable::new()
  let batch = @journal.Batch(
    @journal.BatchId("mc-1"),
    @eventing.StreamId("mission/run-1"),
    @journal.Prefix::empty(),
    [
      @journal.Event(@eventing.EventId("e-1"), b"\x00\xffhello"),
      @journal.Event(@eventing.EventId("e-2"), b"world"),
    ],
  )
  let encoded = encode_batch(batch, blobs)
  let round_tripped = decode_batch(encoded, blobs)
  assert_eq(round_tripped, batch)
  assert_eq(
    encode_git_error(InvalidBranch("__")).stringify(),
    "{\"invalidBranch\":{\"value\":\"__\"}}",
  )
  assert_eq(
    encode_git_error(HistoryReplaced).stringify(),
    "{\"historyReplaced\":{}}",
  )
  assert_eq(encode_journal_error(Diverged).stringify(), "{\"diverged\":{}}")
  assert_eq(encode_push(Sent).stringify(), "{\"sent\":{}}")
  assert_eq(encode_push(NoChange).stringify(), "{\"noChange\":{}}")
  assert_eq(encode_push(Unconfirmed).stringify(), "{\"unconfirmed\":{}}")
  assert_eq(encode_block(Incompatible).stringify(), "{\"incompatible\":{}}")
  assert_true(
    decode_replay_decision(@wire.parse_json("{\"acceptReplay\":{}}"))
    is AcceptReplay,
  )
  assert_true(
    decode_replay_decision(@wire.parse_json("{\"rejectReplay\":{}}"))
    is RejectReplay,
  )
  assert_eq(
    decode_branch(Json::string("__mission-control__")).as_string(),
    "__mission-control__",
  )
  assert_eq(decode_attempts(@wire.encode_int32(5)).as_int32(), 5)
  assert_eq(
    encode_browser_store_error(
      UnsupportedSchemaVersion(found=2, max_supported=1),
    ).stringify(),
    "{\"unsupportedSchemaVersion\":{\"found\":2,\"maxSupported\":1}}",
  )
  assert_eq(
    encode_browser_store_error(Unavailable("no idb")).stringify(),
    "{\"unavailable\":{\"reason\":\"no idb\"}}",
  )
  let notif = @browser_core.QueueNotification(
    database=@browser_core.BrowserDbName("db-1"),
    branch=@journal.Branch("__mission-control__"),
    published=None,
    version=3L,
  )
  let notif_json = encode_queue_notification(notif).stringify()
  assert_true(notif_json.contains("\"database\":\"db-1\""))
  assert_true(notif_json.contains("\"version\":\"3\""))
}
