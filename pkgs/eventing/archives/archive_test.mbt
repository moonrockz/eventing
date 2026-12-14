///|
test "source, revision and digest boundaries" {
  for blank in ["", " \t\n"] {
    assert_true(
      (Ok(@archives.Source(identity=blank, locator="x")) catch {
        err => Err(err)
      })
      is Err(InvalidSource),
    )
    assert_true(
      (Ok(@archives.Source(identity="x", locator=blank)) catch {
        err => Err(err)
      })
      is Err(InvalidLocator),
    )
    assert_true(
      (Ok(@archives.Revision(blank)) catch { err => Err(err) })
      is Err(InvalidRevision),
    )
  }
  ignore(@archives.Revision("x"))
  let source = @archives.Source(identity="x", locator="y")
  assert_eq(source.identity(), "x")
  assert_eq(source.locator(), "y")
  for
    hex in [
      String::make(63, 'a'),
      String::make(65, '0'),
      String::make(64, 'F'),
      String::make(64, 'g'),
    ] {
    assert_true(
      (Ok(@archives.Digest(hex)) catch { err => Err(err) })
      is Err(InvalidDigest),
    )
  }
  let hex = "0123456789abcdef".repeat(4)
  assert_eq(@archives.Digest(hex).hex(), hex)
}

///|
test "canonical format 1 record binds the complete event, source location and summary" {
  let stream = @eventing.StreamId("A")
  let first : @archives.Entry = {
    stream,
    version: @eventing.StreamVersion::first(),
    id: @eventing.EventId("e1"),
    canonical: b"open",
  }
  let source = @archives.Source(identity="journal", locator="tip")
  let schema = @eventing.SchemaVersion::first()
  let archive = @archives.seal(
    source~,
    stream~,
    entries=[first],
    schema~,
    summary=b"one",
  )
  assert_eq(
    archive.prefix_digest().hex(),
    "66f4bf71f39d9f89219eee9b3e9659e59dd7740d4d633c48ed59fa068478e1f2",
  )
  assert_eq(
    archive.identity().hex(),
    "c19e9a58827ad69dcf761b193efdd13c811e8838d7688da51581f9efb5ca0d90",
  )
  assert_eq(archive.count(), 1L)
  let encoded = archive.encode()
  assert_eq(@archives.decode(encoded), archive)
  for
    invalid in [
      "{",
      encoded + "\n",
      encoded.replace(old="\"format\":1", new="\"format\":1,\"extra\":2"),
      encoded.replace(old="b25l", new="!"),
    ] {
    assert_true(
      (Ok(@archives.decode(invalid)) catch { err => Err(err) })
      is Err(InvalidRecord),
    )
  }
  let unsupported = encoded.replace(old="\"format\":1", new="\"format\":2")
  assert_true(
    (Ok(@archives.decode(unsupported)) catch { err => Err(err) })
    is Err(UnsupportedFormat),
  )
  for
    changed in [
      encoded.replace(old="b25l", new="dHdv"),
      encoded.replace(old="tip", new="new"),
      encoded.replace(old="journal", new="other"),
    ] {
    assert_true(
      (Ok(@archives.decode(changed)) catch { err => Err(err) })
      is Err(ManifestMismatch),
    )
  }
}

///|
test "seal rejects a gap, duplicate identifier, wrong stream or incomplete prefix" {
  let stream = @eventing.StreamId("A")
  let other = @eventing.StreamId("B")
  let first : @archives.Entry = {
    stream,
    version: @eventing.StreamVersion::first(),
    id: @eventing.EventId("e1"),
    canonical: b"open",
  }
  let second = {
    ..first,
    version: first.version.next(),
    id: @eventing.EventId("e2"),
  }
  let source = @archives.Source(identity="journal", locator="tip")
  let schema = @eventing.SchemaVersion::first()
  let invalid : Array[ReadOnlyArray[@archives.Entry]] = [
    [],
    [second],
    [second, first],
    [first, { ..second, stream: other, }],
    [first, { ..second, id: first.id, }],
    [first, { ..second, version: second.version.next(), }],
  ]
  for entries in invalid {
    assert_true(
      (Ok(@archives.seal(source~, stream~, entries~, schema~, summary=b"")) catch {
        err => Err(err)
      })
      is Err(InvalidPrefix),
    )
  }
  let archive = @archives.seal(
    source~,
    stream~,
    entries=[first, second],
    schema~,
    summary=b"2",
  )
  assert_true(archive.covers(stream, second.version))
  assert_false(archive.covers(other, first.version))
  assert_false(archive.covers(stream, second.version.next()))
  let third = {
    ..second,
    version: second.version.next(),
    id: @eventing.EventId("e3"),
  }
  for
    tail in [
      [first],
      [second],
      [third, third],
      [{ ..third, stream: other, }],
      [{ ..third, version: third.version.next(), }],
    ] {
    assert_true(
      (Ok(
        archive.report(
          supported=schema,
          prefix_digest=archive.prefix_digest(),
          tail=ReadOnlyArray::from_array(tail),
          combine=(_, _) => (),
        ),
      ) catch {
        err => Err(err)
      })
      is Err(InvalidPrefix),
    )
  }
  assert_true(
    (Ok(
      archive.report(
        supported=schema,
        prefix_digest=archive.summary_digest(),
        tail=[],
        combine=(_, _) => (),
      ),
    ) catch {
      err => Err(err)
    })
    is Err(PrefixMismatch),
  )
}

///|
test "verification requires trusted publication and a proof belongs to one archive" {
  let stream = @eventing.StreamId("A")
  let entries : ReadOnlyArray[@archives.Entry] = [
    {
      stream,
      version: @eventing.StreamVersion::first(),
      id: @eventing.EventId("e"),
      canonical: b"open",
    },
  ]
  let source = @archives.Source(identity="journal", locator="tip")
  let schema = @eventing.SchemaVersion::first()
  let first = @archives.seal(
    source~,
    stream~,
    entries~,
    schema~,
    summary=b"one",
  )
  let other = @archives.seal(
    source~,
    stream~,
    entries~,
    schema~,
    summary=b"uno",
  )
  let revision = @archives.Revision("r1")
  let read = Ref(false)
  let verify = fn(published : @archives.Publication) {
    Ok(
      first.verify(
        published~,
        supported=schema,
        read=(_, _, _) => {
          read.val = true
          Some(entries)
        },
        compare=(_, _) => Reproduced,
      ),
    ) catch {
      err => Err(err)
    }
  }
  let wrong : @archives.Publication = Published(
    revision~,
    archive_id=other.identity(),
  )
  assert_true(verify(Pending) is Err(PendingEvents))
  assert_true(verify(Conflicted) is Err(UnresolvedConflict))
  assert_true(verify(wrong) is Err(ManifestMismatch))
  assert_false(read.val)
  let proof = verify(Published(revision~, archive_id=first.identity())).unwrap()
  let cache = other.restore(Some(entries))
  let attempt = Ok(cache.evict(proof, retention=EvictLocalCopy, current=wrong)) catch {
    err => Err(err)
  }
  assert_true(attempt is Err(ManifestMismatch))
  assert_eq(cache.detail(), entries)
}
