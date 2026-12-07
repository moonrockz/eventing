///|
/// Run a Live projection by folding a pure `View[S, E]` over a single stream in `store`.
///
/// Always folds from `view.initial()` across the stream (paginating by `batch_size` when supplied),
/// or restores a consistent `(state, stream_version)` pair from `snapshots` and folds only tail
/// events after `snapshot.stream_version()`. Never reads or writes a position-only
/// `CheckpointStore`.
pub async fn[S, E, ES : EventStore] project_stream(
  store : ES,
  stream_id : StreamId,
  view : View[S, E],
  codec : EventCodec[E],
  upcaster? : Upcaster,
  batch_size? : BatchSize,
  snapshots? : SnapshotSource[S],
) -> S raise EventStoreError {
  let effective_codec = match upcaster {
    Some(u) => codec.with_upcaster(u)
    None => codec
  }
  let (state, _, _) = fold_stream_with_store(
    (id, options) => store.read_stream(id, options~),
    stream_id,
    view.initial(),
    (s, e) => view.evolve(s, e),
    effective_codec,
    batch_size,
    snapshots,
  )
  state
}

///|
/// Explicit async handler owning durable read-model persistence for `CatchUpRunner`.
///
/// Unlike a stateless in-memory `View[S, E]`, a `ProjectionHandler[E]` persists its own read-model
/// state across restarts and should handle replay of an uncommitted batch idempotently (for
/// example, by guarding on `GlobalPosition` or `EventId`).
pub struct ProjectionHandler[E] {
  priv handle_fn : async (ReadOnlyArray[StoredEvent[E]]) -> Unit raise EventStoreError
}

///|
/// Construct a `ProjectionHandler[E]` from an explicit async batch-handling function.
pub fn[E] ProjectionHandler::ProjectionHandler(
  handle : async (ReadOnlyArray[StoredEvent[E]]) -> Unit raise EventStoreError,
) -> ProjectionHandler[E] {
  ProjectionHandler::{ handle_fn: handle, }
}

///|
/// Process a batch of decoded events in strictly ascending `GlobalPosition` order.
pub async fn[E] ProjectionHandler::handle(
  self : ProjectionHandler[E],
  batch : ReadOnlyArray[StoredEvent[E]],
) -> Unit raise EventStoreError {
  (self.handle_fn)(batch)
}

///|
/// Immutable progress summary returned by `CatchUpRunner::catch_up_once` and
/// `CatchUpRunner::catch_up_all`.
#derive(Eq, Debug)
pub struct CatchUpSummary {
  priv events_processed : Int32
  priv last_position : GlobalPosition?
}

///|
/// Return the number of events delivered to the projection handler during this run.
pub fn CatchUpSummary::events_processed(self : CatchUpSummary) -> Int32 {
  self.events_processed
}

///|
/// Return the last committed `GlobalPosition` after this run, or `None` if no checkpoint exists yet.
pub fn CatchUpSummary::last_position(self : CatchUpSummary) -> GlobalPosition? {
  self.last_position
}

///|
/// Checkpointed catch-up projection runner reading the global event log in ascending
/// `GlobalPosition` order, invoking an explicit durable `ProjectionHandler[E]`, and advancing
/// `CheckpointStore` only after each batch succeeds.
///
/// Intentionally requires a stateful `ProjectionHandler[E]` rather than a bare stateless
/// `View[S, E]` so read-model state and checkpoint position cannot drift out of sync across
/// restarts.
pub struct CatchUpRunner[E] {
  priv read_all_fn : async (ReadAllOptions) -> ReadOnlyArray[
    StoredEvent[Payload],
  ] raise EventStoreError
  priv load_checkpoint_fn : async (ProjectionName) -> GlobalPosition? raise EventStoreError
  priv save_checkpoint_fn : async (ProjectionName, GlobalPosition) -> Unit raise EventStoreError
  priv projection_name : ProjectionName
  priv batch_size : BatchSize
  priv stream_type : StreamType?
  priv codec : EventCodec[E]
  priv handler : ProjectionHandler[E]
}

///|
/// Construct a `CatchUpRunner[E]` reading from `store`, tracking progress under `projection_name`
/// in `checkpoints`, decoding events with `codec` (and optional `upcaster`), and delivering ordered
/// batches of up to `batch_size` events to `handler`.
pub fn[E, ES : EventStore, CS : CheckpointStore] CatchUpRunner::CatchUpRunner(
  store~ : ES,
  checkpoints~ : CS,
  projection_name~ : ProjectionName,
  batch_size~ : BatchSize,
  codec~ : EventCodec[E],
  handler~ : ProjectionHandler[E],
  upcaster? : Upcaster,
  stream_type? : StreamType,
) -> CatchUpRunner[E] {
  let effective_codec = match upcaster {
    Some(u) => codec.with_upcaster(u)
    None => codec
  }
  CatchUpRunner::{
    read_all_fn: options => store.read_all(options~),
    load_checkpoint_fn: name => checkpoints.load(name),
    save_checkpoint_fn: (name, position) => checkpoints.save(name, position),
    projection_name,
    batch_size,
    stream_type,
    codec: effective_codec,
    handler,
  }
}

///|
/// Return the `ProjectionName` under which this runner loads and saves checkpoints.
pub fn[E] CatchUpRunner::projection_name(
  self : CatchUpRunner[E],
) -> ProjectionName {
  self.projection_name
}

///|
/// Return the maximum `BatchSize` read per global-log poll.
pub fn[E] CatchUpRunner::batch_size(self : CatchUpRunner[E]) -> BatchSize {
  self.batch_size
}

///|
/// Return the optional `StreamType` category filter applied to `EventStore::read_all`.
pub fn[E] CatchUpRunner::stream_type(self : CatchUpRunner[E]) -> StreamType? {
  self.stream_type
}

///|
fn[E] decode_event_batch(
  codec : EventCodec[E],
  raw_batch : ReadOnlyArray[StoredEvent[Payload]],
) -> ReadOnlyArray[StoredEvent[E]] raise EventStoreError {
  let decoded : Array[StoredEvent[E]] = Array(capacity=raw_batch.length())
  for raw in raw_batch {
    let event = codec.decode_stored(raw) catch {
      err => raise EventStoreError::CodecError(err)
    }
    decoded.push(event)
  }
  ReadOnlyArray::makei(decoded.length(), i => decoded[i])
}

///|
/// Process at most one batch of events strictly after the saved checkpoint in `CheckpointStore`.
///
/// Decodes the batch in `GlobalPosition` order, invokes `handler.handle`, and persists the batch's
/// last `GlobalPosition` only after the handler succeeds. If no new events exist, neither the
/// handler nor `CheckpointStore::save` is invoked.
pub async fn[E] CatchUpRunner::catch_up_once(
  self : CatchUpRunner[E],
) -> CatchUpSummary raise EventStoreError {
  let last_pos = (self.load_checkpoint_fn)(self.projection_name)
  let options = ReadAllOptions::default()
    .with_after_position(last_pos)
    .with_stream_type(self.stream_type)
    .with_batch_size(Some(self.batch_size))
  let raw_batch = (self.read_all_fn)(options)
  if raw_batch.is_empty() {
    return CatchUpSummary::{ events_processed: 0, last_position: last_pos, }
  }
  let decoded_batch = decode_event_batch(self.codec, raw_batch)
  self.handler.handle(decoded_batch)
  let batch_last_pos = decoded_batch[decoded_batch.length() - 1].global_position()
  (self.save_checkpoint_fn)(self.projection_name, batch_last_pos)
  CatchUpSummary::{
    events_processed: decoded_batch.length(),
    last_position: Some(batch_last_pos),
  }
}

///|
/// Process all currently available batches strictly after the saved checkpoint until the global log
/// returns fewer than `batch_size` events (or is empty).
///
/// Persists the checkpoint after each successful batch. If decoding or `handler.handle` fails on a
/// batch, the checkpoint remains at the last previously committed batch and the error propagates.
pub async fn[E] CatchUpRunner::catch_up_all(
  self : CatchUpRunner[E],
) -> CatchUpSummary raise EventStoreError {
  let mut last_pos = (self.load_checkpoint_fn)(self.projection_name)
  let mut total_processed = 0
  let page_limit = self.batch_size.to_int()
  for ;; {
    let options = ReadAllOptions::default()
      .with_after_position(last_pos)
      .with_stream_type(self.stream_type)
      .with_batch_size(Some(self.batch_size))
    let raw_batch = (self.read_all_fn)(options)
    if raw_batch.is_empty() {
      break
    }
    let decoded_batch = decode_event_batch(self.codec, raw_batch)
    self.handler.handle(decoded_batch)
    let batch_last_pos = decoded_batch[decoded_batch.length() - 1].global_position()
    (self.save_checkpoint_fn)(self.projection_name, batch_last_pos)
    last_pos = Some(batch_last_pos)
    total_processed += decoded_batch.length()
    if raw_batch.length() < page_limit {
      break
    }
  }
  CatchUpSummary::{
    events_processed: total_processed,
    last_position: last_pos,
  }
}
