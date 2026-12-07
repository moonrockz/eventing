# moonrockz/eventing-sqlite

Embedded SQLite storage adapter for `moonrockz/eventing`, supporting the `native` and `js` targets
(`supported_targets = "+native+js"`).

- On `native`, `moonbitstack/moonsqlite` links its vendored SQLite amalgamation.
- On `js`, `moonbitstack/moonsqlite` loads the official `@sqlite.org/sqlite-wasm` WebAssembly build
  at runtime through the `MOONSQLITE_ENGINE` environment variable.
- `wasm` and `wasm-gc` workspace builds exclude this package cleanly so `moonrockz/eventing` keeps
  zero external dependencies across all four targets.

## Local setup for `js` tests (`MOONSQLITE_ENGINE`)

To run `mise run test -- js` or `moon test pkgs/eventing-sqlite --target js` locally, install the
pinned `@sqlite.org/sqlite-wasm` build (`3.54.1-build1`) and export `MOONSQLITE_ENGINE` pointing to
its `dist` directory (which contains `node.mjs` and `sqlite3.wasm`):

```shell
engine_root="${HOME}/.cache/eventing/sqlite-wasm/3.54.1-build1"
mkdir -p "${engine_root}"
npm install --prefix "${engine_root}" --no-save --no-audit --no-fund \
  @sqlite.org/sqlite-wasm@3.54.1-build1
export MOONSQLITE_ENGINE="${engine_root}/node_modules/@sqlite.org/sqlite-wasm/dist"
mise run test -- js
```

## Smoke example

```mbt check
///|
async test "append and read events through SqliteEventStore" {
  let clock = @testing.FakeClock(initial=@eventing.Timestamp(10_000L))
  let db = @sqlite.SqliteDatabase::open(
    @sqlite.SqliteConfig::in_memory(clock=clock.clock()),
  )
  defer db.close()
  let store : &@eventing.EventStore = db.event_store()
  let stream = @eventing.StreamId("account-42")
  let result = store.append(
    stream,
    NoStream,
    [
      @eventing.ProposedEvent(
        event_id=@eventing.EventId("evt-1"),
        event_type=@eventing.EventType("account.opened.v1"),
        payload=@eventing.Payload::Json({ "balance": 100 }),
      ),
    ],
    stream_type=Some(@eventing.StreamType("account")),
  )
  assert_eq(result.recorded_events().length(), 1)
  let events = store.read_stream(stream, options=@eventing.ReadStreamOptions())
  assert_eq(events.length(), 1)
  assert_eq(events[0].event_id(), @eventing.EventId("evt-1"))
}
```
