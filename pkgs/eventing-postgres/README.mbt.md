# moonrockz/eventing-postgres

PostgreSQL adapter module for `moonrockz/eventing` (`add-eventing-postgres` tracer-bullet scaffold).

## Status

This module currently provides the workspace scaffold and target-isolation boundary:

- `moonrockz/eventing-postgres/sql` builds and tests across all four targets (`wasm`, `wasm-gc`,
  `js`, and `native`) with no driver or async dependencies.
- `moonrockz/eventing-postgres` is gated to `+native+wasm` so `wasm-gc` and `js` stay isolated from
  `moonbitlang/async` and `moonbitstack/moondb/apool`.

Full PostgreSQL `EventStore`, `CheckpointStore`, `SnapshotStore`, inline projections, and async
coordination are implemented in subsequent stories of `openspec/changes/add-eventing-postgres/`.
