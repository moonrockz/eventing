---
title: Deciders, Views and Reactors
summary: Model write-side decisions, read-side projections, event codecs, upcasters and catch-up runners.
order: 2
---
# Deciders, Views and Reactors

Eventing models Event Sourcing with three pure functional abstractions from
`moonrockz/eventing`. None of them performs I/O, reads wall-clock time or
mutates shared state.

```mermaid
flowchart LR
  Command[Command] --> Decider[Decider.decide]
  Decider --> Events[Events]
  Events --> Store[EventStore]
  Store --> Upcaster[Upcaster pipeline]
  Upcaster --> Codec[EventCodec]
  Codec --> View[View.evolve]
  Codec --> Reactor[Reactor.react]
  Reactor --> NextCmd[Follow-up Commands]
```

## Decider (write side)

A [`Decider`](api:moonrockz/eventing#Decider) holds four pure functions:

| Member | Purpose |
| --- | --- |
| `initial` | State of a stream before any event is recorded |
| `decide` | Validates a command against current state and returns events or a typed rejection |
| `evolve` | Applies one recorded event to produce the next state |
| `is_terminal` | Marks streams that accept no further transitions |

Combine multiple independent Deciders with `combine` or adapt a Decider's
command, event, or rejection types with `map_command`, `map_event`, and
`map_rejection`. Execute a Decider against any
[`EventStore`](api:moonrockz/eventing#EventStore) through
[`DeciderRunner`](api:moonrockz/eventing#DeciderRunner) with optional
[`SnapshotStore`](api:moonrockz/eventing#SnapshotStore) support.

## View (read side)

A [`View`](api:moonrockz/eventing#View) folds recorded events into a read model
with `initial` and `evolve`. Run Views in three ways:

- **Live projection:** Fold a single stream on demand with `project_stream`.
- **Checkpointed catch-up:** Advance durably across the global log with
  [`CatchUpRunner`](api:moonrockz/eventing#CatchUpRunner) and a
  [`CheckpointStore`](api:moonrockz/eventing#CheckpointStore).
- **Transactional inline projection:** Update SQL read tables inside the same
  database transaction as `append` using SQLite (`SqliteInlineProjection`) or
  PostgreSQL (`PgInlineProjection`).

## Reactor (process automation)

A [`Reactor`](api:moonrockz/eventing#Reactor) is a stateless pure function
(`react`) that maps each committed event to zero or more follow-up commands for
downstream workflows, keeping orchestration logic deterministic and
unit-testable. When multi-event coordination requires state, pair a `View` or a
dedicated `Decider` with a `Reactor`.

## EventCodec and ordered Upcasters

[`EventCodec`](api:moonrockz/eventing#EventCodec) converts typed domain events
to and from versioned wire [`Payload`](api:moonrockz/eventing#Payload) records
(`Json` or `Binary`). Chain schema migrations in an ordered
[`Upcaster`](api:moonrockz/eventing#Upcaster) pipeline that transforms legacy
wire payloads at read time without rewriting immutable history in the store.
