# moonrockz/eventing/archives

An archive is a schema-versioned report over one stream from version one
through an inclusive boundary. Versions must be consecutive and event IDs
unique. Supply stable canonical bytes for each complete event. Format 1 uses
the last version as the count, since every version contributes one event.
It binds the stream, ordered event IDs and bytes, source identity and retained
locator, boundary, report schema and exact summary bytes using SHA-256.

`decode` checks the canonical representation and recomputes the record identity.
A digest alone cannot establish who published the record. Obtain the expected
identity and revision from a trusted publication. Check the whole stream for
pending events and conflicts, even beyond the archive boundary.

## Evict and restore a disposable local copy

This example models a published manifest and its retained source in memory.
The report records the last event's payload. A real host should reproduce all
required reports from the retained prefix before returning `Reproduced`.
Supply `None` when the source cannot be read.

```mbt check
///|
test "recover an evicted prefix from the pinned source" {
  let source = @archives.Source(identity="team", locator="tip-1")
  let stream = @eventing.StreamId("order-42")
  let version = @eventing.StreamVersion::first()
  let schema = @eventing.SchemaVersion::first()
  let retained : ReadOnlyArray[@archives.Entry] = [
    { stream, version, id: @eventing.EventId("e1"), canonical: b"opened", },
  ]
  let record = @archives.seal(
    source~,
    stream~,
    entries=retained,
    schema~,
    summary=b"opened",
  )
  let published : @archives.Publication = Published(
    revision=@archives.Revision("rev-1"),
    archive_id=record.identity(),
  )
  let archive = @archives.decode(record.encode())
  let cache = archive.restore(Some(retained))
  let read = (origin, key, through) => {
    if origin == source && key == stream && through == version {
      Some(retained)
    } else {
      None
    }
  }
  let proof = archive.verify(published~, supported=schema, read~, compare=(
    summary,
    events,
  ) => {
    if events[events.length() - 1].canonical == summary {
      Reproduced
    } else {
      Mismatch
    }
  })
  // Under the host lock, refresh publication and retention before committing.
  let evicted = cache.evict(proof, retention=EvictLocalCopy, current=published)
  let offline = Ok(evicted.detail()) catch { err => Err(err) }
  assert_true(offline is Err(DetailUnavailable))
  assert_eq(evicted.archive().summary(schema), b"opened")
  let restored = archive.restore(
    read(archive.source(), stream, archive.through()),
  )
  assert_eq(restored.detail(), cache.detail())
}
```

## Commit and rollback

`Cache` is immutable. The host owns storage, locking and the atomic switch
between complete cache values. Stage the replacement separately. Recheck
publication and retention under the local lock and commit the new pointer
atomically before removing redundant local files. A hold, pending work, a
conflict or a changed revision leaves the previous cache intact. Never delete
the retained journal, the archive, pending proposals or newer events.

After interruption, discard uncommitted staging data and use the last committed
pointer. To roll back a committed eviction, read the pinned source, call
`restore` and atomically install the verified result. Keep the summary visible
if the source is unavailable or verification fails. An unavailable prefix
must never be treated as an empty history.

For subsequent reports, pass `report` the prefix digest from the history being
read, the supported schema and the ordered tail beginning at
`through().next()`. The journal enforces event ID uniqueness across the
boundary. Writers recover from their regular state snapshots or event history.
A summary carries no writer state or write authority.
