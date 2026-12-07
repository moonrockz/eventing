///|
/// Parse failure raised when constructing a `RetryPolicy` with an invalid attempt limit.
#derive(Eq, Debug)
pub suberror RetryPolicyError {
  /// The supplied maximum attempt count is zero or negative.
  NonPositiveMaxAttempts(max_attempts~ : Int32)
}

///|
/// Validated bounded retry ceiling (`max_attempts >= 1`) for optimistic-concurrency retries in
/// `DeciderRunner`.
#derive(Eq, Compare, Hash, Debug)
pub struct RetryPolicy {
  priv max_attempts : Int32
}

///|
/// Parse a positive `max_attempts` count into a `RetryPolicy`, rejecting zero and negative values.
pub fn RetryPolicy::RetryPolicy(
  max_attempts~ : Int32,
) -> RetryPolicy raise RetryPolicyError {
  if max_attempts <= 0 {
    raise RetryPolicyError::NonPositiveMaxAttempts(max_attempts~)
  }
  RetryPolicy::{ max_attempts, }
}

///|
/// Return a `RetryPolicy` that executes one attempt with no conflict retries (`max_attempts = 1`).
pub fn RetryPolicy::no_retry() -> RetryPolicy {
  RetryPolicy::{ max_attempts: 1, }
}

///|
/// Return the default `RetryPolicy` (`max_attempts = 3`, allowing one initial attempt plus two
/// conflict retries).
pub fn RetryPolicy::default() -> RetryPolicy {
  RetryPolicy::{ max_attempts: 3, }
}

///|
pub impl Default for RetryPolicy with fn default() {
  RetryPolicy::default()
}

///|
/// Return the validated positive maximum attempt count (`>= 1`).
pub fn RetryPolicy::max_attempts(self : RetryPolicy) -> Int32 {
  self.max_attempts
}

///|
pub impl Show for RetryPolicy with fn output(self, logger) {
  logger.write_string(self.max_attempts.to_string())
}

///|
/// Typed outcome produced by `DeciderRunner::execute`.
#derive(Eq, Debug)
pub(all) enum CommandOutcome[S, E, R] {
  /// The command emitted one or more events that were persisted to the `EventStore`.
  Accepted(state~ : S, events~ : ReadOnlyArray[StoredEvent[E]])
  /// The command succeeded as an idempotent no-op (`Ok([])`) and skipped `EventStore::append`.
  NoOp(state~ : S)
  /// The command was rejected by domain rules (`Err(rejection)`) and left the store unchanged.
  Rejected(rejection~ : R)
}

///|
/// Return `true` when this outcome is `CommandOutcome::Accepted`.
pub fn[S, E, R] CommandOutcome::is_accepted(
  self : CommandOutcome[S, E, R],
) -> Bool {
  self is Accepted(..)
}

///|
/// Return `true` when this outcome is `CommandOutcome::NoOp`.
pub fn[S, E, R] CommandOutcome::is_no_op(
  self : CommandOutcome[S, E, R],
) -> Bool {
  self is NoOp(..)
}

///|
/// Return `true` when this outcome is `CommandOutcome::Rejected`.
pub fn[S, E, R] CommandOutcome::is_rejected(
  self : CommandOutcome[S, E, R],
) -> Bool {
  self is Rejected(..)
}

///|
/// Return the resulting state for `Accepted` or `NoOp`, or `None` for `Rejected`.
pub fn[S, E, R] CommandOutcome::state(self : CommandOutcome[S, E, R]) -> S? {
  match self {
    Accepted(state~, ..) => Some(state)
    NoOp(state~) => Some(state)
    Rejected(..) => None
  }
}

///|
/// Return the persisted events for `Accepted`, or an empty sequence for `NoOp` and `Rejected`.
pub fn[S, E, R] CommandOutcome::events(
  self : CommandOutcome[S, E, R],
) -> ReadOnlyArray[StoredEvent[E]] {
  match self {
    Accepted(events~, ..) => events
    NoOp(..) | Rejected(..) => []
  }
}

///|
/// Return the domain rejection for `Rejected`, or `None` for `Accepted` and `NoOp`.
pub fn[S, E, R] CommandOutcome::rejection(self : CommandOutcome[S, E, R]) -> R? {
  match self {
    Rejected(rejection~) => Some(rejection)
    Accepted(..) | NoOp(..) => None
  }
}

///|
async fn[S, E] fold_stream_with_store(
  read_stream_fn : async (StreamId, ReadStreamOptions) -> ReadOnlyArray[
    StoredEvent[Payload],
  ] raise EventStoreError,
  stream_id : StreamId,
  initial_state : S,
  evolve : (S, E) -> S,
  codec : EventCodec[E],
  batch_size : BatchSize?,
  snapshots : SnapshotSource[S]?,
) -> (S, StreamVersion?, StreamVersion?) raise EventStoreError {
  let mut state = initial_state
  let mut last_version : StreamVersion? = None
  let mut loaded_snapshot_version : StreamVersion? = None
  let mut next_from : StreamVersion? = None
  let mut skip_read = false
  match snapshots {
    Some(source) =>
      match source.try_restore(stream_id) {
        Some((snap_state, snap_version)) => {
          state = snap_state
          last_version = Some(snap_version)
          loaded_snapshot_version = Some(snap_version)
          try {
            next_from = Some(snap_version.next())
          } catch {
            OverflowError::MaxValueExceeded(_) => skip_read = true
          }
        }
        None => ()
      }
    None => ()
  }
  if !skip_read {
    match batch_size {
      None => {
        let options = ReadStreamOptions::default().with_from_version(next_from)
        let raw_events = read_stream_fn(stream_id, options)
        for raw in raw_events {
          let decoded = codec.decode_stored(raw) catch {
            err => raise EventStoreError::CodecError(err)
          }
          state = evolve(state, decoded.data())
          last_version = Some(decoded.stream_version())
        }
      }
      Some(bs) => {
        let page_limit = bs.to_int()
        let mut cursor = next_from
        for ;; {
          let options = ReadStreamOptions::default()
            .with_from_version(cursor)
            .with_batch_size(Some(bs))
          let page = read_stream_fn(stream_id, options)
          if page.is_empty() {
            break
          }
          for raw in page {
            let decoded = codec.decode_stored(raw) catch {
              err => raise EventStoreError::CodecError(err)
            }
            state = evolve(state, decoded.data())
            last_version = Some(decoded.stream_version())
          }
          if page.length() < page_limit {
            break
          }
          let page_last = page[page.length() - 1].stream_version()
          try {
            cursor = Some(page_last.next())
          } catch {
            OverflowError::MaxValueExceeded(_) => break
          }
        }
      }
    }
  }
  (state, last_version, loaded_snapshot_version)
}

///|
/// Orchestrates command execution for a pure `Decider[C, S, E, R]` against an async `EventStore`.
///
/// Coordinates optional snapshot reload and tail reading, read-time upcasting and decoding, state
/// folding, command decision, skipping appends on `Ok([])` and `Err(r)`, optimistic-concurrency
/// append with bounded retry on `EventStoreError::ConcurrencyConflict`, and optional snapshot
/// persistence after commit.
pub struct DeciderRunner[C, S, E, R] {
  priv append_fn : async (
    StreamId,
    ExpectedVersion,
    ReadOnlyArray[ProposedEvent],
    StreamType?,
  ) -> AppendResult raise EventStoreError
  priv read_stream_fn : async (StreamId, ReadStreamOptions) -> ReadOnlyArray[
    StoredEvent[Payload],
  ] raise EventStoreError
  priv decider : Decider[C, S, E, R]
  priv codec : EventCodec[E]
  priv id_generator : IdGenerator
  priv stream_type : StreamType?
  priv read_batch_size : BatchSize?
  priv retry_policy : RetryPolicy
  priv snapshots : SnapshotConfig[S]?
}

///|
/// Construct a `DeciderRunner[C, S, E, R]` bound to `store`, `decider`, `codec`, and `id_generator`.
///
/// When `upcaster` is supplied, read-time upcasting runs before `codec.decode` while `codec.encode`
/// remains unchanged. `retry_policy` defaults to `RetryPolicy::default()` (`3` attempts).
pub fn[C, S, E, R, ES : EventStore] DeciderRunner::DeciderRunner(
  store~ : ES,
  decider~ : Decider[C, S, E, R],
  codec~ : EventCodec[E],
  id_generator~ : IdGenerator,
  upcaster? : Upcaster,
  stream_type? : StreamType,
  read_batch_size? : BatchSize,
  retry_policy~ : RetryPolicy = RetryPolicy::default(),
  snapshots? : SnapshotConfig[S],
) -> DeciderRunner[C, S, E, R] {
  let effective_codec = match upcaster {
    Some(u) => codec.with_upcaster(u)
    None => codec
  }
  DeciderRunner::{
    append_fn: (stream_id, expected_version, events, stream_type) => {
      store.append(stream_id, expected_version, events, stream_type~)
    },
    read_stream_fn: (stream_id, options) => {
      store.read_stream(stream_id, options~)
    },
    decider,
    codec: effective_codec,
    id_generator,
    stream_type,
    read_batch_size,
    retry_policy,
    snapshots,
  }
}

///|
/// Return the bounded `RetryPolicy` used on `EventStoreError::ConcurrencyConflict`.
pub fn[C, S, E, R] DeciderRunner::retry_policy(
  self : DeciderRunner[C, S, E, R],
) -> RetryPolicy {
  self.retry_policy
}

///|
/// Return the optional `StreamType` category attached when appending events.
pub fn[C, S, E, R] DeciderRunner::stream_type(
  self : DeciderRunner[C, S, E, R],
) -> StreamType? {
  self.stream_type
}

///|
/// Return the optional `BatchSize` used to paginate stream reads.
pub fn[C, S, E, R] DeciderRunner::read_batch_size(
  self : DeciderRunner[C, S, E, R],
) -> BatchSize? {
  self.read_batch_size
}

///|
/// Execute `command` against `stream_id` with optional `metadata` (default `EventMetadata::empty()`).
///
/// Reloads the stream (and optional snapshot) and retries on `EventStoreError::ConcurrencyConflict`
/// up to `retry_policy.max_attempts()`. Non-conflict `EventStoreError` failures propagate
/// immediately without retrying. When `SnapshotPolicy` triggers after a successful append, snapshot
/// encoding or write failures propagate without rolling back already-committed events.
pub async fn[C, S, E, R] DeciderRunner::execute(
  self : DeciderRunner[C, S, E, R],
  stream_id : StreamId,
  command : C,
  metadata~ : EventMetadata = EventMetadata::empty(),
) -> CommandOutcome[S, E, R] raise EventStoreError {
  let max_attempts = self.retry_policy.max_attempts()
  let snapshot_source = self.snapshots.map(cfg => cfg.to_source())
  for attempt in 1..<=max_attempts {
    let (current_state, last_version, loaded_snapshot_version) = fold_stream_with_store(
      self.read_stream_fn,
      stream_id,
      self.decider.initial(),
      (s, e) => self.decider.evolve(s, e),
      self.codec,
      self.read_batch_size,
      snapshot_source,
    )
    match self.decider.decide(command, current_state) {
      Err(rejection) => return CommandOutcome::Rejected(rejection~)
      Ok(emitted) => {
        if emitted.is_empty() {
          return CommandOutcome::NoOp(state=current_state)
        }
        let proposed : Array[ProposedEvent] = Array(capacity=emitted.length())
        for event in emitted {
          let encoded = self.codec.encode(event) catch {
            err => raise EventStoreError::CodecError(err)
          }
          let event_id = self.id_generator.next()
          proposed.push(encoded.to_proposed_event(event_id~, metadata~))
        }
        let expected = match last_version {
          None => ExpectedVersion::NoStream
          Some(version) => ExpectedVersion::Exact(version)
        }
        let append_result = (self.append_fn)(
          stream_id,
          expected,
          ReadOnlyArray::makei(proposed.length(), i => proposed[i]),
          self.stream_type,
        ) catch {
          EventStoreError::ConcurrencyConflict(..) as conflict =>
            if attempt < max_attempts {
              continue
            } else {
              raise conflict
            }
          err => raise err
        }
        let new_state = self.decider.fold_from(current_state, emitted)
        let recorded = append_result.recorded_events()
        let stored_events : ReadOnlyArray[StoredEvent[E]] = if recorded.length() ==
          emitted.length() {
          ReadOnlyArray::makei(recorded.length(), i => {
            recorded[i].map_data(_ => emitted[i])
          })
        } else {
          let decoded_arr : Array[StoredEvent[E]] = Array(
            capacity=recorded.length(),
          )
          for raw in recorded {
            let decoded = self.codec.decode_stored(raw) catch {
              err => raise EventStoreError::CodecError(err)
            }
            decoded_arr.push(decoded)
          }
          ReadOnlyArray::makei(decoded_arr.length(), i => decoded_arr[i])
        }
        match (self.snapshots, append_result.next_expected_version()) {
          (Some(snap_cfg), Some(new_version)) =>
            snap_cfg.maybe_save(
              stream_id, loaded_snapshot_version, new_version, new_state,
            )
          _ => ()
        }
        return CommandOutcome::Accepted(state=new_state, events=stored_events)
      }
    }
  }
  raise EventStoreError::StorageError(
    reason="retry loop terminated unexpectedly",
  )
}
