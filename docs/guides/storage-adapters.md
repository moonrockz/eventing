---
title: Storage adapters
summary: Choose between InMemory, SQLite, PostgreSQL, JSONL and IndexedDB EventStore adapters across MoonBit targets.
order: 3
---
# Storage adapters

All storage adapters implement the same [`EventStore`](api:moonrockz/eventing#EventStore),
[`CheckpointStore`](api:moonrockz/eventing#CheckpointStore) and
[`SnapshotStore`](api:moonrockz/eventing#SnapshotStore) contracts and pass the
shared Phase 1 conformance suite.

## Adapter comparison

| Module | Targets | Storage engine | Inline projections | Coordination & recovery |
| --- | --- | --- | --- | --- |
| [`moonrockz/eventing/memory`](../../pkgs/eventing/README.mbt.md) | `wasm`, `wasm-gc`, `js`, `native` | In-memory maps | No (use Live / CatchUp) | Deterministic single-process testing |
| [`moonrockz/eventing-sqlite`](../../pkgs/eventing-sqlite/README.mbt.md) | `native`, `js` | Embedded SQLite (`STRICT` + WAL) | Yes (`SqliteInlineProjection`) | FIFO async gate, `BEGIN IMMEDIATE`, code `2067` normalization |
| [`moonrockz/eventing-postgres`](../../pkgs/eventing-postgres/README.mbt.md) | `native`, `wasm` (`sql` subpackage: all 4) | PostgreSQL | Yes (`PgInlineProjection`) | `pg_advisory_xact_lock`, `LISTEN/NOTIFY` gap-aware catch-up, leader leases |
| [`moonrockz/eventing-jsonl`](../../pkgs/eventing-jsonl/README.mbt.md) | `native`, `wasm`, `js` (`core` subpackage: all 4) | Append-only JSONL files (`SingleLog` or `PerStream`) | No (use Live / CatchUp) | OS `File::lock` (`native`/`wasm`), tokenized `"wx"` lease takeover (`js`), 64 KiB streaming torn-tail repair |
| [`moonrockz/eventing-indexeddb`](../../pkgs/eventing-indexeddb/README.mbt.md) | `js` (`core` subpackage: all 4) | Browser IndexedDB (`globalThis.indexedDB`) | Yes (`IndexedDbInlineProjection`) | Single-transaction callback chain, 8-byte big-endian 64-bit keys, `Strict` durability, `BroadcastChannel` tab sync |

## Choosing an adapter

- **Unit tests and browser/Wasm sandboxes:** Start with `moonrockz/eventing/memory`
  for zero-dependency four-target determinism.
- **Offline-first browser apps, PWAs, Web Workers, Electron and Tauri:** Use
  `moonrockz/eventing-indexeddb` for browser-managed IndexedDB persistence on `js`,
  atomic sequential inline projections, and `BroadcastChannel` same-tab plus cross-tab
  commit notifications.
- **Git-readable logs, agent transcripts and standalone scripts:** Use
  `moonrockz/eventing-jsonl` when you want human-readable append-only JSONL files
  with zero C stubs and no database server. Choose `JsonlLayout::SingleLog` for a
  single global ledger (`events.jsonl`) or `JsonlLayout::PerStream` for isolated
  per-stream files (`streams/<SafeFileStem>.jsonl`).
- **Single-node apps with relational read models:** Use `moonrockz/eventing-sqlite`
  for embedded WAL persistence and atomic inline SQL projections in one file.
- **Multi-node services:** Use `moonrockz/eventing-postgres` for PostgreSQL
  durability, inline SQL projections, gap-aware `LISTEN/NOTIFY` catch-up and
  leader-elected projection workers.

## Shared conformance guarantees

Every backend executes the seven shared Phase 1 conformance checks:

1. Optimistic concurrency (`Any`, `NoStream`, `StreamExists`, `Exact`).
2. Per-stream ordering, inclusive `from_version`, forward/backward direction and `BatchSize` pagination.
3. Global `EventId` uniqueness and idempotent batch retries.
4. Global `read_all` monotonicity, `after_position` cursors and `StreamType` filtering.
5. Non-destructive read-time upcasting.
6. Checkpoint persistence and catch-up resume equivalence.
7. Snapshot persistence and reload equivalence.
