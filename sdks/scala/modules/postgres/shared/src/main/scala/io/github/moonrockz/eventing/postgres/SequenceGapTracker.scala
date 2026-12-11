package io.github.moonrockz.eventing.postgres

import io.github.moonrockz.eventing.*

import scala.collection.mutable.ArrayBuffer

/** Pure immutable PostgreSQL sequence-gap tracker mirroring
  * `pkgs/eventing-postgres/sql/gap_tracker.mbt`.
  *
  * Never skips a missing global position based on elapsed time alone; a gap is only marked
  * permanent once a subsequent snapshot proves `snapshot.xmin >= pendingGap.observedXmax`.
  */
final class SequenceGapTracker private (
    val clock: Clock,
    val policy: GapPolicy,
    val lastCheckpoint: Option[GlobalPosition],
    val pendingGap: Option[PendingGap]
):
  def expectedNext: Option[GlobalPosition] = lastCheckpoint match
    case None => Some(GlobalPosition.first)
    case Some(cp) => cp.next.toOption

  def withCheckpoint(nextCheckpoint: Option[GlobalPosition]): SequenceGapTracker =
    new SequenceGapTracker(clock, policy, nextCheckpoint, None)

  def advance[E](
      events: Vector[StoredEvent[E]],
      snapshot: PgTxSnapshot
  ): (SequenceGapTracker, GapStepResult[E]) =
    expectedNext match
      case None =>
        (
          this,
          GapStepResult(
            deliverable = Vector.empty,
            nextCheckpoint = lastCheckpoint,
            pendingGap = None,
            status = CatchUpStatus.CaughtUp
          )
        )
      case Some(expected) =>
        val now = clock.now()
        var firstUnseenIdx = -1
        var i = 0
        while i < events.length && firstUnseenIdx < 0 do
          if events(i).globalPosition.toLong >= expected.toLong then firstUnseenIdx = i
          i += 1

        if firstUnseenIdx < 0 then
          pendingGap match
            case None =>
              (
                this,
                GapStepResult(Vector.empty, lastCheckpoint, None, CatchUpStatus.CaughtUp)
              )
            case Some(gap) =>
              if snapshot.provesCompleted(gap.observedXmax) then
                val nextTracker = new SequenceGapTracker(clock, policy, lastCheckpoint, None)
                (
                  nextTracker,
                  GapStepResult(Vector.empty, lastCheckpoint, None, CatchUpStatus.CaughtUp)
                )
              else
                val status = statusForRetainedGap(gap, now, policy)
                (this, GapStepResult(Vector.empty, lastCheckpoint, Some(gap), status))
        else
          val firstPos = events(firstUnseenIdx).globalPosition
          if firstPos == expected then
            val (deliverable, lastDelivered, trailingGap) =
              collectContiguousRun(events, firstUnseenIdx, expected, now, snapshot)
            val nextCp = Some(lastDelivered)
            val nextTracker = new SequenceGapTracker(clock, policy, nextCp, trailingGap)
            (
              nextTracker,
              GapStepResult(deliverable, nextCp, trailingGap, CatchUpStatus.Delivered)
            )
          else
            pendingGap match
              case None =>
                val gap = PendingGap(expected, now, snapshot.xmax)
                val nextTracker = new SequenceGapTracker(clock, policy, lastCheckpoint, Some(gap))
                (
                  nextTracker,
                  GapStepResult(
                    Vector.empty,
                    lastCheckpoint,
                    Some(gap),
                    CatchUpStatus.HoldingGap(expected, snapshot.xmax)
                  )
                )
              case Some(existingGap) =>
                val gap =
                  if existingGap.missingFrom == expected then existingGap
                  else PendingGap(expected, now, snapshot.xmax)
                if snapshot.provesCompleted(gap.observedXmax) then
                  val skippedThrough = GlobalPosition(firstPos.toLong - 1L).toOption.get
                  val skipped = SkippedGap(expected, skippedThrough)
                  val (deliverable, lastDelivered, trailingGap) =
                    collectContiguousRun(events, firstUnseenIdx, firstPos, now, snapshot)
                  val nextCp = Some(lastDelivered)
                  val nextTracker = new SequenceGapTracker(clock, policy, nextCp, trailingGap)
                  (
                    nextTracker,
                    GapStepResult(
                      deliverable,
                      nextCp,
                      trailingGap,
                      CatchUpStatus.AdvancedPastPermanentGap(skipped)
                    )
                  )
                else
                  val nextTracker =
                    new SequenceGapTracker(clock, policy, lastCheckpoint, Some(gap))
                  val status = statusForRetainedGap(gap, now, policy)
                  (nextTracker, GapStepResult(Vector.empty, lastCheckpoint, Some(gap), status))

  private def saturatingElapsedMillis(start: Timestamp, now: Timestamp): Long =
    val s = start.epochMillis
    val n = now.epochMillis
    if n <= s then 0L else n - s

  private def statusForRetainedGap(
      gap: PendingGap,
      now: Timestamp,
      policy: GapPolicy
  ): CatchUpStatus =
    val elapsedRaw = saturatingElapsedMillis(gap.observedAt, now)
    if elapsedRaw >= policy.stallWarningThreshold.millis then
      CatchUpStatus.WaitingForActiveWriters(
        gap.missingFrom,
        DurationMillis.unsafe(elapsedRaw)
      )
    else CatchUpStatus.HoldingGap(gap.missingFrom, gap.observedXmax)

  private def collectContiguousRun[E](
      events: Vector[StoredEvent[E]],
      startIdx: Int,
      startPos: GlobalPosition,
      now: Timestamp,
      snapshot: PgTxSnapshot
  ): (Vector[StoredEvent[E]], GlobalPosition, Option[PendingGap]) =
    val deliverable = ArrayBuffer.empty[StoredEvent[E]]
    var cursor: Option[GlobalPosition] = Some(startPos)
    var lastDelivered = startPos
    var trailingGap: Option[PendingGap] = None
    var i = startIdx
    var stop = false
    while i < events.length && !stop do
      val ev = events(i)
      cursor match
        case Some(expected) =>
          val pos = ev.globalPosition
          if pos == expected then
            deliverable += ev
            lastDelivered = pos
            cursor = pos.next.toOption
          else if pos.toLong > expected.toLong then
            trailingGap = Some(PendingGap(expected, now, snapshot.xmax))
            stop = true
          else stop = true
        case None => stop = true
      i += 1
    (deliverable.toVector, lastDelivered, trailingGap)

object SequenceGapTracker:
  def apply(
      clock: Clock,
      policy: GapPolicy = GapPolicy.default,
      lastCheckpoint: Option[GlobalPosition] = None
  ): SequenceGapTracker =
    new SequenceGapTracker(clock, policy, lastCheckpoint, None)
