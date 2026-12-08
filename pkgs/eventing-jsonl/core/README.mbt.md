# moonrockz/eventing-jsonl/core

Pure four-target (`wasm`, `wasm-gc`, `js`, `native`) JSONL wire format, safe filename mapping,
torn-tail scanner, configuration smart constructors, and open `JsonlFileSystem` storage engine
for `moonrockz/eventing`.

Depends only on `moonrockz/eventing` and MoonBit core (zero external async or I/O dependencies).

## Example

```mbt check
///|
test "open in-memory JSONL store in PerStream mode and append" {
  @testing.run_async_now(() => {
    let fs = @core.InMemoryFileSystem()
    let clock = @testing.FakeClock(
      initial=@eventing.Timestamp(1_700_000_000_000L),
    )
    let config = @core.JsonlConfig::directory(
      @core.JsonlRootDir("/sessions"),
      clock=clock.clock(),
      layout=@core.JsonlLayout::PerStream,
    )
    let store = @core.JsonlStore::open(fs, config)
    let events = store.event_store()
    let stream = @eventing.StreamId("session/Agent:42")
    let res = events.append(
      stream,
      NoStream,
      [
        @eventing.ProposedEvent(
          event_id=@eventing.EventId("evt-1"),
          event_type=@eventing.EventType("session.started.v1"),
          payload=@eventing.Payload::Json({ "model": "gemini" }),
        ),
      ],
      stream_type=Some(@eventing.StreamType("agent_session")),
    )
    assert_eq(
      res.next_expected_version(),
      Some(@eventing.StreamVersion::first()),
    )
    store.close()
  })
}
```
