# Git journal for Eventing

Queue complete event batches offline and publish them to a dedicated branch
on `origin`. Each stream has its own order. Use an ordinary EventStore when
readers require a single global log and global checkpoints.

The server host (`moonrockz/eventing-git`) runs on `native`, `wasm`, and
Node.js (`js`), offering both `CliGitBackend` (with Git on PATH and a local
repository) and zero-CLI `Journal::github` (`FileQueueStore` or
`MemoryQueueStore` paired with `moonrockz/eventing-git/github` and
`moonrockz/eventing-git/github_http`). Browser hosts use
`moonrockz/eventing-git/browser` (`js` only, zero `node:*` imports) for durable
IndexedDB queue + object caching and `BroadcastChannel` tab sync. Import
`moonrockz/eventing-git` as `@git`, `moonrockz/eventing-git/core` as `@journal`,
`moonrockz/eventing-git/github` as `@github`,
`moonrockz/eventing-git/browser_core` as `@browser_core`, and
`moonrockz/eventing` as `@eventing`. `core` (`Journal`, `GitBackend`,
`InMemoryGitBackend`, `MemoryQueueStore`), `github` (`GitHubRemoteStore`,
`HttpTransport`, `GitHubConfig`), and `browser_core` (`BrowserQueueDb`,
`BrowserQueueStore`, `BrowserCachedRemoteStore`, `CallbackBrowserQueueDb`,
`CallbackHttpTransport`) run on all four targets (`wasm`, `wasm-gc`, `js`, and
`native`) with zero `moonbitlang/async` dependency.

## Queue two events and retry

This example begins with a new stream. The application chooses stable batch
and event IDs and preserves the exact payload bytes for retries. For an
existing stream, use the last entry's `tail` from `preview` as the base.

```mbt check
///|
async fn publish_from_west(west : String) -> @git.Receipt {
  let journal = @git.Journal(west, @git.Branch("events"))
  let stream = @eventing.StreamId("team/A")
  let batch = @journal.Batch(
    @journal.BatchId("west-1"),
    stream,
    @journal.Prefix::empty(),
    [
      @journal.Event(@eventing.EventId("w1"), b"opened"),
      @journal.Event(@eventing.EventId("w2"), b"assigned"),
    ],
  )
  ignore(journal.append(batch))
  let attempt = journal.prepare()
  ignore(attempt.push())
  // Recovery after a lost reply. Normal callers can use sync directly.
  ignore(journal.sync())
  journal.append(batch)
}

///|
test "one receipt after an acknowledged publication" {
  ignore(publish_from_west)
  let remote = @git.InMemoryGitRemote()
  let custom = @git.Journal::with_backend(
    @git.Branch("__mission-control__"),
    @git.InMemoryGitBackend::connect(remote),
  )
  ignore(custom)
  let stream = @eventing.StreamId("team/A")
  let batch = @journal.Batch(
    @journal.BatchId("west-1"),
    stream,
    @journal.Prefix::empty(),
    [
      @journal.Event(@eventing.EventId("w1"), b"opened"),
      @journal.Event(@eventing.EventId("w2"), b"assigned"),
    ],
  )
  let empty = @journal.History::from_committed([])
  let published = empty.append(batch)
  let retry = published.append(batch)
  assert_eq(retry.read(stream).length(), 1)
  assert_true(retry.tail(stream).version == Some(@eventing.StreamVersion(2L)))
}
```

Before the first push, `published()` has no events and `preview(stream)`
contains one provisional batch with two events. `pending()` exposes its
original proposal. Another clone sees it after calling `sync()`. If the
first push succeeded, the retry returns `Published` with the actual stream
placement. An identity with changed contents fails. Pending work stays in
a shared local ref across linked worktrees. A ref transaction commits all
the changes to the queue at once.

Run the two-clone acceptance and `CliGitBackend` conformance suites from
the workspace root on `native`, `wasm`, or `js` with
`mise exec -- moon test tests/git-journal-acceptance --target native` (or
`--target wasm` / `--target js`), and run the four-target in-memory
conformance suite with
`mise exec -- moon test tests/git-journal-conformance --target all`.
The acceptance tests create temporary repositories and a bare origin.

## Reconcile and read

A sync reads the remote branch, verifies the tree and proposes one child
of the observed tip. First publication requires an absent branch. A lease
rejects another writer's intervening update. A sync normally makes up to
three attempts. Pass `attempts=@git.Attempts(n)` for a limit from 1 to 16.

- `Confirmed` applies to the captured queue. Inspect the returned pending
  batches for later arrivals. Each sync captures the queue once and keeps
  that selection fixed across attempts. `Deferred` means contention exhausted the
  attempt budget. A transport error can also interrupt sync. In either case,
  call `sync()` again with the original proposals intact.
- `Conflicted` includes each proposal, observed prefix and reason. By
  default, a changed stream blocks the proposal and its dependents. Other
  streams can progress. A `replay` callback can return `AcceptReplay` after
  checking domain invariants against the new ordered prefix. A replay keeps
  the original base and all event IDs. The callback may run again after a
  race, so keep it free of side effects.
- Read `revision.scan()` or `revision.scan(after=cursor)` on the returned
  revision. Save the new cursor with `cursor.encode()` after applying all
  entries. Recover it with `@journal.Cursor::decode`. A scan groups unseen
  batches by stream and includes newly discovered streams. Each checkpoint
  records a version and digest. On `Diverged`, stop incremental processing
  and rebuild from a verified revision. A forced branch replacement raises
  `HistoryReplaced` and preserves the last verified view. Investigate the
  replacement before choosing a new journal or restoring the original ref.

## Storage and rollback

Reserve a dedicated origin branch with 1 to 128 ASCII letters, digits,
hyphens or underscores, starting with a letter or underscore and including
at least one letter or digit. Protect the branch and authorize writers at
the remote. Digests detect changes but cannot authenticate a writer.
Publication uses Git plumbing with hooks disabled. It never checks out
journal files or stages product files. The local queue lives under
`refs/eventing/journals/` keyed by the hash of the remote ref. Use a
separate clone for a different origin.

Format 1 stores a canonical manifest, per-stream logs named by SHA-256 of
the stream ID and optional archive records. A batch has 1 to 4096 events
and up to 4 MiB of payload before base64 encoding. Encoded blobs including
the pending queue are limited to 8 MiB each. A published tree holds at most
1024 files and 32 MiB of blob data. The host rejects an append that cannot
fit the known published tree. If another writer fills a stream first, a
`Capacity` conflict preserves the local proposal for export. Other streams
can still publish within the remaining tree budget. Plan for these limits
before enabling replication. This adapter reads and verifies complete revisions.

For a [verified archive](../eventing/archives/README.mbt.md), use the
branch name as source identity and a published commit ID as locator.
Read the prefix with `revision.history.archive_entries(stream, through)`,
seal it and pass the record to `sync(archives=[record])`. A new record
must reference the observed parent. Refresh and reseal if it changed.
Verify publication, retained source, schema and reports before evicting
any local cache. Git retains authoritative history.

To roll back, stop synchronization, export `pending()` via
`@journal.encode` and preserve the local ref and dedicated remote branch.
Existing EventStore and JSONL data require no migration.
