import assert from "node:assert/strict";
import * as fs from "node:fs/promises";
import * as os from "node:os";
import * as path from "node:path";
import test from "node:test";
import { IDBFactory, IDBKeyRange } from "fake-indexeddb";
import {
  BatchSize,
  type CheckpointStore,
  Clock,
  ContentType,
  EventId,
  EventMetadata,
  type EventStore,
  EventType,
  ExpectedVersion,
  GlobalPosition,
  Payload,
  ProjectionName,
  ProposedEvent,
  ReadDirection,
  Result,
  SchemaVersion,
  Snapshot,
  type SnapshotStore,
  StreamId,
  StreamType,
  StreamVersion,
  Timestamp,
} from "@moonrockz/eventing";
import {
  InMemoryCheckpointStore,
  InMemoryEventStore,
  InMemorySnapshotStore,
} from "@moonrockz/eventing/memory";
import {
  IdbEnvironment,
  IndexedDbConfig,
  IndexedDbName,
  IndexedDbStore,
} from "@moonrockz/eventing-indexeddb";
import {
  JsonlConfig,
  JsonlLayout,
  JsonlRootDir,
  JsonlStore,
  SyncPolicy,
} from "@moonrockz/eventing-jsonl";
import { SqliteConfig, SqliteDatabase } from "@moonrockz/eventing-sqlite";

interface StoreHarness {
  readonly name: string;
  create(): Promise<{
    readonly events: EventStore;
    readonly checkpoints: CheckpointStore;
    readonly snapshots: SnapshotStore;
    close(): Promise<void>;
  }>;
}

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isOk(res)) {
    return res.ok;
  }
  throw new Error(`Expected ok result, got err: ${JSON.stringify(res.err)}`);
}

const FIXED_TS = unwrap(Timestamp.parse(1_700_000_000_000n));
let dbCounter = 0;

const HARNESSES: readonly StoreHarness[] = [
  {
    name: "InMemoryEventStore",
    async create() {
      const events = InMemoryEventStore.create({ clock: Clock.fixed(FIXED_TS) });
      const checkpoints = InMemoryCheckpointStore.create();
      const snapshots = InMemorySnapshotStore.create();
      return {
        events,
        checkpoints,
        snapshots,
        async close() {},
      };
    },
  },
  {
    name: "IndexedDbEventStore",
    async create() {
      dbCounter += 1;
      const env = IdbEnvironment.custom({
        indexedDB: new IDBFactory(),
        IDBKeyRange,
      });
      const cfg = unwrap(
        IndexedDbConfig.create({
          database: unwrap(IndexedDbName.parse(`conformance-idb-${dbCounter}`)),
          clock: Clock.fixed(FIXED_TS),
        }),
      );
      const store = unwrap(await IndexedDbStore.open(cfg, { env }));
      return {
        events: store.eventStore(),
        checkpoints: store.checkpointStore(),
        snapshots: store.snapshotStore(),
        async close() {
          store.close();
        },
      };
    },
  },
  {
    name: "JsonlEventStore(SingleLog)",
    async create() {
      const dir = await fs.mkdtemp(
        path.join(os.tmpdir(), "eventing-ts-conformance-jsonl-single-"),
      );
      const cfg = JsonlConfig.directory(
        unwrap(JsonlRootDir.parse(dir)),
        { clock: Clock.fixed(FIXED_TS), layout: JsonlLayout.singleLog() },
      ).withSyncPolicy(SyncPolicy.noSync());
      const store = unwrap(await JsonlStore.open(cfg));
      return {
        events: store.eventStore(),
        checkpoints: store.checkpointStore(),
        snapshots: store.snapshotStore(),
        async close() {
          await store.close();
          await fs.rm(dir, { recursive: true, force: true });
        },
      };
    },
  },
  {
    name: "JsonlEventStore(PerStream)",
    async create() {
      const dir = await fs.mkdtemp(
        path.join(os.tmpdir(), "eventing-ts-conformance-jsonl-perstream-"),
      );
      const cfg = JsonlConfig.directory(
        unwrap(JsonlRootDir.parse(dir)),
        { clock: Clock.fixed(FIXED_TS), layout: JsonlLayout.perStream() },
      ).withSyncPolicy(SyncPolicy.noSync());
      const store = unwrap(await JsonlStore.open(cfg));
      return {
        events: store.eventStore(),
        checkpoints: store.checkpointStore(),
        snapshots: store.snapshotStore(),
        async close() {
          await store.close();
          await fs.rm(dir, { recursive: true, force: true });
        },
      };
    },
  },
  {
    name: "SqliteEventStore",
    async create() {
      const db = unwrap(
        await SqliteDatabase.open(
          SqliteConfig.inMemory({ clock: Clock.fixed(FIXED_TS) }),
        ),
      );
      return {
        events: db.eventStore(),
        checkpoints: db.checkpointStore(),
        snapshots: db.snapshotStore(),
        async close() {
          await db.close();
        },
      };
    },
  },
];

function makeEvent(id: string, type: string, n: number): ProposedEvent {
  return ProposedEvent.create({
    eventId: unwrap(EventId.parse(id)),
    eventType: unwrap(EventType.parse(type)),
    payload: unwrap(Payload.json({ n })),
  });
}

for (const harness of HARNESSES) {
  test(`[conformance:${harness.name}] optimistic concurrency (Any, NoStream, StreamExists, Exact) and idempotent duplicate IDs`, async () => {
    const ctx = await harness.create();
    try {
      const s1 = unwrap(StreamId.parse("order-1"));
      const st = unwrap(StreamType.parse("order"));

      // Empty stream checks
      assert.equal(unwrap(await ctx.events.streamVersion(s1)), undefined);
      assert.deepEqual(unwrap(await ctx.events.readStream(s1)), []);

      // StreamExists fails on absent stream
      const missingErr = await ctx.events.append(
        s1,
        ExpectedVersion.streamExists(),
        [makeEvent("e-0", "order.created.v1", 0)],
        { streamType: st },
      );
      assert.ok(Result.isErr(missingErr));
      assert.ok("concurrencyConflict" in missingErr.err);

      // NoStream succeeds
      const r1 = unwrap(
        await ctx.events.append(
          s1,
          ExpectedVersion.noStream(),
          [
            makeEvent("e-1", "order.created.v1", 1),
            makeEvent("e-2", "order.updated.v1", 2),
          ],
          { streamType: st },
        ),
      );
      assert.equal(r1.nextExpectedVersion, 2n);
      assert.equal(r1.recordedEvents.length, 2);
      assert.equal(r1.recordedEvents[0]?.recordedAt, FIXED_TS);
      assert.equal(unwrap(await ctx.events.streamVersion(s1)), 2n);

      // NoStream fails on existing stream
      const existsErr = await ctx.events.append(
        s1,
        ExpectedVersion.noStream(),
        [makeEvent("e-3", "order.updated.v1", 3)],
      );
      assert.ok(Result.isErr(existsErr));
      assert.ok("concurrencyConflict" in existsErr.err);

      // Exact wrong version fails
      const wrongExact = await ctx.events.append(
        s1,
        ExpectedVersion.exact(unwrap(StreamVersion.parse(1n))),
        [makeEvent("e-3", "order.updated.v1", 3)],
      );
      assert.ok(Result.isErr(wrongExact));
      assert.ok("concurrencyConflict" in wrongExact.err);

      // Exact matching version succeeds
      const r2 = unwrap(
        await ctx.events.append(
          s1,
          ExpectedVersion.exact(unwrap(StreamVersion.parse(2n))),
          [makeEvent("e-3", "order.updated.v1", 3)],
        ),
      );
      assert.equal(r2.nextExpectedVersion, 3n);

      // StreamExists and Any succeed
      const r3 = unwrap(
        await ctx.events.append(s1, ExpectedVersion.streamExists(), [
          makeEvent("e-4", "order.updated.v1", 4),
        ]),
      );
      assert.equal(r3.nextExpectedVersion, 4n);
      const r4 = unwrap(
        await ctx.events.append(s1, ExpectedVersion.any(), [
          makeEvent("e-5", "order.updated.v1", 5),
        ]),
      );
      assert.equal(r4.nextExpectedVersion, 5n);

      // Idempotent duplicate event ID retry does not duplicate events
      const dup = unwrap(
        await ctx.events.append(
          s1,
          ExpectedVersion.noStream(),
          [
            makeEvent("e-1", "order.created.v1", 1),
            makeEvent("e-2", "order.updated.v1", 2),
          ],
          { streamType: st },
        ),
      );
      assert.equal(dup.recordedEvents.length, 2);
      assert.equal(dup.recordedEvents[0]?.eventId, "e-1");
      assert.equal(dup.recordedEvents[0]?.streamVersion, 1n);
      assert.equal(unwrap(await ctx.events.streamVersion(s1)), 5n);
    } finally {
      await ctx.close();
    }
  });

  test(`[conformance:${harness.name}] forward/backward stream reads, global readAll pagination, and streamType filtering`, async () => {
    const ctx = await harness.create();
    try {
      const sA = unwrap(StreamId.parse("acct-1"));
      const sB = unwrap(StreamId.parse("order-1"));
      const tAcct = unwrap(StreamType.parse("account"));
      const tOrder = unwrap(StreamType.parse("order"));

      unwrap(
        await ctx.events.append(
          sA,
          ExpectedVersion.noStream(),
          [
            makeEvent("a-1", "acct.v1", 1),
            makeEvent("a-2", "acct.v1", 2),
            makeEvent("a-3", "acct.v1", 3),
          ],
          { streamType: tAcct },
        ),
      );
      unwrap(
        await ctx.events.append(
          sB,
          ExpectedVersion.noStream(),
          [makeEvent("o-1", "order.v1", 10), makeEvent("o-2", "order.v1", 20)],
          { streamType: tOrder },
        ),
      );

      // Forward slice
      const fwd = unwrap(
        await ctx.events.readStream(sA, {
          fromVersion: unwrap(StreamVersion.parse(2n)),
          batchSize: unwrap(BatchSize.parse(2)),
          direction: ReadDirection.forward(),
        }),
      );
      assert.deepEqual(
        fwd.map((e) => e.eventId),
        ["a-2", "a-3"],
      );

      // Backward slice
      const bwd = unwrap(
        await ctx.events.readStream(sA, {
          batchSize: unwrap(BatchSize.parse(2)),
          direction: ReadDirection.backward(),
        }),
      );
      assert.deepEqual(
        bwd.map((e) => e.eventId),
        ["a-3", "a-2"],
      );

      // Global readAll pagination
      const page1 = unwrap(
        await ctx.events.readAll({
          batchSize: unwrap(BatchSize.parse(2)),
        }),
      );
      assert.equal(page1.length, 2);
      const afterPos = page1[1]?.globalPosition;
      assert.ok(afterPos !== undefined);
      const page2 = unwrap(
        await ctx.events.readAll({
          afterPosition: afterPos,
          batchSize: unwrap(BatchSize.parse(10)),
        }),
      );
      assert.equal(page2.length, 3);
      assert.deepEqual(
        [...page1, ...page2].map((e) => e.eventId),
        ["a-1", "a-2", "a-3", "o-1", "o-2"],
      );

      // streamType filtering
      const ordersOnly = unwrap(
        await ctx.events.readAll({ streamType: tOrder }),
      );
      assert.deepEqual(
        ordersOnly.map((e) => e.eventId),
        ["o-1", "o-2"],
      );
    } finally {
      await ctx.close();
    }
  });

  test(`[conformance:${harness.name}] binary/JSON immutability, __proto__ metadata, checkpoints, and snapshots`, async () => {
    const ctx = await harness.create();
    try {
      const s1 = unwrap(StreamId.parse("imm-1"));
      const ct = unwrap(ContentType.parse("application/octet-stream"));
      const inputBytes = new Uint8Array([1, 2, 3, 4]);
      const meta = EventMetadata.empty()
        .withCustom("__proto__", "safe-value")
        .withCustom("tenant", "alpha");

      unwrap(
        await ctx.events.append(s1, ExpectedVersion.noStream(), [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("imm-json")),
            eventType: unwrap(EventType.parse("imm.json.v1")),
            payload: unwrap(Payload.json({ nested: { x: 1 } })),
            metadata: meta,
          }),
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("imm-bin")),
            eventType: unwrap(EventType.parse("imm.bin.v1")),
            payload: Payload.binary(inputBytes, ct),
          }),
        ]),
      );
      inputBytes[0] = 99;

      const read = unwrap(await ctx.events.readStream(s1));
      assert.equal(read.length, 2);
      assert.equal(read[0]?.metadata.get("__proto__"), "safe-value");
      assert.equal(read[0]?.metadata.get("tenant"), "alpha");
      assert.ok(read[0] && "json" in read[0].data);
      if (read[0] && "json" in read[0].data) {
        assert.ok(Object.isFrozen(read[0].data.json));
      }
      assert.ok(read[1] && "binary" in read[1].data);
      if (read[1] && "binary" in read[1].data) {
        const b1 = read[1].data.binary.toBytes();
        assert.deepEqual(Array.from(b1), [1, 2, 3, 4]);
        b1[0] = 42;
        assert.deepEqual(
          Array.from(read[1].data.binary.toBytes()),
          [1, 2, 3, 4],
        );
      }

      // Checkpoints
      const pName = unwrap(ProjectionName.parse("proj-alpha"));
      assert.equal(unwrap(await ctx.checkpoints.load(pName)), undefined);
      unwrap(
        await ctx.checkpoints.save(
          pName,
          unwrap(GlobalPosition.parse(2n)),
        ),
      );
      assert.equal(unwrap(await ctx.checkpoints.load(pName)), 2n);
      unwrap(
        await ctx.checkpoints.save(
          pName,
          unwrap(GlobalPosition.parse(5n)),
        ),
      );
      assert.equal(unwrap(await ctx.checkpoints.load(pName)), 5n);

      // Snapshots (JSON then overwrite with binary)
      assert.equal(unwrap(await ctx.snapshots.load(s1)), undefined);
      unwrap(
        await ctx.snapshots.save(
          Snapshot.create({
            streamId: s1,
            streamVersion: unwrap(StreamVersion.parse(1n)),
            schemaVersion: unwrap(SchemaVersion.parse(1)),
            payload: unwrap(Payload.json({ balance: 100 })),
            recordedAt: FIXED_TS,
          }),
        ),
      );
      const snap1 = unwrap(await ctx.snapshots.load(s1));
      assert.ok(snap1 !== undefined);
      assert.equal(snap1.streamVersion, 1n);
      assert.deepEqual(snap1.payload, { json: { balance: 100 } });

      unwrap(
        await ctx.snapshots.save(
          Snapshot.create({
            streamId: s1,
            streamVersion: unwrap(StreamVersion.parse(2n)),
            schemaVersion: unwrap(SchemaVersion.parse(2)),
            payload: Payload.binary(new Uint8Array([7, 8]), ct),
            recordedAt: FIXED_TS,
          }),
        ),
      );
      const snap2 = unwrap(await ctx.snapshots.load(s1));
      assert.ok(snap2 !== undefined);
      assert.equal(snap2.streamVersion, 2n);
      assert.equal(snap2.schemaVersion, 2);
      assert.ok("binary" in snap2.payload);
      if ("binary" in snap2.payload) {
        assert.deepEqual(Array.from(snap2.payload.binary.toBytes()), [7, 8]);
      }
    } finally {
      await ctx.close();
    }
  });
}
