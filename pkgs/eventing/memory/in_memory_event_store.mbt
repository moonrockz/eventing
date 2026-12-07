///|
/// Deterministic, zero-dependency in-memory `EventStore` supporting both direct synchronous
/// calls and async `EventStore` trait execution with identical semantics.
pub struct InMemoryEventStore {
  priv clock : @eventing.Clock
  priv streams : Map[
    @eventing.StreamId,
    Array[@eventing.StoredEvent[@eventing.Payload]],
  ]
  priv global_log : Array[@eventing.StoredEvent[@eventing.Payload]]
  priv stream_event_ids : Map[@eventing.StreamId, Map[@eventing.EventId, Unit]]
}

///|
/// Construct an empty `InMemoryEventStore` stamped with timestamps from `clock`.
pub fn InMemoryEventStore::InMemoryEventStore(
  clock~ : @eventing.Clock,
) -> InMemoryEventStore {
  InMemoryEventStore::{
    clock,
    streams: Map([]),
    global_log: [],
    stream_event_ids: Map([]),
  }
}

///|
fn InMemoryEventStore::current_version(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? {
  match self.streams.get(stream_id) {
    Some(events) =>
      match events.last() {
        Some(last) => Some(last.stream_version())
        None => None
      }
    None => None
  }
}

///|
fn InMemoryEventStore::last_global_position(
  self : InMemoryEventStore,
) -> @eventing.GlobalPosition? {
  match self.global_log.last() {
    Some(last) => Some(last.global_position())
    None => None
  }
}

///|
fn check_batch_unique_ids(
  stream_id : @eventing.StreamId,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> Unit raise @eventing.EventStoreError {
  let seen : Map[@eventing.EventId, Unit] = Map([])
  for event in events {
    let id = event.event_id()
    if seen.contains(id) {
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=id)
    }
    seen[id] = ()
  }
}

///|
fn match_idempotent_retry(
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  existing : Array[@eventing.StoredEvent[@eventing.Payload]],
  proposed : ReadOnlyArray[@eventing.ProposedEvent],
) -> @eventing.AppendResult? {
  if proposed.is_empty() {
    return None
  }
  let start_idx_64 : Int64? = match expected_version {
    NoStream => Some(0L)
    Exact(v) => Some(v.to_int64())
    Any | StreamExists => None
  }
  guard start_idx_64 is Some(start_64) else { return None }
  let existing_len_64 = existing.length().to_int64()
  let proposed_len_64 = proposed.length().to_int64()
  if start_64 < 0L ||
    start_64 > existing_len_64 ||
    proposed_len_64 > existing_len_64 - start_64 {
    return None
  }
  let start_idx = start_64.to_int()
  let slice : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  for i in 0..<proposed.length() {
    let stored = existing[start_idx + i]
    if stored.event_id() != proposed[i].event_id() {
      return None
    }
    slice.push(stored)
  }
  let last = slice[slice.length() - 1]
  Some(
    @eventing.AppendResult(
      stream_id~,
      next_expected_version=Some(last.stream_version()),
      last_global_position=Some(last.global_position()),
      recorded_events=ReadOnlyArray::from_array(slice),
    ),
  )
}

///|
/// Synchronously append a batch of `ProposedEvent` values to `stream_id` with optimistic
/// concurrency checking.
pub fn InMemoryEventStore::append_sync(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  check_batch_unique_ids(stream_id, events)
  let actual = self.current_version(stream_id)
  if !expected_version.matches(actual) {
    if self.streams.get(stream_id) is Some(existing) {
      if match_idempotent_retry(stream_id, expected_version, existing, events)
        is Some(result) {
        return result
      }
    }
    raise @eventing.EventStoreError::ConcurrencyConflict(
      stream_id~,
      expected=expected_version,
      actual~,
    )
  }
  if events.is_empty() {
    return @eventing.AppendResult(
      stream_id~,
      next_expected_version=actual,
      last_global_position=self.last_global_position(),
      recorded_events=[],
    )
  }
  if self.stream_event_ids.get(stream_id) is Some(known_ids) {
    for event in events {
      let id = event.event_id()
      if known_ids.contains(id) {
        raise @eventing.EventStoreError::DuplicateEventId(
          stream_id~,
          event_id=id,
        )
      }
    }
  }
  let recorded_at = self.clock.now()
  let planned : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  let mut next_ver = actual
  let mut next_pos = self.last_global_position()
  for event in events {
    let ver = match next_ver {
      None => @eventing.StreamVersion::first()
      Some(v) =>
        v.next() catch {
          _ =>
            raise @eventing.EventStoreError::StorageError(
              reason="stream version overflow",
            )
        }
    }
    let pos = match next_pos {
      None => @eventing.GlobalPosition::first()
      Some(p) =>
        p.next() catch {
          _ =>
            raise @eventing.EventStoreError::StorageError(
              reason="global position overflow",
            )
        }
    }
    planned.push(
      @eventing.StoredEvent(
        event_id=event.event_id(),
        stream_id~,
        stream_version=ver,
        global_position=pos,
        event_type=event.event_type(),
        schema_version=event.schema_version(),
        recorded_at~,
        metadata=event.metadata(),
        data=event.payload(),
      ),
    )
    next_ver = Some(ver)
    next_pos = Some(pos)
  }
  let stream_events = match self.streams.get(stream_id) {
    Some(existing) => existing
    None => {
      let created : Array[@eventing.StoredEvent[@eventing.Payload]] = []
      self.streams[stream_id] = created
      created
    }
  }
  let known_ids = match self.stream_event_ids.get(stream_id) {
    Some(existing) => existing
    None => {
      let created : Map[@eventing.EventId, Unit] = Map([])
      self.stream_event_ids[stream_id] = created
      created
    }
  }
  for stored in planned {
    stream_events.push(stored)
    self.global_log.push(stored)
    known_ids[stored.event_id()] = ()
  }
  @eventing.AppendResult(
    stream_id~,
    next_expected_version=next_ver,
    last_global_position=next_pos,
    recorded_events=ReadOnlyArray::from_array(planned),
  )
}

///|
/// Synchronously read all events in `stream_id` in ascending `StreamVersion` order.
///
/// Returns freshly isolated `Payload` values so mutating nested JSON collections in the
/// returned events cannot alter stored history.
pub fn InMemoryEventStore::read_stream_sync(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] {
  match self.streams.get(stream_id) {
    Some(events) =>
      ReadOnlyArray::from_array(
        events.map(event => event.map_data(payload => payload.clone())),
      )
    None => []
  }
}

///|
/// Synchronously return the latest `StreamVersion` of `stream_id`, or `None` if absent.
pub fn InMemoryEventStore::stream_version_sync(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.StreamVersion? {
  self.current_version(stream_id)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn append(
  self,
  stream_id,
  expected_version,
  events,
) {
  self.append_sync(stream_id, expected_version, events)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn read_stream(
  self,
  stream_id,
) {
  self.read_stream_sync(stream_id)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_sync(stream_id)
}
