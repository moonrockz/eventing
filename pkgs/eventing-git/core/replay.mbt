///|
/// Only the application can permit replay across a changed base.
pub(all) enum Decision {
  AcceptReplay
  RejectReplay
}

///|
/// Reason a pending batch must remain local.
#derive(Eq, Debug)
pub(all) enum Block {
  Incompatible
  Capacity
  Identity(String)
  Dependency(BatchId)
}

///|
/// Preserve both the original base and the current tip for resolution.
#derive(Eq, Debug)
pub struct Conflict {
  proposal : Batch
  observed : Prefix
  reason : Block
}

///|
/// A candidate includes every selected batch exactly once. A rejection
/// blocks later work only in the same stream.
pub struct Plan {
  history : History
  additions : ReadOnlyArray[Batch]
  conflicts : ReadOnlyArray[Conflict]
}

///|
/// Reconcile an ordered set of pending proposals. The replay callback
/// receives a frozen stream snapshot and cannot mutate the draft history.
/// Reserve storage only for otherwise acceptable proposals. A refused
/// reservation blocks the stream while unrelated streams can progress.
pub fn History::plan(
  self : History,
  pending : ArrayView[Batch],
  reserve~ : (Batch) -> Bool = _ => true,
  replay~ : (Batch, ReadOnlyArray[Entry]) -> Decision = (_, _) => RejectReplay,
) -> Plan raise JournalError {
  let draft = self.copy()
  let additions = []
  let conflicts : Array[Conflict] = []
  let blocked : Map[@eventing.StreamId, BatchId] = Map([])
  for batch in pending {
    let stream = batch.stream
    let observed = draft.tail(stream)
    let decision : Block? = try {
      if draft.find(batch) is Some(_) {
        continue
      }
      if blocked.get(stream) is Some(id) {
        Some(Dependency(id))
      } else if batch.base == observed {
        None
      } else if batch.base.count() < observed.count() &&
        replay(batch, draft.read(stream)) is AcceptReplay {
        None
      } else {
        Some(Incompatible)
      }
    } catch {
      IdentityConflict(id) => Some(Identity(id))
      error => raise error
    }
    let reason = if decision is None && !reserve(batch) {
      Some(Block::Capacity)
    } else {
      decision
    }
    if reason is Some(cause) {
      if !blocked.contains(stream) {
        blocked[stream] = batch.id
      }
      conflicts.push({ proposal: batch, observed, reason: cause, })
    } else {
      draft.place(batch)
      additions.push(batch)
    }
  }
  {
    history: draft,
    additions: ReadOnlyArray::from_array(additions),
    conflicts: ReadOnlyArray::from_array(conflicts),
  }
}

///|
/// Internal reconciliation variant allowing raising `replay` callbacks (used by `Journal::prepare` and `Journal::sync` so callback failures fail closed before commit creation or push).
fn History::plan_checked(
  self : History,
  pending : ArrayView[Batch],
  reserve~ : (Batch) -> Bool = _ => true,
  replay~ : (Batch, ReadOnlyArray[Entry]) -> Decision raise = (_, _) => {
    RejectReplay
  },
) -> Plan raise {
  let draft = self.copy()
  let additions = []
  let conflicts : Array[Conflict] = []
  let blocked : Map[@eventing.StreamId, BatchId] = Map([])
  for batch in pending {
    let stream = batch.stream
    let observed = draft.tail(stream)
    let found : Result[Entry?, Block] = Ok(draft.find(batch)) catch {
      JournalError::IdentityConflict(id) => Err(Identity(id))
      error => raise error
    }
    let decision : Block? = match found {
      Ok(Some(_)) => continue
      Err(conflict) => Some(conflict)
      Ok(None) =>
        if blocked.get(stream) is Some(id) {
          Some(Dependency(id))
        } else if batch.base == observed {
          None
        } else if batch.base.count() < observed.count() &&
          replay(batch, draft.read(stream)) is AcceptReplay {
          None
        } else {
          Some(Incompatible)
        }
    }
    let reason = if decision is None && !reserve(batch) {
      Some(Block::Capacity)
    } else {
      decision
    }
    if reason is Some(cause) {
      if !blocked.contains(stream) {
        blocked[stream] = batch.id
      }
      conflicts.push({ proposal: batch, observed, reason: cause, })
    } else {
      draft.place(batch)
      additions.push(batch)
    }
  }
  {
    history: draft,
    additions: ReadOnlyArray::from_array(additions),
    conflicts: ReadOnlyArray::from_array(conflicts),
  }
}
