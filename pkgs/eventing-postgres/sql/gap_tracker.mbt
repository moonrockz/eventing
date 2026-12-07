///|
/// Parse failure raised when constructing PostgreSQL transaction ID (`PgXid8`) or snapshot
/// (`PgTxSnapshot`) domain values.
#derive(Eq, Debug)
pub suberror PgSnapshotError {
  /// The supplied `xid8` string is empty.
  EmptyXid(input~ : String)
  /// The supplied `xid8` text is not a valid unsigned 64-bit decimal integer (non-digit,
  /// whitespace, sign, or overflow).
  InvalidXid(input~ : String)
  /// A PostgreSQL `xid8` value must be strictly positive (`>= 1`).
  ZeroXid
  /// A PostgreSQL transaction snapshot cannot have `xmin > xmax`.
  XminExceedsXmax(xmin~ : PgXid8, xmax~ : PgXid8)
}

///|
/// Validated strictly positive PostgreSQL 64-bit full transaction identifier (`xid8`, `>= 1`).
#derive(Eq, Compare, Hash, Debug)
pub struct PgXid8 {
  priv value : UInt64
}

///|
/// Parse a strictly positive `UInt64` (`>= 1`) into a `PgXid8`.
///
/// Rejects `0UL` with `PgSnapshotError::ZeroXid`.
pub fn PgXid8::PgXid8(value : UInt64) -> PgXid8 raise PgSnapshotError {
  if value == 0UL {
    raise PgSnapshotError::ZeroXid
  }
  PgXid8::{ value, }
}

///|
/// Parse the decimal text returned by `pg_snapshot_xmin(...)::text` or
/// `pg_snapshot_xmax(...)::text` into a validated `PgXid8`.
///
/// Rejects empty strings, whitespace, signs, non-digits, `0`, and values exceeding `UInt64::MAX`.
pub fn PgXid8::parse(text : String) -> PgXid8 raise PgSnapshotError {
  if text.is_empty() {
    raise PgSnapshotError::EmptyXid(input=text)
  }
  let max_u64 : UInt64 = 18446744073709551615UL
  let mut acc : UInt64 = 0UL
  for c in text {
    let code = c.to_int()
    if code < 48 || code > 57 {
      raise PgSnapshotError::InvalidXid(input=text)
    }
    let digit = (code - 48).to_uint64()
    if acc > (max_u64 - digit) / 10UL {
      raise PgSnapshotError::InvalidXid(input=text)
    }
    acc = acc * 10UL + digit
  }
  if acc == 0UL {
    raise PgSnapshotError::ZeroXid
  }
  PgXid8::{ value: acc, }
}

///|
/// Return the underlying unsigned 64-bit `xid8` value.
pub fn PgXid8::to_uint64(self : PgXid8) -> UInt64 {
  self.value
}

///|
pub impl Show for PgXid8 with fn output(self, logger) {
  logger.write_string(self.value.to_string())
}

///|
/// Immutable PostgreSQL transaction snapshot bounds `(xmin, xmax)` captured via
/// `pg_snapshot_xmin(pg_current_snapshot())` and `pg_snapshot_xmax(pg_current_snapshot())`.
///
/// Enforces the PostgreSQL invariant `xmin <= xmax` at construction time.
#derive(Eq, Debug)
pub struct PgTxSnapshot {
  priv xmin : PgXid8
  priv xmax : PgXid8
}

///|
/// Construct a validated `PgTxSnapshot` enforcing `xmin <= xmax`.
///
/// Raises `PgSnapshotError::XminExceedsXmax` if `xmin > xmax`.
pub fn PgTxSnapshot::PgTxSnapshot(
  xmin~ : PgXid8,
  xmax~ : PgXid8,
) -> PgTxSnapshot raise PgSnapshotError {
  if xmin > xmax {
    raise PgSnapshotError::XminExceedsXmax(xmin~, xmax~)
  }
  PgTxSnapshot::{ xmin, xmax, }
}

///|
/// Parse decimal `xmin` and `xmax` strings returned by PostgreSQL into a validated `PgTxSnapshot`.
pub fn PgTxSnapshot::parse(
  xmin_text~ : String,
  xmax_text~ : String,
) -> PgTxSnapshot raise PgSnapshotError {
  let xmin = PgXid8::parse(xmin_text)
  let xmax = PgXid8::parse(xmax_text)
  PgTxSnapshot::PgTxSnapshot(xmin~, xmax~)
}

///|
/// Return the earliest still-active transaction ID (`xmin`). Every transaction with `xid8 < xmin`
/// has completed (committed or rolled back) and is visible in this snapshot.
pub fn PgTxSnapshot::xmin(self : PgTxSnapshot) -> PgXid8 {
  self.xmin
}

///|
/// Return the first unassigned transaction ID (`xmax`) at snapshot time.
pub fn PgTxSnapshot::xmax(self : PgTxSnapshot) -> PgXid8 {
  self.xmax
}

///|
/// Return whether this snapshot proves that every transaction active when `observed_xmax` was
/// captured (`xid8 < observed_xmax`) has terminated (`self.xmin >= observed_xmax`).
pub fn PgTxSnapshot::proves_completed(
  self : PgTxSnapshot,
  observed_xmax : PgXid8,
) -> Bool {
  self.xmin >= observed_xmax
}

///|
/// Immutable record of an unresolved `BIGSERIAL` sequence gap observed during catch-up.
///
/// Retains the original `observed_at` timestamp (from the injected `@eventing.Clock`) and the
/// original `observed_xmax` snapshot upper bound so subsequent polls can report stall warnings
/// without ever skipping the gap before `pg_snapshot_xmin >= observed_xmax`.
#derive(Eq, Debug)
pub struct PendingGap {
  priv missing_from : @eventing.GlobalPosition
  priv observed_at : @eventing.Timestamp
  priv observed_xmax : PgXid8
}

///|
/// Construct an immutable `PendingGap`.
pub fn PendingGap::PendingGap(
  missing_from~ : @eventing.GlobalPosition,
  observed_at~ : @eventing.Timestamp,
  observed_xmax~ : PgXid8,
) -> PendingGap {
  PendingGap::{ missing_from, observed_at, observed_xmax, }
}

///|
/// Return the first missing `@eventing.GlobalPosition` where the gap begins.
pub fn PendingGap::missing_from(self : PendingGap) -> @eventing.GlobalPosition {
  self.missing_from
}

///|
/// Return the `@eventing.Timestamp` captured when this gap was first observed.
pub fn PendingGap::observed_at(self : PendingGap) -> @eventing.Timestamp {
  self.observed_at
}

///|
/// Return the `pg_snapshot_xmax` captured when this gap was first observed.
pub fn PendingGap::observed_xmax(self : PendingGap) -> PgXid8 {
  self.observed_xmax
}

///|
/// Inclusive range of permanently rolled-back `BIGSERIAL` positions skipped after PostgreSQL
/// snapshot bounds (`pg_snapshot_xmin >= observed_xmax`) proved transaction completion.
#derive(Eq, Debug)
pub struct SkippedGap {
  priv from : @eventing.GlobalPosition
  priv through : @eventing.GlobalPosition
}

///|
/// Return the first permanently skipped `@eventing.GlobalPosition` (inclusive).
pub fn SkippedGap::from(self : SkippedGap) -> @eventing.GlobalPosition {
  self.from
}

///|
/// Return the last permanently skipped `@eventing.GlobalPosition` (inclusive).
pub fn SkippedGap::through(self : SkippedGap) -> @eventing.GlobalPosition {
  self.through
}

///|
/// Typed status produced by each `SequenceGapTracker::advance` catch-up step.
#derive(Eq, Debug)
pub(all) enum CatchUpStatus {
  /// No unseen committed events exist beyond the current checkpoint.
  CaughtUp
  /// Delivered a contiguous prefix of committed events without skipping any gap.
  Delivered
  /// Delivered committed events after `pg_snapshot_xmin >= observed_xmax` proved an earlier
  /// sequence gap was permanently rolled back.
  AdvancedPastPermanentGap(skipped~ : SkippedGap)
  /// Paused before an unresolved sequence gap while `xmin < observed_xmax` (or on initial gap
  /// observation) and elapsed time is below `GapPolicy::stall_warning_threshold`.
  HoldingGap(missing_from~ : @eventing.GlobalPosition, observed_xmax~ : PgXid8)
  /// Paused before an unresolved sequence gap while `xmin < observed_xmax` for at least
  /// `GapPolicy::stall_warning_threshold`. Emitted strictly for observability; never skips an
  /// active writer.
  WaitingForActiveWriters(
    missing_from~ : @eventing.GlobalPosition,
    elapsed_ms~ : DurationMillis,
  )
}

///|
/// Immutable outcome of a single pure `SequenceGapTracker::advance` transition.
#derive(Eq, Debug)
pub struct GapStepResult[E] {
  priv deliverable : ReadOnlyArray[@eventing.StoredEvent[E]]
  priv next_checkpoint : @eventing.GlobalPosition?
  priv pending_gap : PendingGap?
  priv status : CatchUpStatus
}

///|
/// Return the strictly ordered, contiguous batch of events ready for delivery in this step.
pub fn[E] GapStepResult::deliverable(
  self : GapStepResult[E],
) -> ReadOnlyArray[@eventing.StoredEvent[E]] {
  self.deliverable
}

///|
/// Return the resulting checkpoint watermark after applying this step (unchanged when holding a
/// gap or caught up).
pub fn[E] GapStepResult::next_checkpoint(
  self : GapStepResult[E],
) -> @eventing.GlobalPosition? {
  self.next_checkpoint
}

///|
/// Return the active `PendingGap` tracked after this step, if any.
pub fn[E] GapStepResult::pending_gap(self : GapStepResult[E]) -> PendingGap? {
  self.pending_gap
}

///|
/// Return the typed `CatchUpStatus` for this step.
pub fn[E] GapStepResult::status(self : GapStepResult[E]) -> CatchUpStatus {
  self.status
}

///|
/// Pure four-target sequence-gap watermark state machine for PostgreSQL `BIGSERIAL` catch-up
/// projections.
///
/// Delivers contiguous prefixes immediately, holds the checkpoint before any observed `seq_id`
/// gap, emits `CatchUpStatus::WaitingForActiveWriters` once elapsed time from the injected
/// `@eventing.Clock` reaches `GapPolicy::stall_warning_threshold`, and advances past a permanent
/// rolled-back gap ONLY once `PgTxSnapshot::proves_completed(pending_gap.observed_xmax)`
/// (`xmin >= observed_xmax`) proves every transaction active at gap detection has finished.
///
/// Every transition returns a new immutable `SequenceGapTracker` leaving the receiver unchanged.
pub struct SequenceGapTracker {
  priv policy : GapPolicy
  priv clock : @eventing.Clock
  priv last_checkpoint : @eventing.GlobalPosition?
  priv pending_gap : PendingGap?
}

///|
/// Construct an immutable `SequenceGapTracker` with an explicit `@eventing.Clock`, `GapPolicy`,
/// and optional initial `last_checkpoint`.
pub fn SequenceGapTracker::SequenceGapTracker(
  clock~ : @eventing.Clock,
  policy~ : GapPolicy = GapPolicy::default(),
  last_checkpoint~ : @eventing.GlobalPosition? = None,
) -> SequenceGapTracker {
  SequenceGapTracker::{ policy, clock, last_checkpoint, pending_gap: None, }
}

///|
/// Return the configured `GapPolicy`.
pub fn SequenceGapTracker::policy(self : SequenceGapTracker) -> GapPolicy {
  self.policy
}

///|
/// Return the last committed checkpoint position tracked by `self`, or `None` before the first
/// delivered event.
pub fn SequenceGapTracker::last_checkpoint(
  self : SequenceGapTracker,
) -> @eventing.GlobalPosition? {
  self.last_checkpoint
}

///|
/// Return the next expected contiguous `@eventing.GlobalPosition` (`last_checkpoint + 1`, or
/// `GlobalPosition::first()` when `last_checkpoint` is `None`), or `None` if `last_checkpoint`
/// is already `Int64::MAX`.
pub fn SequenceGapTracker::expected_next(
  self : SequenceGapTracker,
) -> @eventing.GlobalPosition? {
  match self.last_checkpoint {
    None => Some(@eventing.GlobalPosition::first())
    Some(pos) => Some(pos.next()) catch { _ => None }
  }
}

///|
/// Return the currently tracked `PendingGap`, if any.
pub fn SequenceGapTracker::pending_gap(
  self : SequenceGapTracker,
) -> PendingGap? {
  self.pending_gap
}

///|
/// Return a new `SequenceGapTracker` synchronized to `checkpoint`, leaving `self` unchanged.
///
/// Clears any `PendingGap` if `checkpoint` differs from `self.last_checkpoint` because the
/// external watermark moved.
pub fn SequenceGapTracker::with_checkpoint(
  self : SequenceGapTracker,
  checkpoint : @eventing.GlobalPosition?,
) -> SequenceGapTracker {
  if checkpoint == self.last_checkpoint {
    self
  } else {
    SequenceGapTracker::{
      policy: self.policy,
      clock: self.clock,
      last_checkpoint: checkpoint,
      pending_gap: None,
    }
  }
}

///|
fn saturating_elapsed_millis(
  observed_at : @eventing.Timestamp,
  now : @eventing.Timestamp,
) -> Int64 {
  let start_ms = observed_at.epoch_millis()
  let now_ms = now.epoch_millis()
  if now_ms <= start_ms {
    0L
  } else {
    now_ms - start_ms
  }
}

///|
fn status_for_retained_gap(
  gap : PendingGap,
  now : @eventing.Timestamp,
  policy : GapPolicy,
) -> CatchUpStatus {
  let elapsed_raw = saturating_elapsed_millis(gap.observed_at, now)
  if elapsed_raw >= policy.stall_warning_threshold().millis() {
    // Guaranteed >= stall_warning_threshold >= 1, so DurationMillis construction cannot fail.
    let elapsed_ms = try! DurationMillis(elapsed_raw)
    CatchUpStatus::WaitingForActiveWriters(
      missing_from=gap.missing_from,
      elapsed_ms~,
    )
  } else {
    CatchUpStatus::HoldingGap(
      missing_from=gap.missing_from,
      observed_xmax=gap.observed_xmax,
    )
  }
}

///|
/// Collect the maximal contiguous run starting at `events[start_idx]` whose first event is at
/// `start_pos`. Returns `(deliverable, new_checkpoint, next_pending_gap)` where `next_pending_gap`
/// is populated if a later visible event in `events` reveals a trailing gap immediately after the
/// contiguous run.
fn[E] collect_contiguous_run(
  events : ReadOnlyArray[@eventing.StoredEvent[E]],
  start_idx : Int32,
  start_pos : @eventing.GlobalPosition,
  now : @eventing.Timestamp,
  snapshot : PgTxSnapshot,
) -> (
  ReadOnlyArray[@eventing.StoredEvent[E]],
  @eventing.GlobalPosition,
  PendingGap?,
) {
  let deliverable : Array[@eventing.StoredEvent[E]] = []
  let mut cursor : @eventing.GlobalPosition? = Some(start_pos)
  let mut last_delivered = start_pos
  let mut trailing_gap : PendingGap? = None
  for i in start_idx..<events.length() {
    let ev = events[i]
    match cursor {
      Some(expected) => {
        let pos = ev.global_position()
        if pos == expected {
          deliverable.push(ev)
          last_delivered = pos
          cursor = Some(pos.next()) catch { _ => None }
        } else if pos > expected {
          trailing_gap = Some(PendingGap::{
            missing_from: expected,
            observed_at: now,
            observed_xmax: snapshot.xmax,
          })
          break
        } else {
          // Non-ascending or duplicate position in synthetic caller input: stop cleanly.
          break
        }
      }
      None => break
    }
  }
  (ReadOnlyArray::from_array(deliverable), last_delivered, trailing_gap)
}

///|
/// Evaluate one snapshot-consistent batch of `events` (ordered by ascending `GlobalPosition`)
/// alongside its PostgreSQL transaction `snapshot`, returning the next immutable
/// `SequenceGapTracker` and the typed `GapStepResult[E]`.
///
/// Rules enforced:
/// 1. Events at or below `last_checkpoint` are ignored.
/// 2. When the first unseen event equals `expected_next`, the maximal contiguous prefix is
///    delivered immediately, advancing `last_checkpoint` and clearing any prior `PendingGap`
///    (while recording a new `PendingGap` if a trailing gap is visible in the same batch).
/// 3. When the first unseen event is strictly greater than `expected_next`:
///    - On first observation (`pending_gap == None`), records `PendingGap` with `clock.now()` and
///      `snapshot.xmax()` and holds `last_checkpoint`.
///    - On subsequent observations while `snapshot.xmin() < pending_gap.observed_xmax()`, retains
///      `pending_gap` unchanged (never skipping on elapsed time alone) and emits
///      `WaitingForActiveWriters` once elapsed time reaches `policy.stall_warning_threshold()`.
///    - Once `snapshot.xmin() >= pending_gap.observed_xmax()` proves every writer active at gap
///      detection has finished, skips the permanent rolled-back gap and delivers the contiguous
///      run starting at the first visible position.
pub fn[E] SequenceGapTracker::advance(
  self : SequenceGapTracker,
  events : ReadOnlyArray[@eventing.StoredEvent[E]],
  snapshot : PgTxSnapshot,
) -> (SequenceGapTracker, GapStepResult[E]) {
  let expected_next = match self.expected_next() {
    Some(pos) => pos
    None =>
      return (
        self,
        GapStepResult::{
          deliverable: [],
          next_checkpoint: self.last_checkpoint,
          pending_gap: None,
          status: CatchUpStatus::CaughtUp,
        },
      )
  }
  let now = self.clock.now()
  let mut first_unseen_idx : Int32? = None
  for i in 0..<events.length() {
    if events[i].global_position() >= expected_next {
      first_unseen_idx = Some(i)
      break
    }
  }
  match first_unseen_idx {
    None =>
      match self.pending_gap {
        None =>
          (
            self,
            GapStepResult::{
              deliverable: [],
              next_checkpoint: self.last_checkpoint,
              pending_gap: None,
              status: CatchUpStatus::CaughtUp,
            },
          )
        Some(gap) =>
          if snapshot.proves_completed(gap.observed_xmax) {
            let next_tracker = SequenceGapTracker::{
              policy: self.policy,
              clock: self.clock,
              last_checkpoint: self.last_checkpoint,
              pending_gap: None,
            }
            (
              next_tracker,
              GapStepResult::{
                deliverable: [],
                next_checkpoint: self.last_checkpoint,
                pending_gap: None,
                status: CatchUpStatus::CaughtUp,
              },
            )
          } else {
            let status = status_for_retained_gap(gap, now, self.policy)
            (
              self,
              GapStepResult::{
                deliverable: [],
                next_checkpoint: self.last_checkpoint,
                pending_gap: Some(gap),
                status,
              },
            )
          }
      }
    Some(start_idx) => {
      let first_pos = events[start_idx].global_position()
      if first_pos == expected_next {
        let (deliverable, last_delivered, trailing_gap) = collect_contiguous_run(
          events, start_idx, expected_next, now, snapshot,
        )
        let next_checkpoint = Some(last_delivered)
        let next_tracker = SequenceGapTracker::{
          policy: self.policy,
          clock: self.clock,
          last_checkpoint: next_checkpoint,
          pending_gap: trailing_gap,
        }
        (
          next_tracker,
          GapStepResult::{
            deliverable,
            next_checkpoint,
            pending_gap: trailing_gap,
            status: CatchUpStatus::Delivered,
          },
        )
      } else {
        // first_pos > expected_next: gap observed at expected_next.
        match self.pending_gap {
          None => {
            let gap = PendingGap::{
              missing_from: expected_next,
              observed_at: now,
              observed_xmax: snapshot.xmax,
            }
            let next_tracker = SequenceGapTracker::{
              policy: self.policy,
              clock: self.clock,
              last_checkpoint: self.last_checkpoint,
              pending_gap: Some(gap),
            }
            (
              next_tracker,
              GapStepResult::{
                deliverable: [],
                next_checkpoint: self.last_checkpoint,
                pending_gap: Some(gap),
                status: CatchUpStatus::HoldingGap(
                  missing_from=expected_next,
                  observed_xmax=snapshot.xmax,
                ),
              },
            )
          }
          Some(existing_gap) => {
            let gap = if existing_gap.missing_from == expected_next {
              existing_gap
            } else {
              PendingGap::{
                missing_from: expected_next,
                observed_at: now,
                observed_xmax: snapshot.xmax,
              }
            }
            if snapshot.proves_completed(gap.observed_xmax) {
              // first_pos > expected_next >= 1, so first_pos - 1 >= expected_next >= 1.
              let skipped_through = try! @eventing.GlobalPosition(
                first_pos.to_int64() - 1L,
              )
              let skipped = SkippedGap::{
                from: expected_next,
                through: skipped_through,
              }
              let (deliverable, last_delivered, trailing_gap) = collect_contiguous_run(
                events, start_idx, first_pos, now, snapshot,
              )
              let next_checkpoint = Some(last_delivered)
              let next_tracker = SequenceGapTracker::{
                policy: self.policy,
                clock: self.clock,
                last_checkpoint: next_checkpoint,
                pending_gap: trailing_gap,
              }
              (
                next_tracker,
                GapStepResult::{
                  deliverable,
                  next_checkpoint,
                  pending_gap: trailing_gap,
                  status: CatchUpStatus::AdvancedPastPermanentGap(skipped~),
                },
              )
            } else {
              let next_tracker = SequenceGapTracker::{
                policy: self.policy,
                clock: self.clock,
                last_checkpoint: self.last_checkpoint,
                pending_gap: Some(gap),
              }
              let status = status_for_retained_gap(gap, now, self.policy)
              (
                next_tracker,
                GapStepResult::{
                  deliverable: [],
                  next_checkpoint: self.last_checkpoint,
                  pending_gap: Some(gap),
                  status,
                },
              )
            }
          }
        }
      }
    }
  }
}
