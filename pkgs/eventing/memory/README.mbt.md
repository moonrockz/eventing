# moonrockz/eventing/memory

Deterministic, zero-dependency in-memory event store for `moonrockz/eventing`.

## Synchronous smoke check

```mbt check
///|
test "InMemoryEventStore appends and reads events synchronously" {
  let clock = @eventing.Clock::fixed(@eventing.Timestamp(1_700_000_000_000L))
  let store = @memory.InMemoryEventStore(clock~)
  let stream_id = @eventing.StreamId("account-42")
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 100 }),
  )
  let appended = store.append_sync(stream_id, NoStream, [proposed])
  assert_eq(
    appended.next_expected_version(),
    Some(@eventing.StreamVersion::first()),
  )
  assert_eq(store.read_stream_sync(stream_id).length(), 1)
}
```
