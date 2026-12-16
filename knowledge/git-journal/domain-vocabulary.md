---
type: Concept
title: Git Journal Domain Vocabulary
description: Canonical domain terms and boundary invariants for moonrockz/eventing-git and @moonrockz/eventing-git.
---

# Git Journal Domain Vocabulary

This document aligns the public MoonBit API (`moonrockz/eventing-git/core`,
`moonrockz/eventing-git/github`, `moonrockz/eventing-git/github_http`,
`moonrockz/eventing-git/browser_core`, `moonrockz/eventing-git/browser`, and
`moonrockz/eventing-git`), the TypeScript SDK (`@moonrockz/eventing-git`,
`@moonrockz/eventing-git/github`, and `@moonrockz/eventing-git/browser`), and
the SKOS data dictionary in `.mission-control/dictionary/git-journal.ttl`.

## Identity and addressing

- **Journal**: Offline-first stream journal coordinating pending batches and
  verified remote revisions through a [GitBackend](/git-journal/backend-ports.md).
- **Branch**: Portable remote branch name (`1..=128` ASCII `[A-Za-z0-9_-]`,
  starting with `[A-Za-z_]` and containing at least one `[A-Za-z0-9]`, such as
  `__mission-control__`). Always refers to `refs/heads/<branch>` on the remote.
- **LocalRef**: Clone-local ref `refs/eventing/journals/<sha256(remote_ref)>`
  shared across linked worktrees. Distinct from **Branch**.
- **Oid**: Full lowercase hexadecimal SHA-1 (40 chars) or SHA-256 (64 chars) Git
  object identifier.

## Verified objects and queue records

- **TreeEntry**: Checked flat `100644` blob entry (portable filename `<= 80`
  chars, `Oid`, and byte size `<= 8 MiB`). Symlinks and nested trees cannot be
  constructed.
- **CommitInfo**: Verified single-parent commit metadata (`oid`, optional single
  `parent`, deduplicated `entries`). Merge commits are rejected.
- **QueueToken** and **QueueRecord**: Atomic compare-and-swap concurrency token
  and snapshot `(token, published_oid?, pending_json)` managed by a
  [LocalQueueStore](/git-journal/backend-ports.md) (`CliGitBackend`,
  `MemoryQueueStore`, or `FileQueueStore` under a validated `QueueDir`).

## GitHub REST configuration and transport

- **GitHubOwner**, **GitHubRepo**, **GitHubToken**, **GitHubApiBase**,
  **GitHubConfig**, and **GitHubError**: Validated smart constructors for
  `GitHubRemoteStore`. `GitHubToken` and `HttpRequest` always redact secrets
  in `Debug` and JSON output.
- **HttpTransport**, **HttpMethod**, **HttpRequest**, **HttpResponse**, and
  **AsyncHttpTransport**: Four-target async HTTP port separating pure GitHub
  Git Data REST protocol logic from runtime sockets, TLS, and Web `fetch`.

## Browser IndexedDB and `wasm-gc` host adapters

- **BrowserDbName**, **BrowserChannelName**, **BrowserJournalConfig**, and
  **BrowserStoreError**: Validated smart constructors and typed errors for
  browser persistence without leaking `GitHubToken` values.
- **BrowserQueueDb**, **InMemoryBrowserQueueDb**, **BrowserQueueStore**,
  **BrowserCachedRemoteStore**, **IndexedDbQueueDb**, **BrowserIdbEnv**, and
  **BrowserGitJournal**: Four-target queue/object-cache abstractions paired with
  single-transaction IndexedDB persistence (`meta`, `queues`, `commits`,
  `blobs`, format `1`) on `js`.
- **QueueNotification**: Cross-tab `BroadcastChannel` message emitted on
  committed queue transitions, parsed defensively via `parse_untrusted`.
- **CallbackBrowserQueueDb** and **CallbackHttpTransport**: Four-target
  `%async.suspend` callback adapters allowing `wasm-gc` browser hosts to drive
  IndexedDB and `fetch` without `moonbitlang/async`.

## Proposals, synchronization, and read progress

- **Prefix**: Optional `StreamVersion` plus SHA-256 digest of an ordered stream
  prefix.
- **Batch**: Nonempty proposal (`1..=4096` events, `<= 4 MiB` raw payload) with
  stable `BatchId`, `StreamId`, base `Prefix`, and ordered binary `Event`s.
- **Receipt**: Local append result distinguishing provisional `Queued(Batch)`
  from confirmed `Published(Entry)`.
- **Revision**: Immutable verified whole-journal commit snapshot (`commit_id`,
  `History`, and verified `StreamArchive` records). Distinct from
  `StreamVersion`.
- **Publication**, **Push**, **SyncResult**, **Outcome**, **Attempts**, and
  **ReplayDecision**: See [Sync, Reconciliation, and Failure Semantics](/git-journal/sync-and-reconciliation.md).
- **JournalCursor**: Encodeable per-stream checkpoint map used by
  `Revision::scan` to resume reads and detect prefix divergence.

See [Eventing Knowledge Bundle](/index.md) and the
[Git Journal User-Journey Roadmap](/git-journal/roadmap-journeys.md).
