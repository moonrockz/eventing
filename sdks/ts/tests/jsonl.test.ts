import assert from "node:assert/strict";
import * as fs from "node:fs/promises";
import * as os from "node:os";
import * as path from "node:path";
import test from "node:test";
import {
  Clock,
  ContentType,
  EventId,
  EventMetadata,
  EventType,
  ExpectedVersion,
  GlobalPosition,
  Payload,
  ProjectionName,
  ProposedEvent,
  Result,
  SchemaVersion,
  Snapshot,
  StreamId,
  StreamType,
  StreamVersion,
  Timestamp,
} from "@moonrockz/eventing";
import {
  JsonlConfig,
  JsonlLayout,
  JsonlRootDir,
  JsonlStore,
  LockTimeout,
  RecoveryPolicy,
  StaleLockTtl,
  SyncPolicy,
} from "@moonrockz/eventing-jsonl";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isOk(res)) {
    return res.ok;
  }
  throw new Error(`Expected ok result, got err: ${JSON.stringify(res.err)}`);
}

async function withTempDir(fn: (dir: string) => Promise<void>): Promise<void> {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "eventing-ts-jsonl-"));
  try {
    await fn(dir);
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
}

test("JSONL config smart constructors validate bounds and reject invalid inputs", () => {
  assert.ok(Result.isErr(JsonlRootDir.parse("")));
  assert.ok(Result.isErr(JsonlRootDir.parse("   ")));
  assert.ok(Result.isErr(JsonlRootDir.parse("dir\nname")));
  const okDir = unwrap(JsonlRootDir.parse("/tmp/events"));
  assert.equal(okDir, "/tmp/events");

  assert.ok(Result.isErr(LockTimeout.parse(-1)));
  assert.ok(Result.isErr(LockTimeout.parse(1.5)));
  assert.equal(unwrap(LockTimeout.parse(5000)), 5000);

  assert.ok(Result.isErr(StaleLockTtl.parse(100)));
  assert.equal(unwrap(StaleLockTtl.parse(30_000)), 30_000);
});

for (const [label, layout] of [
  ["SingleLog", JsonlLayout.singleLog()],
  ["PerStream", JsonlLayout.perStream()],
] as const) {
  test(`JSONL ${label} persists JSON and binary events, checkpoints, and snapshots across reopen`, async () => {
    await withTempDir(async (dir) => {
      const rootDir = unwrap(JsonlRootDir.parse(dir));
      const ts = unwrap(Timestamp.parse(1_700_000_000_000n));
      const cfg = JsonlConfig.directory(rootDir, {
        clock: Clock.fixed(ts),
        layout,
      })
        .withSyncPolicy(SyncPolicy.noSync())
        .withRecoveryPolicy(RecoveryPolicy.repairTornTail());

      const streamId = unwrap(StreamId.parse("order-1"));
      const streamType = unwrap(StreamType.parse("order"));
      const ct = unwrap(ContentType.parse("application/octet-stream"));
      const proj = unwrap(ProjectionName.parse("orders-read-model"));

      const store1 = unwrap(await JsonlStore.open(cfg));
      assert.equal(store1.isClosed(), false);
      const appendRes = unwrap(
        await store1.eventStore().append(
          streamId,
          ExpectedVersion.noStream(),
          [
            ProposedEvent.create({
              eventId: unwrap(EventId.parse("evt-1")),
              eventType: unwrap(EventType.parse("order.created.v1")),
              payload: unwrap(Payload.json({ total: 120 })),
              metadata: EventMetadata.empty().withCustom("tenant", "acme"),
            }),
            ProposedEvent.create({
              eventId: unwrap(EventId.parse("evt-2")),
              eventType: unwrap(EventType.parse("order.blob.v1")),
              payload: Payload.binary(new Uint8Array([1, 2, 3, 4]), ct),
            }),
          ],
          { streamType },
        ),
      );
      assert.equal(appendRes.nextExpectedVersion, 2n);
      assert.equal(appendRes.recordedEvents.length, 2);

      unwrap(
        await store1
          .checkpointStore()
          .save(proj, unwrap(GlobalPosition.parse(2n))),
      );
      unwrap(
        await store1.snapshotStore().save(
          Snapshot.create({
            streamId,
            streamVersion: unwrap(StreamVersion.parse(2n)),
            schemaVersion: unwrap(SchemaVersion.parse(1)),
            payload: Payload.binary(new Uint8Array([9, 8, 7]), ct),
            recordedAt: ts,
          }),
        ),
      );

      await store1.close();
      assert.equal(store1.isClosed(), true);

      // Reopen and verify exact persistence
      const store2 = unwrap(await JsonlStore.open(cfg));
      try {
        const readBack = unwrap(
          await store2.eventStore().readStream(streamId),
        );
        assert.equal(readBack.length, 2);
        assert.equal(readBack[0]?.streamVersion, 1n);
        assert.equal(readBack[0]?.globalPosition, 1n);
        assert.equal(readBack[0]?.metadata.get("tenant"), "acme");
        assert.deepEqual(readBack[0]?.data, { json: { total: 120 } });
        assert.equal(readBack[1]?.streamVersion, 2n);
        assert.equal(readBack[1]?.globalPosition, 2n);
        assert.ok(readBack[1] && "binary" in readBack[1].data);
        if (readBack[1] && "binary" in readBack[1].data) {
          assert.deepEqual(
            Array.from(readBack[1].data.binary.toBytes()),
            [1, 2, 3, 4],
          );
        }

        assert.equal(
          unwrap(await store2.checkpointStore().load(proj)),
          2n,
        );
        const snap = unwrap(await store2.snapshotStore().load(streamId));
        assert.ok(snap !== undefined);
        assert.equal(snap.streamVersion, 2n);
        assert.ok("binary" in snap.payload);
        if ("binary" in snap.payload) {
          assert.deepEqual(Array.from(snap.payload.binary.toBytes()), [9, 8, 7]);
        }
      } finally {
        await store2.close();
      }
    });
  });
}

test("JSONL detects layout mismatch and handles torn tail under RepairTornTail vs Strict", async () => {
  await withTempDir(async (dir) => {
    const rootDir = unwrap(JsonlRootDir.parse(dir));
    const singleCfg = JsonlConfig.directory(rootDir, {
      clock: Clock.fixed(unwrap(Timestamp.parse(1000n))),
      layout: JsonlLayout.singleLog(),
    });
    const store = unwrap(await JsonlStore.open(singleCfg));
    unwrap(
      await store
        .eventStore()
        .append(
          unwrap(StreamId.parse("s-1")),
          ExpectedVersion.noStream(),
          [
            ProposedEvent.create({
              eventId: unwrap(EventId.parse("e-1")),
              eventType: unwrap(EventType.parse("t.v1")),
              payload: unwrap(Payload.json({ ok: true })),
            }),
          ],
        ),
    );
    await store.close();

    // Reopening with PerStream returns layoutMismatch
    const mismatch = await JsonlStore.open(
      JsonlConfig.directory(rootDir, { layout: JsonlLayout.perStream() }),
    );
    assert.ok(Result.isErr(mismatch));
    assert.ok("layoutMismatch" in mismatch.err);

    // Append a torn line to events.jsonl
    await fs.appendFile(path.join(dir, "events.jsonl"), '{"partial":true');

    // Strict rejects corruptLog
    const strictOpen = await JsonlStore.open(
      singleCfg.withRecoveryPolicy(RecoveryPolicy.strict()),
    );
    assert.ok(Result.isErr(strictOpen));
    assert.ok("corruptLog" in strictOpen.err);

    // RepairTornTail repairs and reads the committed event
    const repaired = unwrap(
      await JsonlStore.open(
        singleCfg.withRecoveryPolicy(RecoveryPolicy.repairTornTail()),
      ),
    );
    try {
      const evs = unwrap(
        await repaired
          .eventStore()
          .readStream(unwrap(StreamId.parse("s-1"))),
      );
      assert.equal(evs.length, 1);
    } finally {
      await repaired.close();
    }
  });
});

test("JSONL Clock.custom serializes concurrent appends and checkpoint saves and fails closed on throw", async () => {
  await withTempDir(async (dir) => {
    const rootDir = unwrap(JsonlRootDir.parse(dir));
    let ticks = 1000n;
    let shouldThrow = false;
    const clock = Clock.custom(() => {
      if (shouldThrow) {
        throw new Error("clock unavailable");
      }
      ticks += 100n;
      return unwrap(Timestamp.parse(ticks));
    });
    const store = unwrap(
      await JsonlStore.open(JsonlConfig.directory(rootDir, { clock })),
    );
    try {
      const es = store.eventStore();
      const cs = store.checkpointStore();
      const [r1, r2, r3] = await Promise.all([
        es.append(
          unwrap(StreamId.parse("c-1")),
          ExpectedVersion.noStream(),
          [
            ProposedEvent.create({
              eventId: unwrap(EventId.parse("c-e-1")),
              eventType: unwrap(EventType.parse("tick.v1")),
              payload: unwrap(Payload.json({ n: 1 })),
            }),
          ],
        ),
        es.append(
          unwrap(StreamId.parse("c-2")),
          ExpectedVersion.noStream(),
          [
            ProposedEvent.create({
              eventId: unwrap(EventId.parse("c-e-2")),
              eventType: unwrap(EventType.parse("tick.v1")),
              payload: unwrap(Payload.json({ n: 2 })),
            }),
          ],
        ),
        cs.save(
          unwrap(ProjectionName.parse("p-1")),
          unwrap(GlobalPosition.parse(1n)),
        ),
      ]);
      const a1 = unwrap(r1);
      const a2 = unwrap(r2);
      unwrap(r3);
      assert.equal(a1.recordedEvents[0]?.recordedAt, 1100n);
      assert.equal(a2.recordedEvents[0]?.recordedAt, 1200n);

      shouldThrow = true;
      const failed = await es.append(
        unwrap(StreamId.parse("c-3")),
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("c-e-3")),
            eventType: unwrap(EventType.parse("tick.v1")),
            payload: unwrap(Payload.json({ n: 3 })),
          }),
        ],
      );
      assert.ok(Result.isErr(failed));
      assert.ok("storageError" in failed.err);
      assert.match(failed.err.storageError.reason, /clock unavailable/);
    } finally {
      await store.close();
    }
  });
});
