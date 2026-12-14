///|
/// Materialize a complete prefix in accepted order for the archive verifier.
/// Event IDs and payloads come from the proposal. Versions come from placement.
pub fn History::archive_entries(
  self : History,
  stream : @eventing.StreamId,
  through : @eventing.StreamVersion,
) -> ReadOnlyArray[@archives.Entry] raise JournalError {
  let result : Array[@archives.Entry] = []
  for entry in self.read(stream) {
    for event in entry.batch.events {
      let version = @eventing.StreamVersion(result.length().to_int64() + 1L) catch {
        _ => raise LimitExceeded("archive version")
      }
      result.push({ stream, version, id: event.id, canonical: event.payload, })
      if version == through {
        return ReadOnlyArray::from_array(result)
      }
    }
  }
  raise ChangedPrefix(stream)
}

///|
/// A reader can persist one prefix per stream. Only a complete batch can
/// advance this cursor. No global sequence number is assigned.
pub struct Cursor {
  priv prefixes : Map[@eventing.StreamId, Prefix]
}

///|
/// Start before the first batch of every stream.
pub fn Cursor::start() -> Cursor {
  { prefixes: Map([]), }
}

///|
/// Capture the end of each stream of this snapshot.
pub fn History::cursor(self : History) -> Cursor {
  let result = Cursor::start()
  for stream in self.streams() {
    result.prefixes[stream] = self.tail(stream)
  }
  result
}

///|
/// Return only unseen batches, grouped by stream in canonical stream order.
/// A missing stream, shorter log or changed prefix requires a full rebuild.
pub fn History::since(
  self : History,
  cursor : Cursor,
) -> ReadOnlyArray[Entry] raise JournalError {
  for stream, prefix in cursor.prefixes {
    guard self.streams.get(stream) is Some(entries) &&
      entries.any(entry => entry.tail == prefix) else {
      raise Diverged
    }
  }
  let result = []
  for stream in self.streams() {
    let from = cursor.prefixes.get(stream).unwrap_or(Prefix::empty())
    for entry in self.read(stream) {
      if entry.tail.count() > from.count() {
        result.push(entry)
      }
    }
  }
  ReadOnlyArray::from_array(result)
}

///|
/// Stored stream checkpoints, encoded in canonical order with a format tag.
pub fn Cursor::encode(self : Cursor) -> String {
  let keys = self.prefixes.keys().collect()
  keys.sort()
  let points = keys.map(id => {
    let prefix = self.prefixes[id]
    (id.as_string(), prefix.count(), prefix.digest)
  })
  ToJson::to_json((1, points)).stringify()
}

///|
/// Recover a cursor. Check its digests against a history before use.
pub fn Cursor::decode(text : String) -> Cursor raise JournalError {
  let result = Cursor::start()
  try {
    let (tag, points) : (Int32, Array[(String, Int64, String)]) = @json.from_json(
      @json.parse(text),
    )
    guard tag == 1 else { raise JournalError::InvalidRecord("cursor version") }
    for point in points {
      let (name, n, digest) = point
      let id = @eventing.StreamId(name)
      let v = @eventing.StreamVersion(n)
      result.prefixes[id] = {
        version: Some(v),
        digest: @archives.Digest(digest).hex(),
      }
    }
  } catch {
    _ => raise InvalidRecord("cursor")
  }
  guard result.encode() == text else {
    raise InvalidRecord("noncanonical cursor")
  }
  result
}
