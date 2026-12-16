///|
/// Two isolated journal clones (`west`, `east`) plus a linked worktree (`linked`) sharing
/// `west`'s local queue, wired to one shared remote branch.
pub struct GitJournalFixture {
  branch : @journal.Branch
  west : @journal.Journal
  east : @journal.Journal
  linked : @journal.Journal
  priv cleanup_fn : (async () -> Unit)?
}

///|
/// Construct a `GitJournalFixture` for one conformance check.
pub fn GitJournalFixture::GitJournalFixture(
  branch~ : @journal.Branch,
  west~ : @journal.Journal,
  east~ : @journal.Journal,
  linked~ : @journal.Journal,
  cleanup? : async () -> Unit,
) -> GitJournalFixture {
  { branch, west, east, linked, cleanup_fn: cleanup, }
}

///|
/// Factory creating isolated `GitJournalFixture` instances on a requested `Branch`.
pub struct GitJournalHarness {
  priv create_fixture : async (@journal.Branch) -> GitJournalFixture
}

///|
/// Construct a `GitJournalHarness` from a fixture factory.
pub fn GitJournalHarness::GitJournalHarness(
  create_fixture~ : async (@journal.Branch) -> GitJournalFixture,
) -> GitJournalHarness {
  { create_fixture, }
}

///|
async fn with_fixture(
  harness : GitJournalHarness,
  branch : @journal.Branch,
  body : async (GitJournalFixture) -> Unit,
) -> Unit {
  let fixture = (harness.create_fixture)(branch)
  let outcome : Result[Unit, Error] = try {
    body(fixture)
    Ok(())
  } catch {
    err => Err(err)
  }
  if fixture.cleanup_fn is Some(cleanup) {
    cleanup() catch {
      _ => ()
    }
  }
  match outcome {
    Ok(_) => ()
    Err(err) => raise err
  }
}
