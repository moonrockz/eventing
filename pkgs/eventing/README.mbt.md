# moonrockz/eventing

Pure functional Event Sourcing primitives for MoonBit with zero external dependencies (MoonBit core
only), compiling and testing across all four targets (`wasm`, `wasm-gc`, `js`, and `native`).

> **Status:** `0.0.0` unpublished Phase 1 implementation in progress.

## Packages

- `moonrockz/eventing` — validated domain primitives (`StreamId`, `StreamType`, `StreamVersion`,
  `GlobalPosition`, `SchemaVersion`, `SnapshotVersion`, `BatchSize`, `ExpectedVersion`,
  `ReadDirection`, `EventId`, `EventType`, `CorrelationId`, `CausationId`, `ProjectionName`,
  `ContentType`, `Timestamp`, `Clock`, `IdGenerator`, `EventMetadata`, `Payload`, `ProposedEvent`,
  `StoredEvent`), pure `Decider`, `View`, `Reactor`, `Either`, and async `EventStore` trait.
- `moonrockz/eventing/memory` — deterministic `InMemoryEventStore` with synchronous and async APIs.
- `moonrockz/eventing/testing` — zero-dependency deterministic test doubles (`FakeClock`) and async
  test runner helper (`run_async_now`).

## Quick check

```mbt check
///|
test "Decider folds events and evaluates commands purely" {
  let decider : @eventing.Decider[Int32, Int32, Int32, String] = @eventing.Decider(
    initial=0,
    decide=(delta, _balance) => {
      if delta <= 0 {
        Err("amount must be positive")
      } else {
        Ok([delta])
      }
    },
    evolve=(balance, delta) => balance + delta,
  )
  assert_eq(decider.decide_from([10, 20], 5), Ok([5]))
  assert_eq(decider.fold([10, 20, 5]), 35)
}
```

```mbt check
///|
test "validated primitives enforce invariants at construction" {
  let stream_id = @eventing.StreamId("account-42")
  let version = @eventing.StreamVersion::first()
  let proposed = @eventing.ProposedEvent(
    event_id=@eventing.EventId("evt-1"),
    event_type=@eventing.EventType("account.opened.v1"),
    payload=@eventing.Payload::Json({ "balance": 100 }),
  )
  assert_eq(stream_id.as_string(), "account-42")
  assert_true(@eventing.ExpectedVersion::Exact(version).matches(Some(version)))
  assert_eq(proposed.event_id().as_string(), "evt-1")
}
```
