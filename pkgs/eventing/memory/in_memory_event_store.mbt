///|
/// Deterministic, zero-dependency in-memory `EventStore` supporting both direct synchronous
/// calls and async `EventStore` trait execution with identical semantics.
pub struct InMemoryEventStore {
  priv clock : @eventing.Clock
  priv streams : Map[
    @eventing.StreamId,
    Array[@eventing.StoredEvent[@eventing.Payload]],
  ]
  priv stream_types : Map[@eventing.StreamId, @eventing.StreamType?]
  priv global_log : Array[@eventing.StoredEvent[@eventing.Payload]]
  priv known_event_ids : Map[@eventing.EventId, Unit]
}

///|
/// Construct an empty `InMemoryEventStore` stamped with timestamps from `clock`.
pub fn InMemoryEventStore::InMemoryEventStore(
  clock~ : @eventing.Clock,
) -> InMemoryEventStore {
  InMemoryEventStore::{
    clock,
    streams: Map([]),
    stream_types: Map([]),
    global_log: [],
    known_event_ids: Map([]),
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
fn InMemoryEventStore::stream_last_global_position(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
) -> @eventing.GlobalPosition? {
  match self.streams.get(stream_id) {
    Some(events) =>
      match events.last() {
        Some(last) => Some(last.global_position())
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
fn resolve_existing_stream_type(
  stream_id : @eventing.StreamId,
  existing_type : @eventing.StreamType?,
  supplied_type : @eventing.StreamType?,
) -> @eventing.StreamType? raise @eventing.EventStoreError {
  match (existing_type, supplied_type) {
    (existing, None) => existing
    (Some(existing), Some(supplied)) =>
      if existing == supplied {
        Some(existing)
      } else {
        raise @eventing.EventStoreError::InvalidStream(
          stream_id~,
          reason="stream already exists with a different StreamType",
        )
      }
    (None, Some(_)) =>
      raise @eventing.EventStoreError::InvalidStream(
        stream_id~,
        reason="stream already exists without a StreamType",
      )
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
/// concurrency checking, idempotent `EventId` retry detection, and optional `StreamType` tagging.
///
/// When appending to an existing stream, omitting `stream_type` preserves the stream's existing
/// `StreamType`, while supplying a different `StreamType` raises `EventStoreError::InvalidStream`.
pub fn InMemoryEventStore::append_sync(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
  expected_version : @eventing.ExpectedVersion,
  events : ReadOnlyArray[@eventing.ProposedEvent],
  stream_type? : @eventing.StreamType,
) -> @eventing.AppendResult raise @eventing.EventStoreError {
  check_batch_unique_ids(stream_id, events)
  let actual = self.current_version(stream_id)
  if !expected_version.matches(actual) {
    if self.streams.get(stream_id) is Some(existing) {
      if match_idempotent_retry(stream_id, expected_version, existing, events)
        is Some(result) {
        let existing_type = match self.stream_types.get(stream_id) {
          Some(st) => st
          None => None
        }
        ignore(
          resolve_existing_stream_type(stream_id, existing_type, stream_type),
        )
        return result
      }
    }
    raise @eventing.EventStoreError::ConcurrencyConflict(
      stream_id~,
      expected=expected_version,
      actual~,
    )
  }
  let effective_stream_type = match actual {
    Some(_) => {
      let existing_type = match self.stream_types.get(stream_id) {
        Some(st) => st
        None => None
      }
      resolve_existing_stream_type(stream_id, existing_type, stream_type)
    }
    None => stream_type
  }
  if events.is_empty() {
    return @eventing.AppendResult(
      stream_id~,
      next_expected_version=actual,
      last_global_position=self.stream_last_global_position(stream_id),
      recorded_events=[],
    )
  }
  for event in events {
    let id = event.event_id()
    if self.known_event_ids.contains(id) {
      raise @eventing.EventStoreError::DuplicateEventId(stream_id~, event_id=id)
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
        stream_type?=effective_stream_type,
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
      self.stream_types[stream_id] = effective_stream_type
      created
    }
  }
  for stored in planned {
    stream_events.push(stored)
    self.global_log.push(stored)
    self.known_event_ids[stored.event_id()] = ()
  }
  @eventing.AppendResult(
    stream_id~,
    next_expected_version=next_ver,
    last_global_position=next_pos,
    recorded_events=ReadOnlyArray::from_array(planned),
  )
}

///|
/// Synchronously read events in `stream_id` according to `options` (`Forward` or `Backward`,
/// optional inclusive `from_version`, and optional `batch_size`).
///
/// Returns freshly isolated `Payload` values so mutating nested JSON collections in the
/// returned events cannot alter stored history.
pub fn InMemoryEventStore::read_stream_sync(
  self : InMemoryEventStore,
  stream_id : @eventing.StreamId,
  options~ : @eventing.ReadStreamOptions = @eventing.ReadStreamOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] {
  guard self.streams.get(stream_id) is Some(events) else { return [] }
  let len = events.length()
  if len == 0 {
    return []
  }
  let len_64 = len.to_int64()
  let limit = match options.batch_size() {
    Some(batch_size) => batch_size.to_int()
    None => len
  }
  match options.direction() {
    Forward => {
      let start_idx = match options.from_version() {
        None => 0
        Some(from_ver) => {
          let v_64 = from_ver.to_int64()
          if v_64 > len_64 {
            return []
          }
          (v_64 - 1L).to_int()
        }
      }
      let remaining = len - start_idx
      let count = if limit < remaining { limit } else { remaining }
      let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
      for i in 0..<count {
        out.push(events[start_idx + i].map_data(payload => payload.clone()))
      }
      ReadOnlyArray::from_array(out)
    }
    Backward => {
      let start_idx = match options.from_version() {
        None => len - 1
        Some(from_ver) => {
          let v_64 = from_ver.to_int64()
          if v_64 >= len_64 {
            len - 1
          } else {
            (v_64 - 1L).to_int()
          }
        }
      }
      let available = start_idx + 1
      let count = if limit < available { limit } else { available }
      let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
      for i in 0..<count {
        out.push(events[start_idx - i].map_data(payload => payload.clone()))
      }
      ReadOnlyArray::from_array(out)
    }
  }
}

///|
/// Synchronously read events from the global log in strictly increasing `GlobalPosition` order
/// according to `options` (optional exclusive `after_position`, optional `stream_type` filter,
/// and optional `batch_size`).
///
/// Returns freshly isolated `Payload` values so mutating nested JSON collections in the
/// returned events cannot alter stored history.
pub fn InMemoryEventStore::read_all_sync(
  self : InMemoryEventStore,
  options~ : @eventing.ReadAllOptions = @eventing.ReadAllOptions(),
) -> ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]] {
  let len = self.global_log.length()
  if len == 0 {
    return []
  }
  let len_64 = len.to_int64()
  let start_idx = match options.after_position() {
    None => 0
    Some(pos) => {
      let pos_64 = pos.to_int64()
      if pos_64 >= len_64 {
        return []
      }
      pos_64.to_int()
    }
  }
  let stream_type_filter = options.stream_type()
  let limit = match options.batch_size() {
    Some(batch_size) => Some(batch_size.to_int())
    None => None
  }
  let out : Array[@eventing.StoredEvent[@eventing.Payload]] = []
  for i in start_idx..<len {
    if limit is Some(max_count) && out.length() >= max_count {
      break
    }
    let event = self.global_log[i]
    if stream_type_filter is Some(expected_type) &&
      event.stream_type() != Some(expected_type) {
      continue
    }
    out.push(event.map_data(payload => payload.clone()))
  }
  ReadOnlyArray::from_array(out)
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
  stream_type~,
) {
  self.append_sync(stream_id, expected_version, events, stream_type?)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn read_stream(
  self,
  stream_id,
  options~,
) {
  self.read_stream_sync(stream_id, options~)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn read_all(
  self,
  options~,
) {
  self.read_all_sync(options~)
}

///|
pub impl @eventing.EventStore for InMemoryEventStore with fn stream_version(
  self,
  stream_id,
) {
  self.stream_version_sync(stream_id)
}
