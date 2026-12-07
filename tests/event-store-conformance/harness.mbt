///|
/// Isolated per-case store instances, deterministic `FakeClock`, and optional async cleanup hook
/// supplied by a `ConformanceHarness`.
pub struct ConformanceFixture[ES, CS, SS] {
  priv event_store : ES
  priv checkpoint_store : CS
  priv snapshot_store : SS
  priv clock : @testing.FakeClock
  priv cleanup_fn : (async () -> Unit)?
}

///|
/// Construct a `ConformanceFixture` with fresh isolated `EventStore`, `CheckpointStore`,
/// `SnapshotStore`, and `FakeClock` instances, plus an optional async `cleanup` hook invoked after
/// the conformance case finishes (even when a check fails).
pub fn[ES, CS, SS] ConformanceFixture::ConformanceFixture(
  event_store~ : ES,
  checkpoint_store~ : CS,
  snapshot_store~ : SS,
  clock~ : @testing.FakeClock,
  cleanup? : async () -> Unit,
) -> ConformanceFixture[ES, CS, SS] {
  ConformanceFixture::{
    event_store,
    checkpoint_store,
    snapshot_store,
    clock,
    cleanup_fn: cleanup,
  }
}

///|
/// Return the `EventStore` instance for this conformance case.
pub fn[ES, CS, SS] ConformanceFixture::event_store(
  self : ConformanceFixture[ES, CS, SS],
) -> ES {
  self.event_store
}

///|
/// Return the `CheckpointStore` instance for this conformance case.
pub fn[ES, CS, SS] ConformanceFixture::checkpoint_store(
  self : ConformanceFixture[ES, CS, SS],
) -> CS {
  self.checkpoint_store
}

///|
/// Return the `SnapshotStore` instance for this conformance case.
pub fn[ES, CS, SS] ConformanceFixture::snapshot_store(
  self : ConformanceFixture[ES, CS, SS],
) -> SS {
  self.snapshot_store
}

///|
/// Return the controllable `FakeClock` wired into the `EventStore` for this conformance case.
pub fn[ES, CS, SS] ConformanceFixture::clock(
  self : ConformanceFixture[ES, CS, SS],
) -> @testing.FakeClock {
  self.clock
}

///|
/// Reusable backend-agnostic factory harness that creates a fresh isolated `ConformanceFixture`
/// for every conformance check and guarantees its `cleanup` hook runs afterward.
pub struct ConformanceHarness[ES, CS, SS] {
  priv create_fixture : async () -> ConformanceFixture[ES, CS, SS]
}

///|
/// Construct a `ConformanceHarness` from an async `create_fixture` factory that yields a clean
/// isolated `ConformanceFixture` per conformance check.
pub fn[ES, CS, SS] ConformanceHarness::ConformanceHarness(
  create_fixture~ : async () -> ConformanceFixture[ES, CS, SS],
) -> ConformanceHarness[ES, CS, SS] {
  ConformanceHarness::{ create_fixture, }
}

///|
async fn[ES, CS, SS] with_fixture(
  harness : ConformanceHarness[ES, CS, SS],
  body : async (ConformanceFixture[ES, CS, SS]) -> Unit,
) -> Unit {
  let fixture = (harness.create_fixture)()
  let mut body_err : Error? = None
  body(fixture) catch {
    err => body_err = Some(err)
  }
  let mut cleanup_err : Error? = None
  match fixture.cleanup_fn {
    Some(cleanup) => cleanup() catch { err => cleanup_err = Some(err) }
    None => ()
  }
  match (body_err, cleanup_err) {
    (Some(err), _) => raise err
    (None, Some(err)) => raise err
    (None, None) => ()
  }
}

///|
/// Execute all seven shared `EventStore`, `CheckpointStore`, and `SnapshotStore` conformance
/// checks against `harness`, creating a clean isolated fixture for each check.
pub async fn[
  ES : @eventing.EventStore,
  CS : @eventing.CheckpointStore,
  SS : @eventing.SnapshotStore,
] run_all_conformance_checks(
  harness : ConformanceHarness[ES, CS, SS],
) -> Unit {
  check_optimistic_concurrency(harness)
  check_stream_ordering_and_pagination(harness)
  check_idempotent_retry_and_duplicate_ids(harness)
  check_read_all_ordering_and_filtering(harness)
  check_read_time_upcasting(harness)
  check_checkpoint_and_catch_up(harness)
  check_snapshot_and_reload_equivalence(harness)
}
