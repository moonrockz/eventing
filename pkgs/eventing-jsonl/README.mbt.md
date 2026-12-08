# moonrockz/eventing-jsonl

Append-only, human- and git-readable JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore`
adapter for `moonrockz/eventing` with zero C stubs and zero database server dependencies.

- **`moonrockz/eventing-jsonl/core`:** Pure four-target (`wasm`, `wasm-gc`, `js`, `native`) wire
  codec (externally tagged JSON unions, lossless 64-bit integer numbers, grouped multi-event batch
  framing), cross-platform `SafeFileStem`, torn-tail scanner, `JsonlFileSystem` port, and
  `InMemoryFileSystem`.
- **`moonrockz/eventing-jsonl` (root):** OS filesystem runtime (`native`, `wasm`, and Node.js `js`)
  using `moonbitlang/async/fs` on `native` and `wasm` (OS advisory `File::lock` on persistent
  `store.lock`) and `node:fs/promises` on `js` (atomic `"wx"` lease lockfiles with PID liveness
  and `StaleLockTtl` reclaim).

> **Cross-runtime locking boundary:** `native` and `wasm` processes share OS advisory locking
> (`flock` / `LockFileEx`), and multiple Node.js `js` processes share `"wx"` lease lockfiles.
> Do not run simultaneous `native`/`wasm` and `js` writers against the exact same root directory.

## Example

```mbt check
///|
async fn open_and_append_example(
  root : @jsonl.JsonlRootDir,
  clock : @eventing.Clock,
) -> @eventing.AppendResult {
  let config = @jsonl.JsonlConfig::directory(
    root,
    clock~,
    layout=@jsonl.JsonlLayout::PerStream,
  )
  let store = @jsonl.JsonlStore::open(config)
  defer store.close()
  let events = store.event_store()
  let _checkpoints = store.checkpoint_store()
  let _snapshots = store.snapshot_store()
  events.append(
    @eventing.StreamId("session/Agent:42"),
    NoStream,
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("evt-1"),
        event_type=@eventing.EventType("session.started.v1"),
        payload=@eventing.Payload::Json({ "agent": "planner" }),
      ),
    ],
    stream_type=Some(@eventing.StreamType("session")),
  )
}

///|
test "configure PerStream JSONL store and verify safe file stem" {
  ignore(open_and_append_example)
  let clock = @testing.FakeClock(
    initial=@eventing.Timestamp(1_700_000_000_000L),
  )
  let config = @jsonl.JsonlConfig::directory(
    @jsonl.JsonlRootDir("/tmp/eventing-jsonl-readme"),
    clock=clock.clock(),
    layout=@jsonl.JsonlLayout::PerStream,
  )
  assert_eq(config.layout(), @jsonl.JsonlLayout::PerStream)
  let stem = @jsonl.SafeFileStem::for_stream(
    @eventing.StreamId("session/Agent:42"),
  )
  assert_true(stem.as_string().has_prefix("session-agent-42--"))
}
```
