---
type: Architecture
title: Sync, Reconciliation, and Failure Semantics
description: Offline acceptance, lease-protected publication, replay callbacks, and lineage protection in eventing-git.
---

# Sync, Reconciliation, and Failure Semantics

All synchronization rules run inside the portable `Journal` engine in
`pkgs/eventing-git/core` over [GitBackend](/git-journal/backend-ports.md).

## Offline queue and local contention

- `Journal::append` reads the latest `QueueRecord`, checks for already published
  or identical queued retries (returning `Published` or `Queued`), rejects
  changed payloads or reused event IDs with `IdentityConflict`, checks capacity
  against the known published tree, and updates the local queue via `cas_queue`
  (retrying up to 8 times before raising `LocalContention`).
- Linked worktrees share the same `LocalRef`, so concurrent writers coordinate
  through compare-and-swap without corrupting queued batches.

## Remote publication and reconciliation

- `Journal::sync` captures the pending selection once and retries up to
  `Attempts` (`1..=16`, default `3`).
- Each attempt fetches the remote branch tip, validates the complete canonical
  tree (size caps, flat `100644` blobs, manifest parity, and archive ancestor
  recovery), and checks linear lineage (`HistoryReplaced` on rewrite or
  deletion).
- Independent streams publish without cross-stream locking. Same-stream changes
  block the proposal and its dependents as `Conflicted` unless the caller's
  synchronous `replay` callback explicitly returns `AcceptReplay`.
- In `@moonrockz/eventing-git`, the JS bridge wraps `replay` in a try/catch and
  thenable-rejection trampoline so throwing or async callbacks fail closed and
  preserve pending work.

See [Git Journal Domain Vocabulary](/git-journal/domain-vocabulary.md) and
[Git Journal User-Journey Roadmap](/git-journal/roadmap-journeys.md).
