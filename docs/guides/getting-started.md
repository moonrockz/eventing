---
title: Getting started
summary: Install moonrockz/eventing, append your first events, and test a Decider with the BDD kit.
order: 1
---
# Getting started

`moonrockz/eventing` separates your pure functional domain model from durable
storage. The core module has zero external dependencies and runs on `wasm`,
`wasm-gc`, `js` and `native`.

## Install the core module

Add `moonrockz/eventing` to your MoonBit project:

```shell
moon add moonrockz/eventing
```

Add an opt-in storage adapter when you need persistence on disk or in a database:

```shell
moon add moonrockz/eventing-jsonl      # append-only JSONL (native, wasm, js)
moon add moonrockz/eventing-sqlite     # embedded SQLite (native, js)
moon add moonrockz/eventing-postgres   # PostgreSQL + coordination (native, wasm)
```

## Append and read events

Every identifier and version coordinate uses a validated smart constructor.
Construct domain values at the boundary, then pass them into any
[`EventStore`](api:moonrockz/eventing#EventStore) implementation.

```moonbit notest
let clock = @testing.FakeClock(
  initial=@eventing.Timestamp(1_733_600_000_000L),
)
let store = @memory.InMemoryEventStore(clock=clock.clock())
let stream_id = @eventing.StreamId("account-42")

let proposed = @eventing.ProposedEvent(
  event_id=@eventing.EventId("evt-1"),
  event_type=@eventing.EventType("account.opened.v1"),
  payload=@eventing.Payload::Json({ "holder": "Ada", "balance": 100 }),
)

let result = store.append(
  stream_id,
  @eventing.ExpectedVersion::NoStream,
  [proposed],
  stream_type=Some(@eventing.StreamType("account")),
)
```

If another writer modifies `account-42` concurrently, `append` raises
[`EventStoreError`](api:moonrockz/eventing#EventStoreError) (`ConcurrencyConflict`)
without writing partial state.

## Test domain behavior with Given-When-Then

Use `moonrockz/eventing/testing` to test a [`Decider`](api:moonrockz/eventing#Decider)
purely in memory without any database or clock nondeterminism:

```moonbit notest
@testing.given(account_decider, [AccountOpened(holder="Ada", initial=100)])
  .when(Deposit(amount=50))
  .then_events([MoneyDeposited(amount=50)])
```

> [!TIP]
> For compiled, tested examples of every package, read the package guides under
> [Core & Testing](../../pkgs/eventing/README.mbt.md) and the adapter guides in
> [Storage adapters](storage-adapters.md).

## Next steps

- Learn how to compose pure transitions and read models in
  [Deciders, Views & Reactors](deciders-and-projections.md).
- Compare persistence backends in [Storage adapters](storage-adapters.md).
- Review the monorepo layers in the [Architecture overview](../design/overview.md).
