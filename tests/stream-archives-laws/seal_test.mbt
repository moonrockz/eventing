///|
/// Generate nonempty histories and arbitrary binary report payloads.
#derive(Debug)
priv struct Sample {
  events : Array[Bytes]
  summary : Bytes
}

///|
impl @quickcheck.Arbitrary for Sample with fn arbitrary(size, rng) {
  let bytes = () => {
    Bytes::from_array(
      Array::makei(rng.next_positive_int() % (size + 1), _ => {
        (rng.next_positive_int() % 256).to_byte()
      }),
    )
  }
  {
    events: Array::makei(1 + rng.next_positive_int() % 12, _ => bytes()),
    summary: bytes(),
  }
}

///|
impl @quickcheck.Shrink for Sample with fn shrink(self) {
  let smaller : Array[Sample] = []
  if self.events.length() > 1 {
    smaller.push({ ..self, events: [self.events[0]], })
  }
  if self.summary.length() > 0 {
    smaller.push({ ..self, summary: b"", })
  }
  smaller.iter()
}

///|
fn Sample::entries(
  self : Sample,
  stream : @eventing.StreamId,
) -> Array[@archives.Entry] raise {
  let entries = []
  for i, canonical in self.events {
    let entry : @archives.Entry = {
      stream,
      version: @eventing.StreamVersion(i.to_int64() + 1L),
      id: @eventing.EventId("e-\{i}"),
      canonical,
    }
    entries.push(entry)
  }
  entries
}

///|
test "sealing retries, stored records and restored prefixes preserve the same identity" {
  @expect.for_all(
    (sample : Sample) => {
      let source = @archives.Source(identity="test", locator="archive/retained")
      let stream = @eventing.StreamId("order")
      let schema = @eventing.SchemaVersion::first()
      let summary = sample.summary
      let entries = ReadOnlyArray::from_array(sample.entries(stream))
      let recorded = @archives.seal(
        source~,
        stream~,
        entries~,
        schema~,
        summary~,
      )
      let retry = @archives.seal(source~, stream~, entries~, schema~, summary~)
      let decoded = @archives.decode(recorded.encode())
      @expect.expect_all(s => {
        s.expect(retry).to_equal(recorded)
        s.expect(decoded.identity()).to_equal(recorded.identity())
        s.expect(decoded.summary(schema)).to_equal(summary)
        s.expect(decoded.restore(Some(entries)).detail()).to_equal(entries)
        s.expect(decoded.count()).to_equal(entries.length().to_int64())
        s
        .expect(decoded.through())
        .to_equal(entries[entries.length() - 1].version)
      })
    },
    count=64,
    max_size=128,
    seed=20261214UL,
  )
}

///|
test "changing any report, source, stream, placement identity or payload changes the seal" {
  @expect.for_all(
    (sample : Sample) => {
      let source = @archives.Source(identity="test", locator="pinned-v1")
      let stream = @eventing.StreamId("order")
      let schema = @eventing.SchemaVersion::first()
      let summary = sample.summary
      let copied = sample.entries(stream)
      let entries = ReadOnlyArray::from_array(copied)
      let original = @archives.seal(
        source~,
        stream~,
        entries~,
        schema~,
        summary~,
      )
      let changed_summary = if summary == b"other" { b"" } else { b"other" }
      let other = @eventing.StreamId("invoice")
      let changed = [
        @archives.seal(
          source~,
          stream~,
          entries~,
          schema~,
          summary=changed_summary,
        ),
        @archives.seal(
          source~,
          stream~,
          entries~,
          schema=schema.next(),
          summary~,
        ),
        @archives.seal(
          source=@archives.Source(identity="new", locator="pinned-v1"),
          stream~,
          entries~,
          schema~,
          summary~,
        ),
        @archives.seal(
          source=@archives.Source(identity="test", locator="pinned-v2"),
          stream~,
          entries~,
          schema~,
          summary~,
        ),
        @archives.seal(
          source~,
          stream=other,
          entries=ReadOnlyArray::from_array(sample.entries(other)),
          schema~,
          summary~,
        ),
      ]
      let first = copied[0]
      let bytes = if first.canonical == b"new" { b"" } else { b"new" }
      for
        replacement in [
          { ..first, canonical: bytes, },
          { ..first, id: @eventing.EventId("replacement"), },
        ] {
        copied[0] = replacement
        let modified = ReadOnlyArray::from_array(copied)
        changed.push(
          @archives.seal(source~, stream~, entries=modified, schema~, summary~),
        )
        let restored = Ok(original.restore(Some(modified))) catch {
          err => Err(err)
        }
        @expect.expect(restored is Err(PrefixMismatch)).to_be_true()
      }
      @expect.expect_all(s => {
        for candidate in changed {
          s.expect(candidate.identity()).to_not_equal(original.identity())
        }
        s.expect(original.restore(Some(entries)).detail()[0]).to_equal(first)
      })
    },
    count=48,
    max_size=96,
    seed=20261215UL,
  )
}

///|
test "an invalid schema cannot be loaded and an unknown positive schema cannot evict" {
  let stream = @eventing.StreamId("A")
  let source = @archives.Source(identity="test", locator="v1")
  let schema = @eventing.SchemaVersion::first()
  let entries : ReadOnlyArray[@archives.Entry] = [
    {
      stream,
      version: @eventing.StreamVersion::first(),
      id: @eventing.EventId("e"),
      canonical: b"x",
    },
  ]
  let recorded = @archives.seal(
    source~,
    stream~,
    entries~,
    schema~,
    summary=b"s",
  )
  for invalid in ["0", "-1"] {
    let malformed = recorded
      .encode()
      .replace(old="\"schema\":1", new="\"schema\":\{invalid}")
    let result = Ok(@archives.decode(malformed)) catch { err => Err(err) }
    @expect.expect(result is Err(UnsupportedSchema)).to_be_true()
  }
  let unknown = schema.next()
  let record = @archives.seal(
    source~,
    stream~,
    entries~,
    schema=unknown,
    summary=b"new",
  )
  let revision = @archives.Revision("r1")
  let attempted = Ref(false)
  let checked = Ok(
    record.verify(
      published=Published(revision~, archive_id=record.identity()),
      supported=schema,
      read=(_, _, _) => {
        attempted.val = true
        Some(entries)
      },
      compare=(_, _) => Reproduced,
    ),
  ) catch {
    err => Err(err)
  }
  @expect.expect_all(s => {
    s.expect(checked is Err(UnsupportedSchema)).to_be_true()
    s.expect(attempted.val).to_be_false()
    s.expect(record.summary(unknown)).to_equal(b"new")
  })
}
