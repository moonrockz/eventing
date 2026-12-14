# Proposal

## Why

Two clones can each record a valid next batch for the same stream while offline. Consumers need to reconcile these batches and retain verifiable summaries without invalidating journal positions or replay.

## What Changes

- Add an optional Git transport for versioned stream batches on an isolated branch. Distinguish local acceptance from remote publication.
- Add portable validation, conflict results and per-stream revision tracking. Keep the existing EventStore global log contract intact.
- Add portable archive records that bind a versioned summary to an exact prefix. Allow clients to evict verified local detail and restore it from a retained source.
- Use Mission Control's workflow ledger as the first consumer. Keep its domain rules in the application.

## Capabilities

### New Capabilities

- `git-journal` — Exchange batches across clones with explicit synchronization and conflict handling.
- `stream-archives` — Verify summaries, retain provenance and recover historical detail.

### Modified Capabilities

None. The Git transport has no global append order across offline clones.

## Tracking

Epic `eventing-4ir` tracks publication, offline reconciliation and archives in stories `eventing-4ir.1` through `eventing-4ir.3`. Coordinates with `moonrockz/moon-lander` change `add-event-sourced-entity-manager` and `moonrockz/mission-control` change `add-workflow-ledger`.

## Impact

Add `moonrockz/eventing-git` with a portable model and a native Git host. Reuse `moonrockz/eventing-jsonl` where its format applies. Place portable archive contracts in `moonrockz/eventing`, which keeps zero external dependencies and all four targets. Register the module in workspace, version, documentation and release checks.

Out of scope are a Git implementation of global `EventStore.read_all`, changes to existing store formats, product retention policy, destructive history rewrites, cloud adapters and SDK releases.
