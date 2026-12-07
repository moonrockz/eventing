///|
/// Explicit identifier generator dependency supplying `EventId` values without reading ambient
/// randomness or global mutable state.
pub struct IdGenerator {
  priv next_fn : () -> EventId
}

///|
/// Construct an `IdGenerator` backed by an explicit `EventId` supplier function.
pub fn IdGenerator::IdGenerator(next_fn : () -> EventId) -> IdGenerator {
  IdGenerator::{ next_fn, }
}

///|
/// Construct a deterministic `IdGenerator` that always returns the same `EventId`.
pub fn IdGenerator::fixed(event_id : EventId) -> IdGenerator {
  IdGenerator::{ next_fn: () => event_id, }
}

///|
/// Generate the next `EventId` from this `IdGenerator`.
pub fn IdGenerator::next(self : IdGenerator) -> EventId {
  (self.next_fn)()
}
