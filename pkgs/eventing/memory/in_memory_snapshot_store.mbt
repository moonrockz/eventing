///|
/// Deterministic, zero-dependency in-memory `SnapshotStore` supporting both direct synchronous
/// calls and async `SnapshotStore` trait execution with identical semantics.
pub struct InMemorySnapshotStore {
  priv snapshots : Map[@eventing.StreamId, @eventing.Snapshot]
}

///|
/// Construct an empty `InMemorySnapshotStore`.
pub fn InMemorySnapshotStore::InMemorySnapshotStore() -> InMemorySnapshotStore {
  InMemorySnapshotStore::{ snapshots: Map([]), }
}

///|
/// Synchronously load the latest `Snapshot` for `stream_id`, or `None` if absent.
pub fn InMemorySnapshotStore::load_sync(
  self : InMemorySnapshotStore,
  stream_id : @eventing.StreamId,
) -> @eventing.Snapshot? {
  self.snapshots.get(stream_id)
}

///|
/// Synchronously persist or overwrite the latest `Snapshot` keyed by `snapshot.stream_id()`.
pub fn InMemorySnapshotStore::save_sync(
  self : InMemorySnapshotStore,
  snapshot : @eventing.Snapshot,
) -> Unit {
  self.snapshots[snapshot.stream_id()] = snapshot
}

///|
pub impl @eventing.SnapshotStore for InMemorySnapshotStore with fn load(
  self,
  stream_id,
) {
  self.load_sync(stream_id)
}

///|
pub impl @eventing.SnapshotStore for InMemorySnapshotStore with fn save(
  self,
  snapshot,
) {
  self.save_sync(snapshot)
}
