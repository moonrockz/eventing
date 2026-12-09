import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  BatchSize,
  CatchUpRunner,
  Decider,
  DeciderRunner,
  EncodedEvent,
  EventCodec,
  EventId,
  type EventStore,
  type EventStoreError,
  EventType,
  ExpectedVersion,
  Payload,
  ProjectionName,
  ProposedEvent,
  projectStream,
  Result,
  RetryPolicy,
  SnapshotCodec,
  SnapshotConfig,
  SnapshotPolicy,
  StreamId,
  StreamType,
  StreamVersion,
  Timestamp,
  Upcaster,
  View,
} from "@moonrockz/eventing";
import {
  InMemoryCheckpointStore,
  InMemoryEventStore,
  InMemorySnapshotStore,
} from "@moonrockz/eventing/memory";
import { FakeClock, SequentialIdGenerator } from "@moonrockz/eventing/testing";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isErr(res)) {
    throw new Error(`Expected Ok, got Err: ${JSON.stringify(res.err)}`);
  }
  return res.ok;
}

type CounterCmd = { readonly increment: number } | { readonly noop: true };
type CounterEvt = { readonly incremented: number };

const counterDecider = Decider.create<CounterCmd, number, CounterEvt, string>({
  initial: 0,
  decide: (cmd) => {
    if ("noop" in cmd) return Result.ok([]);
    if (cmd.increment <= 0) return Result.err("non-positive");
    return Result.ok([{ incremented: cmd.increment }]);
  },
  evolve: (state, evt) => state + evt.incremented,
});

const incType = unwrap(EventType.parse("Incremented"));
const legacyType = unwrap(EventType.parse("IncrementedV0"));

const counterCodec = EventCodec.create<CounterEvt>({
  encode: (evt) =>
    Result.ok(
      EncodedEvent.create({
        eventType: incType,
        payload: unwrap(Payload.json({ delta: evt.incremented })),
      }),
    ),
  decode: (eventType, payload) => {
    if (eventType !== incType || !("json" in payload)) {
      return Result.err({ unknownEventType: { eventType } });
    }
    return Result.ok({
      incremented: (payload.json as { delta: number }).delta,
    });
  },
});

const legacyUpcaster = Upcaster.forEventType(legacyType, (payload) => {
  if (!("json" in payload)) {
    return Result.err({
      upcastFailed: { eventType: legacyType, reason: "expected json" },
    });
  }
  const by = (payload.json as { by: number }).by;
  return Result.ok([incType, unwrap(Payload.json({ delta: by }))] as const);
});

const counterSnapshotCodec = SnapshotCodec.create<number>({
  encode: (state) => Result.ok(unwrap(Payload.json({ value: state }))),
  decode: (payload) => {
    if (!("json" in payload)) {
      return Result.err({
        encodeFailed: { reason: "expected json snapshot" },
      });
    }
    return Result.ok((payload.json as { value: number }).value);
  },
});

/**
 * Mirrors key behavioral scenarios from `tests/core-acceptance/` so TypeScript
 * `DeciderRunner`, `CatchUpRunner`, and `projectStream` stay in parity with MoonBit.
 */
describe("TypeScript core-acceptance parity", () => {
  it("retries once on ConcurrencyConflict and saves due snapshots", async () => {
    const fakeClock = FakeClock.create(unwrap(Timestamp.parse(1000n)));
    const inner = InMemoryEventStore.create({ clock: fakeClock.clock() });
    const snapshots = InMemorySnapshotStore.create();
    const streamId = unwrap(StreamId.parse("counter-retry"));
    const streamType = unwrap(StreamType.parse("counter"));

    let injectedConflict = false;
    const racingStore: EventStore = {
      async append(sid, expected, events, opts) {
        if (!injectedConflict) {
          injectedConflict = true;
          // Simulate a concurrent writer appending before our first attempt lands.
          const concurrent = await inner.append(
            sid,
            ExpectedVersion.noStream(),
            [
              ProposedEvent.create({
                eventId: unwrap(EventId.parse("concurrent-1")),
                eventType: incType,
                payload: unwrap(Payload.json({ delta: 5 })),
              }),
            ],
            opts,
          );
          assert.ok(Result.isOk(concurrent));
        }
        return inner.append(sid, expected, events, opts);
      },
      readStream: (sid, opts) => inner.readStream(sid, opts),
      readAll: (opts) => inner.readAll(opts),
      streamVersion: (sid) => inner.streamVersion(sid),
    };

    const runner = DeciderRunner.create({
      store: racingStore,
      decider: counterDecider,
      codec: counterCodec,
      idGenerator: SequentialIdGenerator.defaultGenerator().idGenerator(),
      streamType,
      retryPolicy: unwrap(RetryPolicy.parse(3)),
      snapshots: SnapshotConfig.create({
        store: snapshots,
        codec: counterSnapshotCodec,
        clock: fakeClock.clock(),
        policy: unwrap(SnapshotPolicy.every(2)),
      }),
    });

    const outcome = unwrap(await runner.execute(streamId, { increment: 7 }));
    assert.ok("accepted" in outcome);
    assert.equal(outcome.accepted.state, 12);
    assert.equal(outcome.accepted.events.length, 1);

    const savedSnap = unwrap(await snapshots.load(streamId));
    assert.ok(savedSnap !== undefined);
    assert.equal(savedSnap.streamVersion, 2n);

    // NoOp and Rejected skip append
    const noopOut = unwrap(await runner.execute(streamId, { noop: true }));
    assert.ok("noOp" in noopOut && noopOut.noOp.state === 12);
    const rejOut = unwrap(await runner.execute(streamId, { increment: -3 }));
    assert.ok("rejected" in rejOut && rejOut.rejected.rejection === "non-positive");
    assert.equal(unwrap(await inner.streamVersion(streamId)), 2n);
  });

  it("exhausts RetryPolicy on persistent ConcurrencyConflict", async () => {
    const inner = InMemoryEventStore.create();
    const streamId = unwrap(StreamId.parse("counter-exhaust"));
    const alwaysConflict: EventStore = {
      async append(sid, expected) {
        const err: EventStoreError = {
          concurrencyConflict: {
            streamId: sid,
            expected,
            actual: StreamVersion.first(),
          },
        };
        return Result.err(err);
      },
      readStream: (sid, opts) => inner.readStream(sid, opts),
      readAll: (opts) => inner.readAll(opts),
      streamVersion: (sid) => inner.streamVersion(sid),
    };

    const runner = DeciderRunner.create({
      store: alwaysConflict,
      decider: counterDecider,
      codec: counterCodec,
      idGenerator: SequentialIdGenerator.defaultGenerator().idGenerator(),
      retryPolicy: unwrap(RetryPolicy.parse(2)),
    });

    const res = await runner.execute(streamId, { increment: 1 });
    assert.ok(Result.isErr(res) && "concurrencyConflict" in res.err);
  });

  it("CatchUpRunner paginates batches, upcasts legacy events, filters streamType, and resumes from checkpoint", async () => {
    const store = InMemoryEventStore.create();
    const checkpoints = InMemoryCheckpointStore.create();
    const streamType = unwrap(StreamType.parse("counter"));
    const otherType = unwrap(StreamType.parse("other"));
    const s1 = unwrap(StreamId.parse("c-1"));
    const s2 = unwrap(StreamId.parse("o-1"));

    unwrap(
      await store.append(
        s1,
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("leg-1")),
            eventType: legacyType,
            payload: unwrap(Payload.json({ by: 10 })),
          }),
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("cur-2")),
            eventType: incType,
            payload: unwrap(Payload.json({ delta: 5 })),
          }),
        ],
        { streamType },
      ),
    );
    unwrap(
      await store.append(
        s2,
        ExpectedVersion.noStream(),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("oth-1")),
            eventType: incType,
            payload: unwrap(Payload.json({ delta: 999 })),
          }),
        ],
        { streamType: otherType },
      ),
    );

    const seen: number[] = [];
    const catchUp = CatchUpRunner.create({
      store,
      checkpoints,
      projectionName: unwrap(ProjectionName.parse("counter-sum")),
      batchSize: unwrap(BatchSize.parse(1)),
      codec: counterCodec,
      upcaster: legacyUpcaster,
      streamType,
      handler: (batch) => {
        for (const ev of batch) {
          seen.push(ev.data.incremented);
        }
        return Result.ok(undefined);
      },
    });

    const run1 = unwrap(await catchUp.catchUpAll());
    assert.equal(run1.eventsProcessed, 2);
    assert.deepEqual(seen, [10, 5]);

    // Append one more event and confirm second run resumes strictly after checkpoint
    unwrap(
      await store.append(
        s1,
        ExpectedVersion.exact(unwrap(StreamVersion.parse(2n))),
        [
          ProposedEvent.create({
            eventId: unwrap(EventId.parse("cur-3")),
            eventType: incType,
            payload: unwrap(Payload.json({ delta: 8 })),
          }),
        ],
        { streamType },
      ),
    );

    const run2 = unwrap(await catchUp.catchUpAll());
    assert.equal(run2.eventsProcessed, 1);
    assert.deepEqual(seen, [10, 5, 8]);

    // projectStream folds with upcaster
    const view = View.create<number, CounterEvt>({
      initial: 0,
      evolve: (s, e) => s + e.incremented,
    });
    const projected = unwrap(
      await projectStream({
        store,
        streamId: s1,
        view,
        codec: counterCodec,
        upcaster: legacyUpcaster,
        batchSize: unwrap(BatchSize.parse(2)),
      }),
    );
    assert.equal(projected, 23);
  });
});
