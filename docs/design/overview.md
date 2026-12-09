---
title: Architecture overview
summary: How Eventing separates its pure four-target functional core from target-gated storage shells.
order: 1
---
# Architecture overview

`moonrockz/eventing` is a multi-module MoonBit workspace built around a strict
**functional core, imperative shell** boundary.

```mermaid
flowchart TB
  App[Application & Runners] --> Core[moonrockz/eventing Core]
  Core --> Memory[eventing/memory]
  App --> Sqlite[eventing-sqlite]
  App --> Postgres[eventing-postgres]
  App --> Jsonl[eventing-jsonl]
  App --> IndexedDb[eventing-indexeddb]
  Sqlite --> Core
  Postgres --> Core
  Jsonl --> Core
  IndexedDb --> Core
```

## Workspace layers

```layers
Applications | DeciderRunner, CatchUpRunner, inline projections and user hosts
Storage Adapters | eventing-sqlite, eventing-postgres, eventing-jsonl and eventing-indexeddb (target-gated I/O)
Pure Core | moonrockz/eventing primitives, Decider, View, Reactor, Codec, Upcaster and contracts
Verification | QuickCheck property laws, shared EventStore conformance and Gherkin acceptance suites
```

## Design principles

### Zero-dependency four-target core

`pkgs/eventing/` (`moonrockz/eventing`) depends only on the MoonBit standard
library (`moonbitlang/core`). It builds and passes tests on `wasm`, `wasm-gc`,
`js` and `native`. Database and filesystem drivers never enter the core module.

### Parse, do not validate

Domain types hide raw primitives behind private fields and smart constructors
(`StreamId`, `StreamVersion`, `GlobalPosition`, `EventId`, `EventType`,
`ProjectionName`, `SafeFileStem`, `FsPath`, `ByteOffset`). Invalid values fail
once at the boundary with typed `suberror` variants instead of repeating string
or range checks inside core logic.

### Explicit effects

Clocks (`Clock`), ID generators (`IdGenerator`) and storage ports
(`EventStore`, `CheckpointStore`, `SnapshotStore`, `JsonlFileSystem`) are passed
explicitly as values. Domain transitions and wire codecs never read wall-clock
time, global mutable state or ambient I/O.

### Shared conformance across adapters

Opt-in storage adapters isolate their pure SQL, JSONL, or IndexedDB transaction engines into
four-target subpackages (`eventing-postgres/sql`, `eventing-jsonl/core`, `eventing-indexeddb/core`)
while target-gating driver I/O at the module root. Every adapter verifies behavioral
equivalence against the shared conformance suite in
`tests/event-store-conformance`.
