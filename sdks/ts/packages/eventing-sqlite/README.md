# `@moonrockz/eventing-sqlite`

Node.js SQLite (`@sqlite.org/sqlite-wasm`) `EventStore`, `CheckpointStore`, `SnapshotStore`, and atomic synchronous inline projections adapter for [`@moonrockz/eventing`](../eventing/README.md).

## Requirements

- Node.js `>= 22.12.0`
- `@moonrockz/eventing` (exact version peer dependency)
- `@sqlite.org/sqlite-wasm` (`3.54.1-build1` peer dependency)

> **Note on `MOONSQLITE_ENGINE`:** When `process.env.MOONSQLITE_ENGINE` is unset, `SqliteDatabase.open` automatically locates `@sqlite.org/sqlite-wasm`'s `dist/` directory and sets `process.env.MOONSQLITE_ENGINE` in the current Node.js process (which is process-global and inherited by spawned child processes). On the JS target, only `SqliteConfig.inMemory(...)` is supported; `SqliteConfig.file(...)` returns `{ err: { unsupportedTargetStorage: { target: "js", reason } } }`.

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
  SqliteConfig,
  SqliteDatabase,
  SqliteValue,
} from "@moonrockz/eventing-sqlite";

const opened = await SqliteDatabase.open(
  SqliteConfig.inMemory({ clock: Clock.system() }),
);
if (Result.isErr(opened)) throw new Error("Failed to open SQLite database");

const db = opened.ok;
try {
  await db.execute(
    "CREATE TABLE counts (stream_id TEXT PRIMARY KEY, n INTEGER NOT NULL) STRICT",
  );
  const store = db.eventStore().withInlineProjection((tx, events) => {
    for (const ev of events) {
      const res = tx.execute(
        "INSERT INTO counts (stream_id, n) VALUES (?, 1) ON CONFLICT(stream_id) DO UPDATE SET n = n + 1",
        [SqliteValue.text(ev.streamId)],
      );
      if (Result.isErr(res)) return res;
    }
    return Result.ok(undefined);
  });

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
    await store.append(streamId.ok, ExpectedVersion.noStream(), [
      ProposedEvent.create({
        eventId: eventId.ok,
        eventType: eventType.ok,
        payload: payload.ok,
      }),
    ]);
  }
} finally {
  await db.close();
}
```
