///|
/// An opaque host revision used to detect changes between verification and cleanup.
#derive(Eq, Debug)
pub struct Revision {
  priv value : String
}

///|
/// Parse a nonblank published revision.
pub fn Revision::Revision(value : String) -> Revision raise ArchiveError {
  if value.trim().is_empty() {
    raise InvalidRevision
  }
  { value, }
}

///|
/// The host's live publication state for the entire stream. Published requires a
/// trusted manifest covering the complete prefix and a committed archive.
#derive(Eq, Debug)
pub(all) enum Publication {
  Pending
  Conflicted
  Published(revision~ : Revision, archive_id~ : Digest)
}

///|
/// The caller must explicitly permit eviction after checking retention policy.
#derive(Eq, Debug)
pub(all) enum Retention {
  Hold
  EvictLocalCopy
}

///|
/// Result of rebuilding all reports required by the consumer.
#derive(Eq, Debug)
pub(all) enum Reports {
  Reproduced
  Mismatch
}

///|
/// A disposable copy of exactly one prefix. The journal and newer events
/// remain owned by the host and are never part of this value.
#derive(Eq, Debug)
pub struct Cache {
  priv archive : Archive
  priv entries : ReadOnlyArray[Entry]?
}

///|
/// Return the sealed record even when its detail is offline.
pub fn Cache::archive(self : Cache) -> Archive {
  self.archive
}

///|
/// Retrieve the complete verified prefix or report explicit unavailability.
pub fn Cache::detail(self : Cache) -> ReadOnlyArray[Entry] raise ArchiveError {
  guard self.entries is Some(entries) else { raise DetailUnavailable }
  entries
}

///|
/// Build a replacement in isolation from the reader's full result. The host
/// swaps the returned value into place atomically after this succeeds.
pub fn Archive::restore(
  self : Archive,
  retained : ReadOnlyArray[Entry]?,
) -> Cache raise ArchiveError {
  guard retained is Some(entries) else { raise DetailUnavailable }
  if entries.length().to_int64() != self.count() ||
    prefix_hash(self.stream, entries) != self.prefix_digest {
    raise PrefixMismatch
  }
  { archive: self, entries: Some(entries), }
}

///|
/// Evidence scoped to a particular record and published revision.
#derive(Eq, Debug)
pub struct VerifiedArchive {
  priv identity : Digest
  priv revision : Revision
}

///|
fn Archive::published_revision(
  self : Archive,
  publication : Publication,
) -> Revision raise ArchiveError {
  match publication {
    Pending => raise PendingEvents
    Conflicted => raise UnresolvedConflict
    Published(revision~, archive_id~) => {
      if archive_id != self.identity {
        raise ManifestMismatch
      }
      revision
    }
  }
}

///|
/// Check the committed record against a trusted manifest and a fresh retained
/// read. The report comparison runs only on a complete, verified prefix.
pub fn Archive::verify(
  self : Archive,
  published~ : Publication,
  supported~ : @eventing.SchemaVersion,
  read~ : (Source, @eventing.StreamId, @eventing.StreamVersion) -> ReadOnlyArray[
    Entry,
  ]?,
  compare~ : (Bytes, ReadOnlyArray[Entry]) -> Reports,
) -> VerifiedArchive raise ArchiveError {
  let revision = self.published_revision(published)
  let summary = self.summary(supported)
  let entries = self
    .restore(read(self.source, self.stream, self.through))
    .detail()
  if compare(summary, entries) == Mismatch {
    raise ReportMismatch
  }
  { identity: self.identity, revision, }
}

///|
/// Under the local lock, supply a fresh retention decision and publication
/// state. Commit the resulting cache before removing redundant local files.
pub fn Cache::evict(
  self : Cache,
  evidence : VerifiedArchive,
  retention~ : Retention,
  current~ : Publication,
) -> Cache raise ArchiveError {
  if retention == Hold {
    raise RetentionHold
  }
  if self.archive.identity != evidence.identity {
    raise ManifestMismatch
  }
  if self.archive.published_revision(current) != evidence.revision {
    raise RevisionChanged
  }
  { archive: self.archive, entries: None, }
}
