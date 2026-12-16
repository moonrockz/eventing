///|
priv struct MemoryQueueSlot {
  token : QueueToken
  published : Oid?
  pending_json : String
}

///|
priv struct MemoryQueueState {
  slots : Map[LocalRef, MemoryQueueSlot]
  mut next_seq : Int64
  mut fail_next_cas : Int32
  mut fail_writes : Bool
}

///|
/// Four-target in-memory `LocalQueueStore` with monotonic `QueueToken` CAS.
/// Suitable for stateless servers, edge workers, and deterministic testing.
/// Use `share()` to connect multiple handles to the same atomic local queue.
pub struct MemoryQueueStore {
  priv state : MemoryQueueState
}

///|
/// Construct a fresh isolated `MemoryQueueStore`.
pub fn MemoryQueueStore::MemoryQueueStore() -> MemoryQueueStore {
  {
    state: {
      slots: Map([]),
      next_seq: 0L,
      fail_next_cas: 0,
      fail_writes: false,
    },
  }
}

///|
/// Return a second `MemoryQueueStore` handle sharing the same underlying queue state.
pub fn MemoryQueueStore::share(self : MemoryQueueStore) -> MemoryQueueStore {
  { state: self.state, }
}

///|
/// Force the next `count` `cas_queue` operations to return `false` (simulates CAS contention).
pub fn MemoryQueueStore::set_fail_next_queue_cas(
  self : MemoryQueueStore,
  count : Int32,
) -> Unit {
  self.state.fail_next_cas = count
}

///|
/// Force `cas_queue` writes to fail with `GitError::CommandFailed` (simulates storage outage).
pub fn MemoryQueueStore::set_fail_queue_writes(
  self : MemoryQueueStore,
  fail : Bool,
) -> Unit {
  self.state.fail_writes = fail
}

///|
pub impl LocalQueueStore for MemoryQueueStore with fn load_queue(
  self,
  local_ref,
) {
  match self.state.slots.get(local_ref) {
    None => None
    Some(slot) =>
      Some(
        QueueRecord(
          token=slot.token,
          published=slot.published,
          pending_json=slot.pending_json,
        ),
      )
  }
}

///|
pub impl LocalQueueStore for MemoryQueueStore with fn cas_queue(
  self,
  local_ref,
  expected~,
  published~,
  pending_json~,
) {
  if self.state.fail_writes {
    raise GitError::CommandFailed("memory_queue", 1)
  }
  if self.state.fail_next_cas > 0 {
    self.state.fail_next_cas -= 1
    return false
  }
  let current = self.state.slots.get(local_ref).map(s => s.token)
  if current != expected {
    return false
  }
  self.state.next_seq += 1L
  let token = QueueToken("mem-\{self.state.next_seq}")
  self.state.slots[local_ref] = { token, published, pending_json, }
  true
}
