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
