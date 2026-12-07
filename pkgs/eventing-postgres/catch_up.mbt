///|
/// Immutable summary returned by `GapAwareCatchUp::catch_up_once` and `GapAwareCatchUp::catch_up_all`.
#derive(Eq, Debug)
pub struct GapCatchUpSummary {
  priv events_processed : Int32
  priv last_position : @eventing.GlobalPosition?
  priv status : @sql.CatchUpStatus
}

///|
/// Return the number of decoded events delivered to the `ProjectionHandler` during this catch-up
/// call (after any optional `StreamType` filter).
pub fn GapCatchUpSummary::events_processed(self : GapCatchUpSummary) -> Int32 {
  self.events_processed
}

///|
/// Return the last committed `@eventing.GlobalPosition` persisted to `CheckpointStore`, or `None`
/// if no checkpoint has been saved yet.
pub fn GapCatchUpSummary::last_position(
  self : GapCatchUpSummary,
) -> @eventing.GlobalPosition? {
  self.last_position
}

///|
/// Return the typed `@sql.CatchUpStatus` reported at the end of this catch-up call.
pub fn GapCatchUpSummary::status(
  self : GapCatchUpSummary,
) -> @sql.CatchUpStatus {
  self.status
}

///|
/// Query committed events strictly after `after_position` alongside PostgreSQL's exact transaction
/// snapshot bounds (`pg_snapshot_xmin`, `pg_snapshot_xmax`) in one single-roundtrip MVCC-consistent
/// SQL statement.
///
/// Intentionally reads across all streams without `stream_type` filtering so `SequenceGapTracker`
/// sees every committed `BIGSERIAL` `seq_id` and never waits on a false gap caused by an event
/// from another stream category.
async fn PgEventStore::read_all_with_snapshot(
  self : PgEventStore,
  after_position : @eventing.GlobalPosition?,
  limit : Int32,
) -> (
  ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  @sql.PgTxSnapshot,
) raise @eventing.EventStoreError {
  let params : Array[@moondb.Value] = []
  let where_clause = match after_position {
    Some(pos) => {
      params.push(@moondb.Value::Int64(pos.to_int64()))
      params.push(@moondb.Value::Int(limit))
      " WHERE e.seq_id > $1 ORDER BY e.seq_id ASC LIMIT $2"
    }
    None => {
      params.push(@moondb.Value::Int(limit))
      " ORDER BY e.seq_id ASC LIMIT $1"
    }
  }
  let sql = "WITH snap AS (" +
    "SELECT pg_snapshot_xmin(pg_current_snapshot())::text AS snap_xmin, " +
    "pg_snapshot_xmax(pg_current_snapshot())::text AS snap_xmax" +
    "), batch AS (" +
    self.select_events_prefix_sql() +
    where_clause +
    ") SELECT snap.snap_xmin, snap.snap_xmax, " +
    "b.seq_id, b.event_id, b.stream_id, b.stream_type, b.stream_version, " +
    "b.event_type, b.schema_version, b.payload_kind, b.data, b.data_binary, " +
    "b.content_type, b.correlation_id, b.causation_id, b.metadata, b.metadata_raw, " +
    "b.recorded_at_ms " +
    "FROM snap LEFT JOIN batch b ON TRUE ORDER BY b.seq_id ASC"
  let rows = self.pool.with_conn(conn => {
    conn.query(sql, params) catch {
      err => raise db_error_to_storage_error(err)
    }
  })
  if rows.is_empty() {
    raise @eventing.EventStoreError::StorageError(
      reason="pg_current_snapshot() query returned zero rows",
    )
  }
  let (xmin_text, xmax_text) = (rows[0].text(0), rows[0].text(1)) catch {
    err => raise db_error_to_storage_error(err)
  }
  let snapshot = @sql.PgTxSnapshot::parse(xmin_text~, xmax_text~) catch {
    err =>
      raise @eventing.EventStoreError::StorageError(
        reason="corrupt PostgreSQL transaction snapshot bounds: \{@debug.to_string(err)}",
      )
  }
  let events : Array[@eventing.StoredEvent[@eventing.Payload]] = Array(
    capacity=rows.length(),
  )
  for row in rows {
    let is_empty = row.is_null(2) catch {
      err => raise db_error_to_storage_error(err)
    }
    if !is_empty {
      events.push(decode_stored_event_row_at(row, 2))
    }
  }
  (ReadOnlyArray::from_array(events), snapshot)
}

///|
fn[E] decode_catch_up_batch(
  codec : @eventing.EventCodec[E],
  raw_batch : ReadOnlyArray[@eventing.StoredEvent[@eventing.Payload]],
  stream_type : @eventing.StreamType?,
) -> ReadOnlyArray[@eventing.StoredEvent[E]] raise @eventing.EventStoreError {
  let decoded : Array[@eventing.StoredEvent[E]] = Array(
    capacity=raw_batch.length(),
  )
  for raw in raw_batch {
    let matches_filter = match stream_type {
      None => true
      Some(expected_type) => raw.stream_type() == Some(expected_type)
    }
    if matches_filter {
      let event = codec.decode_stored(raw) catch {
        err => raise @eventing.EventStoreError::CodecError(err)
      }
      decoded.push(event)
    }
  }
  ReadOnlyArray::from_array(decoded)
}

///|
/// Sequence-gap-aware PostgreSQL catch-up projection coordinator combining snapshot-consistent
/// global reads (`read_all` + `pg_current_snapshot()`), the pure `@sql.SequenceGapTracker` state
/// machine, and any Phase 1 `@eventing.CheckpointStore`.
///
/// Delivers only contiguous committed `BIGSERIAL` prefixes immediately, holds the durable
/// checkpoint before any unresolved gap while `pg_snapshot_xmin < observed_xmax` (emitting
/// `CatchUpStatus::WaitingForActiveWriters` once elapsed time reaches
/// `GapPolicy::stall_warning_threshold` without ever skipping an active writer), and skips a
/// permanent rolled-back gap only after `pg_snapshot_xmin >= observed_xmax` proves transaction
/// completion.
pub struct GapAwareCatchUp[E] {
  priv store : PgEventStore
  priv load_checkpoint_fn : async (@eventing.ProjectionName) -> @eventing.GlobalPosition? raise @eventing.EventStoreError
  priv save_checkpoint_fn : async (
    @eventing.ProjectionName,
    @eventing.GlobalPosition,
  ) -> Unit raise @eventing.EventStoreError
  priv projection_name : @eventing.ProjectionName
  priv batch_size : @eventing.BatchSize
  priv policy : @sql.GapPolicy
  priv stream_type : @eventing.StreamType?
  priv codec : @eventing.EventCodec[E]
  priv handler : @eventing.ProjectionHandler[E]
  priv mut tracker : @sql.SequenceGapTracker
  priv mut initialized : Bool
}

///|
/// Construct a `GapAwareCatchUp[E]` reading from `store`, tracking checkpoints in `checkpoints`
/// under `projection_name`, decoding events via `codec` (and optional `upcaster`), delivering
/// ordered batches to `handler`, and governing gap retention with `policy` and `clock` (defaulting
/// to `store.config().clock()`).
pub fn[E, CS : @eventing.CheckpointStore] GapAwareCatchUp::GapAwareCatchUp(
  store~ : PgEventStore,
  checkpoints~ : CS,
  projection_name~ : @eventing.ProjectionName,
  batch_size~ : @eventing.BatchSize,
  codec~ : @eventing.EventCodec[E],
  handler~ : @eventing.ProjectionHandler[E],
  policy~ : @sql.GapPolicy = @sql.GapPolicy::default(),
  clock? : @eventing.Clock,
  upcaster? : @eventing.Upcaster,
  stream_type? : @eventing.StreamType,
) -> GapAwareCatchUp[E] {
  let effective_codec = match upcaster {
    Some(u) => codec.with_upcaster(u)
    None => codec
  }
  let effective_clock = match clock {
    Some(c) => c
    None => store.config().clock()
  }
  GapAwareCatchUp::{
    store,
    load_checkpoint_fn: name => checkpoints.load(name),
    save_checkpoint_fn: (name, position) => checkpoints.save(name, position),
    projection_name,
    batch_size,
    policy,
    stream_type,
    codec: effective_codec,
    handler,
    tracker: @sql.SequenceGapTracker(clock=effective_clock, policy~),
    initialized: false,
  }
}

///|
/// Return the validated `@eventing.ProjectionName` of this catch-up runner.
pub fn[E] GapAwareCatchUp::projection_name(
  self : GapAwareCatchUp[E],
) -> @eventing.ProjectionName {
  self.projection_name
}

///|
/// Return the configured maximum `@eventing.BatchSize` per poll step.
pub fn[E] GapAwareCatchUp::batch_size(
  self : GapAwareCatchUp[E],
) -> @eventing.BatchSize {
  self.batch_size
}

///|
/// Return the configured `@sql.GapPolicy`.
pub fn[E] GapAwareCatchUp::policy(self : GapAwareCatchUp[E]) -> @sql.GapPolicy {
  self.policy
}

///|
/// Return the optional `@eventing.StreamType` filter applied before delivering events to the
/// handler.
pub fn[E] GapAwareCatchUp::stream_type(
  self : GapAwareCatchUp[E],
) -> @eventing.StreamType? {
  self.stream_type
}

///|
/// Return the currently tracked `@sql.PendingGap`, if this runner is pausing before an unresolved
/// `BIGSERIAL` sequence gap.
pub fn[E] GapAwareCatchUp::pending_gap(
  self : GapAwareCatchUp[E],
) -> @sql.PendingGap? {
  self.tracker.pending_gap()
}

///|
/// Return the last checkpoint watermark currently held in this runner's `SequenceGapTracker`.
pub fn[E] GapAwareCatchUp::last_checkpoint(
  self : GapAwareCatchUp[E],
) -> @eventing.GlobalPosition? {
  self.tracker.last_checkpoint()
}

///|
/// Execute one snapshot-consistent catch-up poll step.
///
/// Synchronizes with `CheckpointStore`, queries up to `min(batch_size, policy.max_gap_span)`
/// events together with `pg_current_snapshot()`, evaluates `SequenceGapTracker::advance`, delivers
/// any contiguous matching events to `handler`, and persists the new checkpoint only after the
/// handler succeeds. If decoding, handler execution, or checkpoint persistence fails, internal
/// tracker state stays unchanged so the next poll retries cleanly.
pub async fn[E] GapAwareCatchUp::catch_up_once(
  self : GapAwareCatchUp[E],
) -> GapCatchUpSummary raise @eventing.EventStoreError {
  let stored_checkpoint = (self.load_checkpoint_fn)(self.projection_name)
  if !self.initialized || stored_checkpoint != self.tracker.last_checkpoint() {
    self.tracker = self.tracker.with_checkpoint(stored_checkpoint)
    self.initialized = true
  }
  let batch_cap = self.batch_size.to_int()
  let span_cap = self.policy.max_gap_span().to_int()
  let fetch_limit = if batch_cap < span_cap { batch_cap } else { span_cap }
  let (raw_events, snapshot) = self.store.read_all_with_snapshot(
    self.tracker.last_checkpoint(),
    fetch_limit,
  )
  let (next_tracker, step) = self.tracker.advance(raw_events, snapshot)
  let deliverable = step.deliverable()
  let mut processed_count = 0
  if !deliverable.is_empty() {
    let decoded = decode_catch_up_batch(
      self.codec,
      deliverable,
      self.stream_type,
    )
    if !decoded.is_empty() {
      self.handler.handle(decoded)
      processed_count = decoded.length()
    }
  }
  if step.next_checkpoint() is Some(new_pos) &&
    step.next_checkpoint() != self.tracker.last_checkpoint() {
    (self.save_checkpoint_fn)(self.projection_name, new_pos)
  }
  self.tracker = next_tracker
  GapCatchUpSummary::{
    events_processed: processed_count,
    last_position: next_tracker.last_checkpoint(),
    status: step.status(),
  }
}

///|
/// Repeatedly execute `catch_up_once` until the runner is `CaughtUp` or paused at an active gap
/// (`HoldingGap` or `WaitingForActiveWriters`), returning the aggregate delivered event count,
/// final checkpoint position, and terminal `@sql.CatchUpStatus`.
pub async fn[E] GapAwareCatchUp::catch_up_all(
  self : GapAwareCatchUp[E],
) -> GapCatchUpSummary raise @eventing.EventStoreError {
  let mut total_processed = 0
  for ;; {
    let step = self.catch_up_once()
    total_processed += step.events_processed
    match step.status {
      @sql.CatchUpStatus::Delivered
      | @sql.CatchUpStatus::AdvancedPastPermanentGap(_) => continue
      @sql.CatchUpStatus::CaughtUp
      | @sql.CatchUpStatus::HoldingGap(..)
      | @sql.CatchUpStatus::WaitingForActiveWriters(..) =>
        return GapCatchUpSummary::{
          events_processed: total_processed,
          last_position: step.last_position,
          status: step.status,
        }
    }
  }
}
