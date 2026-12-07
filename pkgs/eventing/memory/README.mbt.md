# moonrockz/eventing/memory

Deterministic, zero-dependency in-memory implementations of `EventStore`, `CheckpointStore`, and
`SnapshotStore` for `moonrockz/eventing`. Each store exposes direct synchronous methods for unit
tests alongside async trait implementations backed by identical storage semantics across `wasm`,
`wasm-gc`, `js`, and `native`.

## Append, stream reads, and global log filtering

```mbt check
///|
test "InMemoryEventStore appends, reads Forward and Backward, and filters read_all" {
  let clock = @eventing.Clock::fixed(@eventing.Timestamp(1_700_000_000_000L))
  let store = @memory.InMemoryEventStore(clock~)
  let account_type = @eventing.StreamType("account")
  let ledger_type = @eventing.StreamType("ledger")
  let account_stream = @eventing.StreamId("account-42")
  let ledger_stream = @eventing.StreamId("ledger-1")
  let opened = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 100 }),
  )
  let deposited = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-2"),
    event_type=@eventing.EventType("account.deposited.v1"),
    payload=@eventing.Payload::Json({ "amount": 50 }),
  )
  let posted = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-3"),
    event_type=@eventing.EventType("ledger.posted.v1"),
    payload=@eventing.Payload::Json({ "entry": "open" }),
  )
  let res = store.append_sync(
    account_stream,
    NoStream,
    [opened, deposited],
    stream_type=account_type,
  )
  assert_eq(res.next_expected_version(), Some(@eventing.StreamVersion(2L)))
  ignore(
    store.append_sync(
      ledger_stream,
      NoStream,
      [posted],
      stream_type=ledger_type,
    ),
  )
  let backward = store.read_stream_sync(
    account_stream,
    options=@eventing.ReadStreamOptions(
      direction=Backward,
      batch_size=@eventing.BatchSize(1),
    ),
  )
  assert_eq(backward.length(), 1)
  assert_eq(backward[0].stream_version(), @eventing.StreamVersion(2L))
  let account_events = store.read_all_sync(
    options=@eventing.ReadAllOptions(stream_type=account_type),
  )
  assert_eq(account_events.length(), 2)
  assert_eq(account_events[1].global_position(), @eventing.GlobalPosition(2L))
}
```

## Checkpoints and snapshots

```mbt check
///|
test "InMemoryCheckpointStore and InMemorySnapshotStore persist latest values per key" {
  let checkpoints = @memory.InMemoryCheckpointStore()
  let projection = @eventing.ProjectionName("balance-view")
  assert_eq(checkpoints.load_sync(projection), None)
  checkpoints.save_sync(projection, @eventing.GlobalPosition(5L))
  assert_eq(
    checkpoints.load_sync(projection),
    Some(@eventing.GlobalPosition(5L)),
  )
  let snapshots = @memory.InMemorySnapshotStore()
  let stream_id = @eventing.StreamId("account-42")
  let snap = @eventing.Snapshot(
    stream_id~,
    stream_version=@eventing.StreamVersion(10L),
    payload=@eventing.Payload::Json({ "balance": 150 }),
    recorded_at=@eventing.Timestamp(1_700_000_000_000L),
  )
  snapshots.save_sync(snap)
  assert_eq(snapshots.load_sync(stream_id), Some(snap))
}
```
