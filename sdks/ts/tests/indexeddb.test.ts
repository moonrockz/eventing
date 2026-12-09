import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { IDBFactory, IDBKeyRange } from "fake-indexeddb";
import {
  Clock,
  ContentType,
  EventId,
  EventType,
  ExpectedVersion,
  Payload,
  ProposedEvent,
  Result,
  StreamId,
  Timestamp,
} from "@moonrockz/eventing";
import {
  BroadcastChannelName,
  IdbDurability,
  IdbEnvironment,
  IdbProjectionKey,
  IdbProjectionOp,
  IdbProjectionValue,
  IndexedDbConfig,
  IndexedDbName,
  IndexedDbSchemaVersion,
  IndexedDbStore,
  ObjectStoreName,
  ProjectionStoreSpec,
} from "@moonrockz/eventing-indexeddb";
import {
  indexedDbBridge,
  WIRE_VERSION,
} from "@moonrockz/eventing-indexeddb/bridge";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isErr(res)) {
    throw new Error(`Expected Ok, got Err: ${JSON.stringify(res.err)}`);
  }
  return res.ok;
}

function fakeEnv(): IdbEnvironment {
  return IdbEnvironment.custom({
    indexedDB: new IDBFactory(),
    IDBKeyRange,
  });
}

describe("@moonrockz/eventing-indexeddb (fake-indexeddb)", () => {
  it("validates IndexedDB config primitives and returns typed unavailable error", async () => {
    assert.equal(WIRE_VERSION, 1);
    assert.equal(indexedDbBridge.wireVersion, 1);

    const reserved = ObjectStoreName.parse("eventing_events");
    assert.ok(Result.isErr(reserved) && "reservedStoreName" in reserved.err);

    const badVer = IndexedDbSchemaVersion.parse(0n);
    assert.ok(Result.isErr(badVer) && "invalidSchemaVersion" in badVer.err);

    const maxVer = IndexedDbSchemaVersion.parse(9007199254740991n);
    assert.ok(Result.isOk(maxVer));
    const overVer = IndexedDbSchemaVersion.parse(9007199254740992n);
    assert.ok(Result.isErr(overVer) && "invalidSchemaVersion" in overVer.err);

    const cfg = unwrap(
      IndexedDbConfig.create({
        database: unwrap(IndexedDbName.parse("unavail-db")),
      }),
    );
    const openRes = await IndexedDbStore.open(cfg, {
      env: IdbEnvironment.unavailable(),
    });
    assert.ok(Result.isErr(openRes) && "unavailable" in openRes.err);
    assert.ok(typeof openRes.err.unavailable.reason === "string");
  });

  it("runs sequential inline projections (B observes A), recovers from throws/thenables, and shares close state", async () => {
    const projStore = unwrap(ObjectStoreName.parse("balances"));
    const cfg = unwrap(
      IndexedDbConfig.create({
        database: unwrap(IndexedDbName.parse("proj-db")),
        durability: IdbDurability.strict(),
        projectionStores: [ProjectionStoreSpec.create(projStore)],
        broadcastChannel: unwrap(BroadcastChannelName.parse("proj-bc")),
      }),
    );
    const baseStore = unwrap(
      await IndexedDbStore.open(cfg, { env: fakeEnv() }),
    );
    try {
      const withA = baseStore.withInlineProjection({
        keysToRead: (events) =>
          events.map((e) => IdbProjectionKey.create(projStore, e.streamId)),
        project: (events, snap) => {
          const ev = events[0]!;
          const prev = snap.get(IdbProjectionKey.create(projStore, ev.streamId));
          const cur =
            prev !== undefined && "json" in prev
              ? (prev.json as { total: number }).total
              : 0;
          const next = unwrap(IdbProjectionValue.json({ total: cur + 10 }));
          return Result.ok([IdbProjectionOp.put(projStore, ev.streamId, next)]);
        },
      });
      const withAB = withA.withInlineProjection({
        keysToRead: (events) =>
          events.map((e) => IdbProjectionKey.create(projStore, e.streamId)),
        project: (events, snap) => {
          const ev = events[0]!;
          // Projection B must observe Projection A's write (+10) in the same tx!
          const fromA = snap.get(
            IdbProjectionKey.create(projStore, ev.streamId),
          );
          const total =
            fromA !== undefined && "json" in fromA
              ? (fromA.json as { total: number }).total
              : -1;
          const doubled = unwrap(
            IdbProjectionValue.json({ total: total * 2 }),
          );
          return Result.ok([
            IdbProjectionOp.put(projStore, ev.streamId, doubled),
          ]);
        },
      });

      const streamId = unwrap(StreamId.parse("acc-1"));
      const et = unwrap(EventType.parse("Deposited"));
      const ct = unwrap(ContentType.parse("application/octet-stream"));
      unwrap(
        await withAB.eventStore().append(streamId, ExpectedVersion.noStream(), [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("e-1")),
            eventType: et,
            payload: Payload.binary(new Uint8Array([1, 2, 3]), ct),
          }),
        ]),
      );

      const readProj = unwrap(await withAB.readProjection(projStore, streamId));
      assert.ok(readProj !== undefined && "json" in readProj);
      assert.deepEqual(readProj.json, { total: 20 });

      // Throwing callback aborts cleanly without breaking subsequent appends
      const withThrow = baseStore.withInlineProjection({
        project: () => {
          throw new Error("boom in projection");
        },
      });
      const throwRes = await withThrow
        .eventStore()
        .append(streamId, ExpectedVersion.exact(1n as never), [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("e-throw")),
            eventType: et,
            payload: unwrap(Payload.json({ x: 1 })),
          }),
        ]);
      assert.ok(Result.isErr(throwRes) && "storageError" in throwRes.err);
      assert.match(throwRes.err.storageError.reason, /boom in projection/);

      // Thenable callback rejected cleanly
      const withAsync = baseStore.withInlineProjection({
        project: (() => Promise.resolve(Result.ok([]))) as never,
      });
      const asyncRes = await withAsync
        .eventStore()
        .append(streamId, ExpectedVersion.exact(1n as never), [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("e-async")),
            eventType: et,
            payload: unwrap(Payload.json({ x: 2 })),
          }),
        ]);
      assert.ok(Result.isErr(asyncRes) && "storageError" in asyncRes.err);
      assert.match(asyncRes.err.storageError.reason, /Promise\/thenable/);

      // Store remains usable after aborted transactions
      const stillGood = await baseStore
        .eventStore()
        .streamVersion(streamId);
      assert.ok(Result.isOk(stillGood) && stillGood.ok === 1n);

      // Closing derived handle closes shared underlying store
      withAB.close();
      assert.equal(baseStore.isClosed(), true);
      assert.equal(withA.isClosed(), true);
      assert.deepEqual(baseStore.closeReason(), { explicit: {} });
    } finally {
      baseStore.close();
    }
  });

  it("serializes concurrent Clock.custom appends cleanly across derived views", async () => {
    let tick = 500n;
    const cfg = unwrap(
      IndexedDbConfig.create({
        database: unwrap(IndexedDbName.parse("clock-idb")),
        clock: Clock.custom(() => {
          tick += 50n;
          return unwrap(Timestamp.parse(tick));
        }),
      }),
    );
    const store = unwrap(await IndexedDbStore.open(cfg, { env: fakeEnv() }));
    const view = store.withInlineProjection({
      project: () => Result.ok([]),
    });
    try {
      const et = unwrap(EventType.parse("Tick"));
      const p = unwrap(Payload.json({ ok: true }));
      const [r1, r2] = await Promise.all([
        store
          .eventStore()
          .append(
            unwrap(StreamId.parse("s-1")),
            ExpectedVersion.noStream(),
            [
              ProposedEvent.create({
                eventId: unwrap(EventId.parse("e-1")),
                eventType: et,
                payload: p,
              }),
            ],
          ),
        view
          .eventStore()
          .append(
            unwrap(StreamId.parse("s-2")),
            ExpectedVersion.noStream(),
            [
              ProposedEvent.create({
                eventId: unwrap(EventId.parse("e-2")),
                eventType: et,
                payload: p,
              }),
            ],
          ),
      ]);
      assert.ok(Result.isOk(r1));
      assert.ok(Result.isOk(r2));
      const ts = [
        r1.ok.recordedEvents[0]!.recordedAt,
        r2.ok.recordedEvents[0]!.recordedAt,
      ].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
      assert.deepEqual(ts, [550n, 600n]);
    } finally {
      store.close();
    }
  });
});
