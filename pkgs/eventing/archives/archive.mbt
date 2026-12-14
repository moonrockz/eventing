///|
/// Why a record, retained copy or eviction request was rejected.
#derive(Eq, Debug)
pub suberror ArchiveError {
  InvalidRecord
  UnsupportedFormat
  InvalidSource
  InvalidLocator
  InvalidRevision
  InvalidDigest
  InvalidPrefix
  PrefixMismatch
  ManifestMismatch
  UnsupportedSchema
  DetailUnavailable
  ReportMismatch
  RetentionHold
  PendingEvents
  UnresolvedConflict
  RevisionChanged
}

///|
/// A stable journal identity and an opaque locator for its retained copy.
#derive(Eq, Debug)
pub struct Source {
  priv identity : String
  priv locator : String
}

///|
/// Reject missing identifiers and blank locators. Resolution belongs to the host.
pub fn Source::Source(
  identity~ : String,
  locator~ : String,
) -> Source raise ArchiveError {
  if identity.trim().is_empty() {
    raise InvalidSource
  }
  if locator.trim().is_empty() {
    raise InvalidLocator
  }
  { identity, locator, }
}

///|
/// Stable identity of the authoritative journal.
pub fn Source::identity(self : Source) -> String {
  self.identity
}

///|
/// Opaque location for the retained reader.
pub fn Source::locator(self : Source) -> String {
  self.locator
}

///|
/// SHA-256 in canonical lowercase hexadecimal form.
#derive(Eq, Debug)
pub struct Digest {
  priv hex : String
}

///|
/// Parse a published digest. Authentication of the manifest belongs to the host.
pub fn Digest::Digest(hex : String) -> Digest raise ArchiveError {
  if hex.length() != 64 {
    raise InvalidDigest
  }
  for c in hex {
    match c {
      '0'..<='9' | 'a'..<='f' => ()
      _ => raise InvalidDigest
    }
  }
  { hex, }
}

///|
/// Return the 64-character hexadecimal encoding.
pub fn Digest::hex(self : Digest) -> String {
  self.hex
}

///|
fn hash(bytes : Bytes) -> Digest {
  { hex: @digest.sha256_hex(bytes), }
}

///|
/// One stream placement and the consumer's canonical bytes for the complete event.
#derive(Eq, Debug)
pub(all) struct Entry {
  stream : @eventing.StreamId
  version : @eventing.StreamVersion
  id : @eventing.EventId
  canonical : Bytes
}

///|
/// An immutable report over a nonempty prefix starting at version one.
#derive(Eq, Debug)
pub struct Archive {
  priv source : Source
  priv stream : @eventing.StreamId
  priv through : @eventing.StreamVersion
  priv schema : @eventing.SchemaVersion
  priv summary : Bytes
  priv summary_digest : Digest
  priv prefix_digest : Digest
  priv identity : Digest
}

///|
fn frame(out : @buffer.Buffer, value : Bytes) -> Unit {
  out.write_int_be(value.length())
  out.write_bytesview(value)
}

///|
/// Both full prefixes and report tails must contain consecutive versions
/// of one stream. Event identities must be unique within the supplied slice.
fn check_placements(
  stream : @eventing.StreamId,
  entries : ReadOnlyArray[Entry],
  after : Int64,
) -> Unit raise ArchiveError {
  let seen : Map[@eventing.EventId, Unit] = Map([])
  for index, entry in entries {
    if entry.stream != stream ||
      entry.version.to_int64() - after != index.to_int64() + 1L ||
      seen.contains(entry.id) {
      raise InvalidPrefix
    }
    seen[entry.id] = ()
  }
}

///|
/// Apply the consumer's report function once to the sealed summary and
/// its complete, ordered tail. Supply the prefix digest at the archive
/// boundary from the verified history being read. The journal enforces
/// event identity uniqueness across the boundary.
pub fn[T] Archive::report(
  self : Archive,
  supported~ : @eventing.SchemaVersion,
  prefix_digest~ : Digest,
  tail~ : ReadOnlyArray[Entry],
  combine~ : (Bytes, ReadOnlyArray[Entry]) -> T,
) -> T raise ArchiveError {
  let summary = self.summary(supported)
  if self.prefix_digest != prefix_digest {
    raise PrefixMismatch
  }
  check_placements(self.stream, tail, self.count())
  combine(summary, tail)
}

///|
/// Validate placements and commit to the full event identity and content in order.
fn prefix_hash(
  stream : @eventing.StreamId,
  entries : ReadOnlyArray[Entry],
) -> Digest raise ArchiveError {
  if entries.is_empty() {
    raise InvalidPrefix
  }
  let out = @buffer.Buffer()
  out.write_bytesview(b"eventing/prefix/v1")
  frame(out, @utf8.encode(stream.as_string()))
  out.write_int_be(entries.length())
  check_placements(stream, entries, 0L)
  for entry in entries {
    frame(out, @utf8.encode(entry.id.as_string()))
    frame(out, entry.canonical)
  }
  hash(out.to_bytes())
}

///|
fn record(
  source : Source,
  stream : @eventing.StreamId,
  through : @eventing.StreamVersion,
  schema : @eventing.SchemaVersion,
  summary : Bytes,
  prefix_digest : Digest,
) -> Archive {
  let summary_digest = hash(summary)
  let out = @buffer.Buffer()
  out.write_bytesview(b"eventing/archive/v1")
  frame(out, @utf8.encode(source.identity))
  frame(out, @utf8.encode(source.locator))
  frame(out, @utf8.encode(stream.as_string()))
  // Versions start at one and have no gaps, so through also commits the count.
  out.write_int64_be(through.to_int64())
  out.write_int_be(schema.to_int())
  frame(out, @utf8.encode(prefix_digest.hex))
  frame(out, @utf8.encode(summary_digest.hex))
  {
    source,
    stream,
    through,
    schema,
    summary,
    summary_digest,
    prefix_digest,
    identity: hash(out.to_bytes()),
  }
}

///|
/// Seal a complete prefix. The host chooses the canonical event and report formats.
pub fn seal(
  source~ : Source,
  stream~ : @eventing.StreamId,
  entries~ : ReadOnlyArray[Entry],
  schema~ : @eventing.SchemaVersion,
  summary~ : Bytes,
) -> Archive raise ArchiveError {
  let digest = prefix_hash(stream, entries)
  record(
    source,
    stream,
    entries[entries.length() - 1].version,
    schema,
    summary,
    digest,
  )
}

///|
/// Reopen a stored summary without fetching detail. Supply the identity from a
/// trusted manifest, independently of the record being checked.
pub fn open_archive(
  source~ : Source,
  stream~ : @eventing.StreamId,
  through~ : @eventing.StreamVersion,
  schema~ : @eventing.SchemaVersion,
  summary~ : Bytes,
  prefix_digest~ : Digest,
  trusted_id~ : Digest,
) -> Archive raise ArchiveError {
  let archive = record(source, stream, through, schema, summary, prefix_digest)
  if archive.identity != trusted_id {
    raise ManifestMismatch
  }
  archive
}

///|
/// Source identity and retained locator.
pub fn Archive::source(self : Archive) -> Source {
  self.source
}

///|
/// The stream whose prefix is covered.
pub fn Archive::stream(self : Archive) -> @eventing.StreamId {
  self.stream
}

///|
/// Inclusive last covered version. Start tail replay at its successor.
pub fn Archive::through(self : Archive) -> @eventing.StreamVersion {
  self.through
}

///|
/// Number of events in this gap-free prefix.
pub fn Archive::count(self : Archive) -> Int64 {
  self.through.to_int64()
}

///|
/// Schema of the consumer-supplied report.
pub fn Archive::schema(self : Archive) -> @eventing.SchemaVersion {
  self.schema
}

///|
/// Expose a report only to a reader that understands its schema.
pub fn Archive::summary(
  self : Archive,
  supported : @eventing.SchemaVersion,
) -> Bytes raise ArchiveError {
  if supported != self.schema {
    raise UnsupportedSchema
  }
  self.summary
}

///|
/// Digest of the exact report bytes.
pub fn Archive::summary_digest(self : Archive) -> Digest {
  self.summary_digest
}

///|
/// Digest of ordered canonical events including their identities and stream.
pub fn Archive::prefix_digest(self : Archive) -> Digest {
  self.prefix_digest
}

///|
/// Stable record identity for a trusted manifest.
pub fn Archive::identity(self : Archive) -> Digest {
  self.identity
}

///|
/// True only for a placement in this stream at or before the inclusive boundary.
pub fn Archive::covers(
  self : Archive,
  stream : @eventing.StreamId,
  version : @eventing.StreamVersion,
) -> Bool {
  stream == self.stream && version <= self.through
}
