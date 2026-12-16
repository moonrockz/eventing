///|
/// Journal errors keep an identity conflict distinct from a changed stream.
pub(all) suberror JournalError {
  EmptyBatch
  LimitExceeded(String)
  InvalidRecord(String)
  IdentityConflict(String)
  ChangedPrefix(@eventing.StreamId)
  Diverged
}

///|
/// A stable batch key, with the same text rules as an EventId.
#derive(Eq, Debug, Hash)
pub struct BatchId {
  priv id : @eventing.EventId
}

///|
/// Parse the caller's stable retry key.
pub fn BatchId::BatchId(text : String) -> BatchId raise @eventing.EventIdError {
  { id: @eventing.EventId(text), }
}

///|
/// Return the original batch key.
pub fn BatchId::as_string(self : BatchId) -> String {
  self.id.as_string()
}

///|
/// A journal event pairs its stable identity with opaque application bytes.
#derive(Eq, Debug)
pub struct Event {
  id : @eventing.EventId
  payload : Bytes
}

///|
/// The application owns the encoding of the payload.
pub fn Event::Event(id : @eventing.EventId, payload : Bytes) -> Event {
  { id, payload, }
}

///|
/// The length and SHA-256 digest of an ordered stream prefix.
#derive(Eq, Debug)
pub struct Prefix {
  version : @eventing.StreamVersion?
  digest : String
}

///|
/// The unique prefix before any event.
pub fn Prefix::empty() -> Prefix {
  { version: None, digest: @digest.sha256_hex(b"eventing-git-v1"), }
}

///|
/// Construct a checked stream `Prefix` from an optional `StreamVersion` and SHA-256 hex digest.
pub fn Prefix::Prefix(
  version~ : @eventing.StreamVersion?,
  digest~ : String,
) -> Prefix raise JournalError {
  match version {
    None =>
      if digest != Prefix::empty().digest {
        raise InvalidRecord("prefix digest")
      }
    Some(_) =>
      if digest.length() != 64 ||
        !digest.iter().all(c => c is ('0'..<='9' | 'a'..<='f')) {
        raise InvalidRecord("prefix digest")
      }
  }
  { version, digest, }
}

///|
fn Prefix::count(self : Prefix) -> Int64 {
  match self.version {
    None => 0L
    Some(v) => v.to_int64()
  }
}

///|
/// A complete proposal retains its original base even after approved replay.
#derive(Eq, Debug)
pub struct Batch {
  id : BatchId
  stream : @eventing.StreamId
  base : Prefix
  events : ReadOnlyArray[Event]
}

///|
/// Freeze a nonempty batch. Limit total payload bytes to 4 MiB and event count to 4096.
pub fn Batch::Batch(
  id : BatchId,
  stream : @eventing.StreamId,
  base : Prefix,
  events : ArrayView[Event],
) -> Batch raise JournalError {
  guard events.length() > 0 else { raise EmptyBatch }
  guard events.length() <= 4096 else { raise LimitExceeded("event count") }
  let ids = Map([])
  let mut remaining = 4194304
  for e in events {
    guard e.payload.length() <= remaining else {
      raise LimitExceeded("payload")
    }
    remaining -= e.payload.length()
    if ids.contains(e.id) {
      raise IdentityConflict(e.id.as_string())
    }
    ids[e.id] = true
  }
  { id, stream, base, events: ReadOnlyArray::from_array(events.to_owned()), }
}

///|
fn frame(buf : @buffer.Buffer, bytes : Bytes) -> Unit {
  buf.write_int_be(bytes.length())
  buf.write_bytesview(bytes)
}

///|
/// Compute the new prefix at the actual placement. The accepted base and
/// the original proposal base can differ after an explicit replay decision.
fn Prefix::advance(self : Prefix, batch : Batch) -> Prefix raise JournalError {
  let buf = @buffer.Buffer()
  frame(buf, @utf8.encode(self.digest))
  frame(buf, @utf8.encode(batch.id.as_string()))
  frame(buf, @utf8.encode(batch.stream.as_string()))
  buf.write_int64_be(batch.base.count())
  frame(buf, @utf8.encode(batch.base.digest))
  for e in batch.events {
    frame(buf, @utf8.encode(e.id.as_string()))
    frame(buf, e.payload)
  }
  let n = self.count() + batch.events.length().to_int64()
  let v = @eventing.StreamVersion(n) catch {
    _ => raise LimitExceeded("stream version")
  }
  { version: Some(v), digest: @digest.sha256_hex(buf.to_bytes()), }
}

///|
/// Original batch and the actual terminal prefix at its placement.
#derive(Eq, Debug)
pub struct Entry {
  batch : Batch
  tail : Prefix
}

///|
/// A verified collection of per-stream histories. There is no global position.
pub struct History {
  priv streams : Map[@eventing.StreamId, Array[Entry]]
  priv indexed : Map[BatchId, Entry]
  priv events : Map[@eventing.EventId, BatchId]
}

///|
fn History::empty() -> History {
  { streams: Map([]), indexed: Map([]), events: Map([]), }
}

///|
/// Return all stream identities in canonical order.
pub fn History::streams(self : History) -> ReadOnlyArray[@eventing.StreamId] {
  let ids = self.streams.keys().collect()
  ids.sort()
  ReadOnlyArray::from_array(ids)
}

///|
/// Read a snapshot of one stream in placement order.
pub fn History::read(
  self : History,
  stream : @eventing.StreamId,
) -> ReadOnlyArray[Entry] {
  match self.streams.get(stream) {
    None => []
    Some(entries) => ReadOnlyArray::from_array(entries.copy())
  }
}

///|
/// Return the prefix required for a new local append.
pub fn History::tail(self : History, stream : @eventing.StreamId) -> Prefix {
  match self.streams.get(stream) {
    Some(entries) => entries[entries.length() - 1].tail
    None => Prefix::empty()
  }
}

///|
/// Match an exact retry or report the identity that changed.
pub fn History::find(
  self : History,
  batch : Batch,
) -> Entry? raise JournalError {
  if self.indexed.get(batch.id) is Some(entry) {
    if entry.batch != batch {
      raise IdentityConflict(batch.id.as_string())
    }
    return Some(entry)
  }
  for e in batch.events {
    if self.events.contains(e.id) {
      raise IdentityConflict(e.id.as_string())
    }
  }
  None
}

///|
/// Only the private builder mutates these maps before publication.
fn History::place(self : History, batch : Batch) -> Unit raise JournalError {
  if self.find(batch) is Some(_) {
    raise IdentityConflict(batch.id.as_string())
  }
  let prefix = self.tail(batch.stream)
  guard batch.base.count() < prefix.count() || batch.base == prefix else {
    raise ChangedPrefix(batch.stream)
  }
  let entry = Entry::{ batch, tail: prefix.advance(batch), }
  match self.streams.get(batch.stream) {
    Some(entries) => entries.push(entry)
    None => self.streams[batch.stream] = [entry]
  }
  self.indexed[batch.id] = entry
  for e in batch.events {
    self.events[e.id] = batch.id
  }
}

///|
/// Rebuild committed history. Placement follows each stream's recorded order.
pub fn History::from_committed(
  batches : ArrayView[Batch],
) -> History raise JournalError {
  let history = History::empty()
  for batch in batches {
    history.place(batch)
  }
  history
}

///|
/// Append against an exact prefix. Identical retries leave history unchanged.
pub fn History::append(
  self : History,
  batch : Batch,
) -> History raise JournalError {
  if self.find(batch) is Some(_) {
    return self
  }
  if batch.base != self.tail(batch.stream) {
    raise ChangedPrefix(batch.stream)
  }
  let copy = self.copy()
  copy.place(batch)
  copy
}

///|
fn History::copy(self : History) -> History {
  let copy = History::empty()
  for stream, entries in self.streams {
    copy.streams[stream] = entries.copy()
  }
  for key, entry in self.indexed {
    copy.indexed[key] = entry
  }
  for key, owner in self.events {
    copy.events[key] = owner
  }
  copy
}
