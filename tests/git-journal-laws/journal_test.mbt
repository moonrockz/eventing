///|
#derive(Debug)
priv struct Payload(Array[Byte])

///|
impl @quickcheck.Arbitrary for Payload with fn arbitrary(size, rng) {
  Payload(
    Array::makei(rng.next_positive_int() % (size + 1), _ => {
      (rng.next_positive_int() % 256).to_byte()
    }),
  )
}

///|
impl @quickcheck.Shrink for Payload with fn shrink(self) {
  let Payload(bytes) = self
  if bytes.is_empty() {
    [].iter()
  } else {
    [Payload([])].iter()
  }
}

///|
fn proposal(
  key : String,
  stream : @eventing.StreamId,
  bytes : Bytes,
) -> @journal.Batch raise {
  @journal.Batch(@journal.BatchId(key), stream, @journal.Prefix::empty(), [
    @journal.Event(@eventing.EventId("event-" + key), bytes),
  ])
}

///|
test "Law: binary proposals round trip and an identical retry cannot move the stream" {
  @expect.for_all(
    (sample : Payload) => {
      let Payload(bytes) = sample
      let stream = @eventing.StreamId("../a/b:events")
      let batch = proposal("write", stream, Bytes::from_array(bytes))
      let encoded = @journal.encode([batch])
      let decoded = @journal.decode(encoded)
      let empty = @journal.History::from_committed([])
      let once = empty.append(batch)
      let again = once.append(decoded[0])
      @expect.expect_all(s => {
        s.expect(decoded).to_equal([batch])
        s.expect(@journal.encode(decoded)).to_equal(encoded)
        s.expect(empty.read(stream).length()).to_equal(0)
        s.expect(again.read(stream)).to_equal(once.read(stream))
        s.expect(again.since(once.cursor()).length()).to_equal(0)
        s.expect(@journal.file_name(stream).length()).to_equal(71)
        s.expect(@journal.file_name(stream).contains("/")).to_be_false()
      })
    },
    count=80,
    max_size=32,
    seed=20261214UL,
  )
}

///|
test "Law: an approved replay preserves proposal bytes and assigns the next placement" {
  @expect.for_all(
    (sample : Payload) => {
      let Payload(bytes) = sample
      let stream = @eventing.StreamId("shared")
      let first = proposal("first", stream, b"x")
      let next = proposal("next", stream, Bytes::from_array(bytes))
      let before = @journal.History::from_committed([first])
      let rejected = before.plan([next])
      let accepted = before.plan([next], replay=(batch, entries) => {
        if batch == next && entries.length() == 1 && entries[0].batch == first {
          AcceptReplay
        } else {
          RejectReplay
        }
      })
      let restored = @journal.History::from_committed(
        @journal.decode(@journal.encode([first, next])),
      )
      @expect.expect_all(s => {
        s.expect(rejected.conflicts.length()).to_equal(1)
        s.expect(rejected.history.tail(stream)).to_equal(before.tail(stream))
        s.expect(accepted.history.read(stream)).to_equal(restored.read(stream))
        s.expect(restored.read(stream)[1].batch).to_equal(next)
        s
        .expect(restored.tail(stream).version)
        .to_equal(Some(@eventing.StreamVersion(2L)))
        s.expect(restored.plan([next]).additions.length()).to_equal(0)
      })
    },
    count=80,
    max_size=32,
    seed=20261215UL,
  )
}

///|
test "Law: same-length replacements invalidate persisted cursors and new streams appear once" {
  @expect.for_all(
    (sample : Payload) => {
      let Payload(bytes) = sample
      let stream = @eventing.StreamId("old")
      let first = proposal("first", stream, Bytes::from_array(bytes))
      bytes.push(b'0')
      let changed = proposal("first", stream, Bytes::from_array(bytes))
      let other = proposal("second", @eventing.StreamId("new"), b"y")
      let history = @journal.History::from_committed([first])
      let cursor = @journal.Cursor::decode(history.cursor().encode())
      let replacement = @journal.History::from_committed([changed])
      let broken = try {
        ignore(replacement.since(cursor))
        false
      } catch {
        Diverged => true
        _ => false
      }
      let altered = try {
        ignore(history.append(changed))
        false
      } catch {
        IdentityConflict(_) => true
        _ => false
      }
      let next = history.append(other)
      @expect.expect_all(s => {
        s.expect(broken).to_be_true()
        s.expect(altered).to_be_true()
        s.expect(next.since(cursor).length()).to_equal(1)
        s.expect(next.since(cursor)[0].batch).to_equal(other)
        s
        .expect(next.cursor().encode())
        .to_equal(
          @journal.History::from_committed([other, first]).cursor().encode(),
        )
      })
    },
    count=80,
    max_size=32,
    seed=20261216UL,
  )
}
