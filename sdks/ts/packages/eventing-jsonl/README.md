# `@moonrockz/eventing-jsonl`

Node.js filesystem JSONL `EventStore`, `CheckpointStore`, and `SnapshotStore` adapter for [`@moonrockz/eventing`](../eventing/README.md).

## Requirements

- Node.js `>= 22.12.0`
- `@moonrockz/eventing` (exact version peer dependency)

## Quick start

```ts
import {
  Clock,
  EventId,
  EventType,
  ExpectedVersion,
  Payload,
  ProposedEvent,
  Result,
  StreamId,
} from "@moonrockz/eventing";
import {
  JsonlConfig,
  JsonlLayout,
  JsonlRootDir,
  JsonlStore,
  RecoveryPolicy,
  SyncPolicy,
} from "@moonrockz/eventing-jsonl";

const rootDir = JsonlRootDir.parse("./events-data");
if (Result.isErr(rootDir)) throw new Error("Invalid root directory");

const cfg = JsonlConfig.directory(rootDir.ok, {
  clock: Clock.system(),
  layout: JsonlLayout.singleLog(),
})
  .withSyncPolicy(SyncPolicy.data())
  .withRecoveryPolicy(RecoveryPolicy.repairTornTail());

const opened = await JsonlStore.open(cfg);
if (Result.isErr(opened)) throw new Error("Failed to open JSONL store");

const store = opened.ok;
try {
  const streamId = StreamId.parse("order-1");
  const eventId = EventId.parse("evt-1");
  const eventType = EventType.parse("order.created.v1");
  const payload = Payload.json({ total: 42 });
  if (
    Result.isOk(streamId) &&
    Result.isOk(eventId) &&
    Result.isOk(eventType) &&
    Result.isOk(payload)
  ) {
    await store.eventStore().append(streamId.ok, ExpectedVersion.noStream(), [
      ProposedEvent.create({
        eventId: eventId.ok,
        eventType: eventType.ok,
        payload: payload.ok,
      }),
    ]);
  }
} finally {
  await store.close();
}
```
