# `@moonrockz/eventing-indexeddb`

Browser and Web Platform IndexedDB `EventStore`, `CheckpointStore`, `SnapshotStore`, synchronous sequential inline projections, and `BroadcastChannel` tab synchronization for [`@moonrockz/eventing`](../eventing/README.md).

## Installation

```shell
npm install @moonrockz/eventing @moonrockz/eventing-indexeddb
```

## Highlights

- Pure ESM with zero Node.js runtime imports (runs natively in modern browsers and in Node.js with `fake-indexeddb`).
- Strict opaque configuration types (`IndexedDbName`, `ObjectStoreName`, `IndexedDbSchemaVersion`, `BroadcastChannelName`, `IdbDurability`, `ProjectionStoreSpec`, `IdbEnvironment`).
- Immutable `withInlineProjection(...)` supporting sequential read-your-own-writes within a single IndexedDB readwrite transaction.
- Cross-tab `CommitNotification` delivery via `BroadcastChannel`.
