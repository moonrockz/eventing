# Design

## Context

The current EventStore gives each event a stable global position in one store. The JSONL adapter already checks batch boundaries. Mission Control uses a separate JSONL log per change and checks domain rules when branches diverge. Two offline logs can each give their next event the same position. See the [proposal](proposal.md).

## Goals / Non-Goals

**Goals** — Publish selected batches without losing offline work. Keep summary verification independent of storage. Give consumers a safe way to discard duplicate local detail.

**Non-goals** — No global order across replicas, automatic domain conflict resolution, physical pruning of authoritative history or repository-specific workflow rules.

## Decisions

### LOG-1. Separate the published prefix and pending batches (Call)

A team records an observation for stream A at version 4. Clone West writes batch W containing events w1 and w2. It can show a local tail of 6. Clone East independently publishes batch E at version 5. Treating both tails as final would invalidate at least one reader.

Use [a replicated journal](specs/git-journal/spec.md) alongside EventStore. Its portable values live in the new adapter module. Construct checked journal, stream, batch and event identities, a base version plus prefix digest, a nonempty ordered batch and a typed receipt. Hash a versioned length-prefixed encoding of immutable fields and exact payload bytes with SHA-256. Separate the original proposal from its accepted placement. Keep the original base and digest through retries. A repeated ID with different bytes is a conflict.

The native host serializes local updates in a journal-specific location shared by linked worktrees. Store immutable pending batches in a Git blob before atomically replacing the pending ref with `update-ref` and its expected prior value. The new commit's parent pins the published tip. Recover only referenced, complete batches after interruption. Keep pending receipts until the observed remote tree proves publication. A fresh clone may start offline. First publication creates an independent root only if the remote branch is absent.

### GIT-1. Publish against a known parent (Call)

Use Git object plumbing for one explicit branch. Build trees directly with `git mktree` so journal work never opens an index. Validate ref names, format versions, object types, path containment, exact allowed files and input limits before adoption. Use a fixed path encoding for stream identities with a collision check against the manifest. Disable product hooks and isolate working-tree Git variables. Never stage product files or run code supplied by the journal.

The tree has a versioned manifest, one ordered batch log per stream with immutable payload bytes and separate archive records. The journal accepts opaque application bytes. A caller with JSONL records can encode them with the existing JSONL codec. Define separate journal framing for proposal identity and placement. A JSONL store position is meaningful only inside its own log. Avoid changing existing JSONL readers.

The [publication sequence](#publication-sequence) allows another worktree to keep writing during remote I/O.

#### Publication sequence

```mermaid
sequenceDiagram
  participant W as West
  participant L as Local journal
  participant R as Remote branch
  W->>L: Capture an immutable queue and revision from a single ref
  W->>R: Fetch verified tip including E
  W->>W: Compare base and replay permitted proposals
  W->>R: Publish child of observed tip if tip still matches
  alt Confirmed
    W->>L: Acknowledge matching IDs and retain later arrivals
  else Rejected or outcome unknown
    W->>L: Retain pending IDs for reconciliation
  end
```

Read a remote tip again after an uncertain result. A matching receipt prevents a duplicate. Require an exact expected parent and a fast-forward update. Bound retries and return pending on exhaustion. Reject an unrelated replacement of a previously observed published lineage.

### SYNC-1. Preserve domain authority (Call)

Place independent streams without a cross-stream transaction. For the same stream, require explicit application approval of a replay against the verified prefix. With approval, E stays at 5 and W receives 6 and 7 as one unit. Otherwise retain W locally and return both bases and the conflict. A textual merge cannot decide whether a second closure is valid. A failed dependency blocks later pending batches for that stream.

Expose scans pinned to a verified journal revision. Resume from a map of stream identity to published version and prefix digest. Include new streams and validate all prior prefixes. Keep local preview cursors separate. On divergence, stop incremental reads and require a verified rebuild. A database-backed service can use its own ordered log and checkpoints independently.

### ARC-1. Seal a prefix before cache eviction (Call)

Put the [archive record](specs/stream-archives/spec.md) and verifier in a pure core package. The consumer supplies canonical summary bytes, schema, coverage, retention policy, report comparisons and a retained source reader. A portable SHA-256 implementation supplies digests for both the journal and the archive verifier. The host owns durable storage, publication authority and locking. Check source and summary digests against a trusted published manifest. A digest alone does not identify an authorized writer.

For A through 7, read back the retained prefix, compare the summary with the required reports and commit the verified archive before any eviction. Recheck the revision, hold and publication state under the local lock. Evict only a disposable copy. Interrupted cleanup leaves at worst extra data. Rebuild from the verified source in a temporary location before exposing restored detail. A later event 8 contributes once after the summary. A writer still needs an ordinary snapshot and tail or a full replay.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| A clone trusts changed history | Pin lineage and prefix digests. Refuse an incompatible cursor. |
| Two offline writers expect success | Distinguish local acceptance, conflict and published receipt in the API. |
| Git history grows | Measure cache, checkout and object bytes separately. Git retains reachable history. |
| A future report needs omitted events | Declare summary coverage and return detail unavailable until restore. |

## Migration Plan

1. Run a native two-clone trial against a temporary bare remote. Include rejection, lost acknowledgment and offline bootstrap. Verify the portable model on all four targets.
2. Introduce an opt-in branch in a fresh namespace. Leave existing stores and factory branch readers unchanged. Roll back by stopping sync and preserving pending manifests for export.
3. Enable verified summaries before local eviction. A future physical retention change would need sealed external segments, restore drills, explicit reader migration to a new generation and a separate retirement decision. This change never rewrites a shared branch.

See [implementation tasks](tasks.md).
