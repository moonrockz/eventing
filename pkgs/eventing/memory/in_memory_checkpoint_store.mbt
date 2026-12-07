///|
/// Deterministic, zero-dependency in-memory `CheckpointStore` supporting both direct synchronous
/// calls and async `CheckpointStore` trait execution with identical semantics.
pub struct InMemoryCheckpointStore {
  priv checkpoints : Map[@eventing.ProjectionName, @eventing.GlobalPosition]
}

///|
/// Construct an empty `InMemoryCheckpointStore`.
pub fn InMemoryCheckpointStore::InMemoryCheckpointStore() -> InMemoryCheckpointStore {
  InMemoryCheckpointStore::{ checkpoints: Map([]), }
}

///|
/// Synchronously load the last committed `GlobalPosition` for `projection`, or `None` if absent.
pub fn InMemoryCheckpointStore::load_sync(
  self : InMemoryCheckpointStore,
  projection : @eventing.ProjectionName,
) -> @eventing.GlobalPosition? {
  self.checkpoints.get(projection)
}

///|
/// Synchronously persist or overwrite the committed `GlobalPosition` for `projection`.
pub fn InMemoryCheckpointStore::save_sync(
  self : InMemoryCheckpointStore,
  projection : @eventing.ProjectionName,
  position : @eventing.GlobalPosition,
) -> Unit {
  self.checkpoints[projection] = position
}

///|
pub impl @eventing.CheckpointStore for InMemoryCheckpointStore with fn load(
  self,
  projection,
) {
  self.load_sync(projection)
}

///|
pub impl @eventing.CheckpointStore for InMemoryCheckpointStore with fn save(
  self,
  projection,
  position,
) {
  self.save_sync(projection, position)
}
