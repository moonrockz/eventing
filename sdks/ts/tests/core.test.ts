import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, it } from "node:test";
import {
  BatchSize,
  CausationId,
  Clock,
  ContentType,
  CorrelationId,
  Decider,
  EncodedEvent,
  EventCodec,
  EventId,
  EventMetadata,
  EventType,
  ExpectedVersion,
  GlobalPosition,
  INT32_MAX,
  INT32_MIN,
  INT64_MAX,
  Payload,
  PayloadKind,
  ProjectionName,
  projectStream,
  ProposedEvent,
  Reactor,
  ReadDirection,
  Result,
  RetryPolicy,
  SchemaVersion,
  Snapshot,
  SnapshotCodec,
  SnapshotPolicy,
  SnapshotVersion,
  StreamId,
  StreamType,
  StreamVersion,
  Timestamp,
  Upcaster,
  version,
  View,
} from "@moonrockz/eventing";
import {
  coreBridge,
  decodeAppendResultWire,
  decodeCodecErrorWire,
  decodeEventStoreErrorWire,
  decodeExpectedVersionWire,
  decodeMetadataWire,
  decodePayloadWire,
  decodeSnapshotWire,
  decodeStoredEventWire,
  encodeEventStoreErrorWire,
  encodeExpectedVersionWire,
  encodeMetadataWire,
  encodePayloadWire,
  encodeReadAllOptionsWire,
  encodeReadStreamOptionsWire,
  encodeSnapshotWire,
  type OpaqueHandle,
  WIRE_VERSION,
} from "@moonrockz/eventing/bridge";
import {
  InMemoryCheckpointStore,
  InMemoryEventStore,
  InMemorySnapshotStore,
} from "@moonrockz/eventing/memory";
import {
  FakeClock,
  given,
  SequentialIdGenerator,
} from "@moonrockz/eventing/testing";

function unwrap<T, E>(res: Result<T, E>): T {
  if (Result.isErr(res)) {
    throw new Error(`Expected Ok, got Err: ${JSON.stringify(res.err)}`);
  }
  return res.ok;
}

describe("@moonrockz/eventing core primitives and immutability", () => {
  it("exposes workspace version and WIRE_VERSION = 1", () => {
    assert.match(version(), /^\d+\.\d+\.\d+$/);
    assert.equal(WIRE_VERSION, 1);
    assert.equal(coreBridge.wireVersion, 1);
    assert.equal(coreBridge.version(), version());
  });

  it("validates all 15 opaque primitives and rejects invalid boundaries", () => {
    // 8 string primitives
    const stringParsers: readonly ((
      input: string,
    ) => Result<string, { readonly empty: unknown } | { readonly surroundingWhitespace: unknown } | { readonly controlCharacter: unknown } | { readonly tooLong: unknown }>)[] = [
      StreamId.parse,
      StreamType.parse,
      EventId.parse,
      EventType.parse,
      CorrelationId.parse,
      CausationId.parse,
      ProjectionName.parse,
    ];
    for (const parse of stringParsers) {
      assert.ok(Result.isOk(parse("valid-1")));
      const empty = parse("");
      assert.ok(Result.isErr(empty) && "empty" in empty.err);
      const ws = parse(" padded ");
      assert.ok(Result.isErr(ws) && "surroundingWhitespace" in ws.err);
      const ctrl = parse("bad\nchar");
      assert.ok(Result.isErr(ctrl) && "controlCharacter" in ctrl.err);
    }

    assert.ok(Result.isOk(ContentType.parse("application/octet-stream")));
    const badCt = ContentType.parse("not-a-mime");
    assert.ok(Result.isErr(badCt) && "invalidFormat" in badCt.err);

    // 4 Int64 primitives
    const large = 9007199254740993n;
    assert.equal(unwrap(StreamVersion.parse(large)), large);
    assert.equal(unwrap(GlobalPosition.parse(INT64_MAX)), INT64_MAX);
    assert.equal(unwrap(SnapshotVersion.parse(large)), large);
    assert.equal(unwrap(Timestamp.parse(0n)), 0n);
    assert.equal(unwrap(Timestamp.parse(INT64_MAX)), INT64_MAX);

    const int64Parsers: readonly ((
      value: bigint,
    ) => Result<bigint, { readonly nonPositive: unknown } | { readonly outOfRange: unknown }>)[] = [
      StreamVersion.parse,
      GlobalPosition.parse,
      SnapshotVersion.parse,
    ];
    for (const parse of int64Parsers) {
      const zero = parse(0n);
      assert.ok(Result.isErr(zero) && "nonPositive" in zero.err);
      const neg = parse(-1n);
      assert.ok(Result.isErr(neg) && "nonPositive" in neg.err);
      const overflow = parse(2n ** 63n);
      assert.ok(Result.isErr(overflow) && "outOfRange" in overflow.err);
      const underflow = parse(-(2n ** 64n));
      assert.ok(Result.isErr(underflow) && "outOfRange" in underflow.err);
    }

    const negTs = Timestamp.parse(-1n);
    assert.ok(Result.isErr(negTs) && "negative" in negTs.err);
    const overTs = Timestamp.parse(2n ** 63n);
    assert.ok(Result.isErr(overTs) && "outOfRange" in overTs.err);

    // 3 Int32 primitives
    assert.equal(unwrap(SchemaVersion.parse(1)), 1);
    assert.equal(unwrap(BatchSize.parse(100)), 100);
    assert.equal(unwrap(RetryPolicy.parse(5)), 5);

    for (const bad of [NaN, Infinity, 1.5, INT32_MAX + 1, INT32_MIN - 1]) {
      const s = SchemaVersion.parse(bad);
      assert.ok(Result.isErr(s) && "invalidInteger" in s.err);
      const b = BatchSize.parse(bad);
      assert.ok(Result.isErr(b) && "invalidInteger" in b.err);
      const r = RetryPolicy.parse(bad);
      assert.ok(Result.isErr(r) && "invalidInteger" in r.err);
    }
    const zeroRetry = RetryPolicy.parse(0);
    assert.ok(
      Result.isErr(zeroRetry) && "nonPositiveMaxAttempts" in zeroRetry.err,
    );
  });

  it("checks Result.isOk by key presence even for falsy values", () => {
    assert.equal(Result.isOk(Result.ok(0)), true);
    assert.equal(Result.isOk(Result.ok("")), true);
    assert.equal(Result.isOk(Result.ok(false)), true);
    assert.equal(Result.isOk(Result.ok(undefined)), true);
    assert.equal(Result.isOk(Result.err("boom")), false);
  });

  it("deeply isolates BinaryPayload, JsonValue, and EventMetadata (__proto__ safe)", () => {
    const backing = new Uint8Array([10, 20, 30, 40, 50]);
    const slice = backing.subarray(1, 4);
    const ct = unwrap(ContentType.parse("application/octet-stream"));
    const payload = Payload.binary(slice, ct);
    // Mutating original slice does not affect payload
    slice[0] = 99;
    assert.ok("binary" in payload);
    const read1 = payload.binary.toBytes();
    assert.deepEqual(Array.from(read1), [20, 30, 40]);
    // Mutating returned bytes does not affect future reads
    read1[1] = 88;
    assert.deepEqual(Array.from(payload.binary.toBytes()), [20, 30, 40]);

    // JsonValue deep freeze & rejection of NaN
    const sourceObj = { nested: { count: 1 } };
    const frozenRes = Payload.json(sourceObj);
    assert.ok(Result.isOk(frozenRes) && "json" in frozenRes.ok);
    sourceObj.nested.count = 999;
    const frozenPayload = frozenRes.ok.json as { nested: { count: number } };
    assert.equal(frozenPayload.nested.count, 1);
    assert.throws(() => {
      frozenPayload.nested.count = 2;
    });
    assert.ok(Result.isErr(Payload.json({ bad: Number.NaN })));

    // EventMetadata __proto__ safety and isolation
    const customMap = new Map<string, string>([
      ["__proto__", "safe"],
      ["tenant", "acme"],
    ]);
    const meta = EventMetadata.create({ custom: customMap });
    customMap.set("tenant", "mutated");
    assert.equal(meta.get("__proto__"), "safe");
    assert.equal(meta.get("tenant"), "acme");
    assert.equal(({} as Record<string, unknown>)["polluted"], undefined);
  });

  it("matches committed golden wire vectors identically across every section", () => {
    const rawVectors = JSON.parse(
      readFileSync(
        new URL("../../../../bindings/js/wire/vectors.json", import.meta.url),
        "utf8",
      ),
    ) as Record<string, unknown>;

    assert.equal(rawVectors["wireVersion"], WIRE_VERSION);
    assert.deepEqual(rawVectors["unitOk"], { ok: null });

    // Every expectedVersion key (any, noStream, streamExists, exactLarge)
    const ev = rawVectors["expectedVersions"] as Record<string, unknown>;
    for (const key of Object.keys(ev)) {
      const decoded = decodeExpectedVersionWire(ev[key]);
      assert.deepEqual(encodeExpectedVersionWire(decoded), ev[key]);
    }
    const decodedExact = decodeExpectedVersionWire(ev["exactLarge"]);
    assert.ok("exact" in decodedExact);
    assert.equal(decodedExact.exact, 9007199254740993n);

    // Every readDirection key (forward, backward)
    const dirs = rawVectors["readDirections"] as Record<string, unknown>;
    assert.deepEqual(dirs["forward"], ReadDirection.forward());
    assert.deepEqual(dirs["backward"], ReadDirection.backward());

    // readStreamOptions & readAllOptions
    assert.deepEqual(
      encodeReadStreamOptionsWire({
        fromVersion: unwrap(StreamVersion.parse(5n)),
        direction: ReadDirection.backward(),
        batchSize: unwrap(BatchSize.parse(50)),
      }),
      rawVectors["readStreamOptions"],
    );
    assert.deepEqual(
      encodeReadAllOptionsWire({
        afterPosition: unwrap(GlobalPosition.parse(9007199254740993n)),
        streamType: unwrap(StreamType.parse("account")),
        batchSize: unwrap(BatchSize.parse(25)),
      }),
      rawVectors["readAllOptions"],
    );

    // metadata
    const metaRaw = rawVectors["metadata"];
    const meta = decodeMetadataWire(metaRaw);
    assert.equal(meta.get("__proto__"), "safe");
    assert.deepEqual(encodeMetadataWire(meta), metaRaw);

    // Every payload key (json & binary)
    const payloads = rawVectors["payloads"] as Record<string, unknown>;
    const blobsIn = [new Uint8Array([0xde, 0xad, 0xbe, 0xef])];
    for (const key of Object.keys(payloads)) {
      const decoded = decodePayloadWire(payloads[key], blobsIn);
      const blobsOut: Uint8Array[] = [];
      assert.deepEqual(encodePayloadWire(decoded, blobsOut), payloads[key]);
      if (key === "binary") {
        assert.deepEqual(Array.from(blobsOut[0]!), [0xde, 0xad, 0xbe, 0xef]);
      }
    }
    assert.throws(
      () => decodePayloadWire(payloads["binary"], []),
      /Missing wire binary blob sidecar/,
    );

    // storedEvent & appendResult
    const se = decodeStoredEventWire(rawVectors["storedEvent"], blobsIn);
    assert.equal(se.streamVersion, 9007199254740993n);
    assert.equal(se.globalPosition, 9223372036854775807n);
    const ar = decodeAppendResultWire(rawVectors["appendResult"], blobsIn);
    assert.equal(ar.streamId, "account-1");
    assert.equal(ar.nextExpectedVersion, 9007199254740993n);
    assert.equal(ar.lastGlobalPosition, 9223372036854775807n);
    assert.equal(ar.recordedEvents.length, 1);

    // snapshot & snapshotPolicies
    const snap = decodeSnapshotWire(rawVectors["snapshot"], blobsIn);
    const snapBlobs: Uint8Array[] = [];
    assert.deepEqual(
      encodeSnapshotWire(snap, snapBlobs),
      rawVectors["snapshot"],
    );
    const policies = rawVectors["snapshotPolicies"] as Record<string, unknown>;
    assert.deepEqual(policies["never"], SnapshotPolicy.never());
    assert.deepEqual(policies["always"], SnapshotPolicy.always());
    assert.deepEqual(policies["every"], unwrap(SnapshotPolicy.every(100)));

    // primitiveErrors (exact wire JSON via bridge + typed TS Result)
    const primErrs = rawVectors["primitiveErrors"] as Record<string, unknown>;
    assert.deepEqual(
      (JSON.parse(coreBridge.parsePrimitive("streamId", JSON.stringify("")).json) as { err?: unknown }).err,
      primErrs["streamIdEmpty"],
    );
    assert.deepEqual(
      (JSON.parse(coreBridge.parsePrimitive("streamVersion", JSON.stringify("0")).json) as { err?: unknown }).err,
      primErrs["streamVersionNonPositive"],
    );
    assert.deepEqual(
      (JSON.parse(coreBridge.parsePrimitive("timestamp", JSON.stringify("-1")).json) as { err?: unknown }).err,
      primErrs["timestampNegative"],
    );
    assert.deepEqual(
      (JSON.parse(coreBridge.parsePrimitive("batchSize", JSON.stringify(0)).json) as { err?: unknown }).err,
      primErrs["batchSizeNonPositive"],
    );

    // Every eventStoreError & codecError key
    const errs = rawVectors["eventStoreErrors"] as Record<string, unknown>;
    for (const key of Object.keys(errs)) {
      const decoded = decodeEventStoreErrorWire(errs[key]);
      assert.deepEqual(encodeEventStoreErrorWire(decoded), errs[key]);
    }
    const codecErrs = rawVectors["codecErrors"] as Record<string, unknown>;
    for (const key of Object.keys(codecErrs)) {
      const decoded = decodeCodecErrorWire(codecErrs[key]);
      assert.deepEqual(decoded, codecErrs[key]);
    }

    // Adapter sections exist
    assert.ok(typeof rawVectors["indexeddb"] === "object");
    assert.ok(typeof rawVectors["jsonl"] === "object");
    assert.ok(typeof rawVectors["sqlite"] === "object");
  });

  it("defensively freezes untyped JSON payloads, freezes Clock instances, and rejects forged handles across FFI", () => {
    const rawObj = { nested: { a: 1 } };
    const pe = ProposedEvent.create({
      eventId: unwrap(EventId.parse("def-1")),
      eventType: unwrap(EventType.parse("Def")),
      payload: { json: rawObj } as unknown as Payload,
    });
    rawObj.nested.a = 999;
    assert.ok("json" in pe.payload);
    if ("json" in pe.payload) {
      assert.ok(Object.isFrozen(pe.payload.json));
      assert.deepEqual(pe.payload.json, { nested: { a: 1 } });
    }

    const fixedClock = Clock.fixed(unwrap(Timestamp.parse(123n)));
    assert.ok(Object.isFrozen(fixedClock));

    const forged = {
      __kind: "InMemoryEventStore",
      __inner: 42,
    } as unknown as OpaqueHandle<"InMemoryEventStore">;
    const reply = coreBridge.inMemoryEventStoreStreamVersion(forged, "s-1");
    const parsed = JSON.parse(reply.json) as {
      err?: { storageError?: { reason?: string } };
    };
    assert.ok(parsed.err?.storageError?.reason);
    assert.match(parsed.err.storageError.reason, /invalid handle kind/);
  });

  it("compares EventMetadata contents in BDD assertions and skips stream replay at INT64_MAX snapshot version", async () => {
    const metaA = EventMetadata.empty().withCustom("tenant", "a");
    const metaB = EventMetadata.empty().withCustom("tenant", "b");
    const metaDecider = Decider.create<string, number, { readonly meta: EventMetadata }, string>({
      initial: 0,
      decide: (_cmd, _s) => Result.ok([{ meta: metaA }]),
      evolve: (s, _e) => s + 1,
    });
    assert.ok(Result.isOk(given(metaDecider, []).when("go").thenEvents([{ meta: metaA }])));
    assert.ok(Result.isErr(given(metaDecider, []).when("go").thenEvents([{ meta: metaB }])));

    // Restoring a snapshot at INT64_MAX skips tail stream replay instead of replaying from v1
    const store = InMemoryEventStore.create();
    const snapStore = InMemorySnapshotStore.create();
    const sid = unwrap(StreamId.parse("max-ver-stream"));
    const et = unwrap(EventType.parse("Inc"));
    unwrap(
      await store.append(sid, ExpectedVersion.noStream(), [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("inc-1")),
          eventType: et,
          payload: unwrap(Payload.json({ delta: 5 })),
        }),
      ]),
    );
    const maxVersion = unwrap(StreamVersion.parse(INT64_MAX));
    unwrap(
      await snapStore.save(
        Snapshot.create({
          streamId: sid,
          streamVersion: maxVersion,
          payload: unwrap(Payload.json({ total: 100 })),
          recordedAt: unwrap(Timestamp.parse(1000n)),
        }),
      ),
    );
    const incCodec = EventCodec.create<number>({
      encode: (n) =>
        Result.ok(
          EncodedEvent.create({
            eventType: et,
            payload: unwrap(Payload.json({ delta: n })),
          }),
        ),
      decode: (_type, payload) => {
        if ("json" in payload && typeof payload.json === "object" && payload.json !== null && !Array.isArray(payload.json)) {
          return Result.ok(Number((payload.json as Record<string, unknown>)["delta"] ?? 0));
        }
        return Result.err({ malformedPayload: { eventType: et, reason: "bad" } });
      },
    });
    const snapCodec = SnapshotCodec.create<number>({
      encode: (state: number) =>
        Result.ok(unwrap(Payload.json({ total: state }))),
      decode: (payload: Payload) => {
        if ("json" in payload && typeof payload.json === "object" && payload.json !== null && !Array.isArray(payload.json)) {
          return Result.ok(Number((payload.json as Record<string, unknown>)["total"] ?? 0));
        }
        return Result.err({ malformedPayload: { eventType: et, reason: "bad snapshot" } });
      },
    });
    const sumView = View.create<number, number>({
      initial: 0,
      evolve: (s, d) => s + d,
    });
    // Must stay 100 (NOT 105 from replaying inc-1!)
    const projected = unwrap(
      await projectStream({
        store,
        streamId: sid,
        view: sumView,
        codec: incCodec,
        snapshots: { store: snapStore, codec: snapCodec },
      }),
    );
    assert.equal(projected, 100);
  });

  it("handles Clock.custom concurrent writes safely and fails closed on throw", async () => {
    let tick = 100n;
    const store = InMemoryEventStore.create({
      clock: Clock.custom(() => {
        tick += 10n;
        return unwrap(Timestamp.parse(tick));
      }),
    });
    const s1 = unwrap(StreamId.parse("clock-s1"));
    const s2 = unwrap(StreamId.parse("clock-s2"));
    const et = unwrap(EventType.parse("Tick"));
    const p = unwrap(Payload.json({ ok: true }));

    const [r1, r2] = await Promise.all([
      store.append(s1, ExpectedVersion.noStream(), [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-1")),
          eventType: et,
          payload: p,
        }),
      ]),
      store.append(s2, ExpectedVersion.noStream(), [
        ProposedEvent.create({
          eventId: unwrap(EventId.parse("e-2")),
          eventType: et,
          payload: p,
        }),
      ]),
    ]);
    assert.ok(Result.isOk(r1));
    assert.ok(Result.isOk(r2));
    assert.equal(r1.ok.recordedEvents[0]!.recordedAt, 110n);
    assert.equal(r2.ok.recordedEvents[0]!.recordedAt, 120n);

    // Throwing custom clock fails closed before writing any event
    const throwingStore = InMemoryEventStore.create({
      clock: Clock.custom(() => {
        throw new Error("clock exploded");
      }),
    });
    const failed = await throwingStore.append(s1, ExpectedVersion.noStream(), [
      ProposedEvent.create({
        eventId: unwrap(EventId.parse("e-fail")),
        eventType: et,
        payload: p,
      }),
    ]);
    assert.ok(Result.isErr(failed) && "storageError" in failed.err);
    assert.match(failed.err.storageError.reason, /clock exploded/);
    const v = await throwingStore.streamVersion(s1);
    assert.ok(Result.isOk(v) && v.ok === undefined);
  });

  it("supports Decider, View, Reactor, Upcaster, BDD given(), and FakeClock", () => {
    type Cmd = { readonly add: number };
    type Evt = { readonly added: number };
    const decider = Decider.create<Cmd, number, Evt, string>({
      initial: 0,
      decide: (cmd, state) => {
        if (cmd.add < 0) return Result.err("negative");
        if (cmd.add === 0) return Result.ok([]);
        if (state + cmd.add > 100) return Result.err("limit");
        return Result.ok([{ added: cmd.add }]);
      },
      evolve: (s, e) => s + e.added,
      isTerminal: (s) => s >= 100,
    });

    assert.ok(
      Result.isOk(
        given(decider, [{ added: 10 }])
          .when({ add: 25 })
          .thenEvents([{ added: 25 }]),
      ),
    );
    assert.ok(
      Result.isOk(given(decider, [{ added: 10 }]).when({ add: 0 }).thenNoEvents()),
    );
    assert.ok(
      Result.isOk(given(decider, [{ added: 90 }]).when({ add: 20 }).thenRejected("limit")),
    );
    const mismatch = given(decider, [])
      .when({ add: 5 })
      .thenEvents([{ added: 9 }]);
    assert.ok(Result.isErr(mismatch) && "eventsMismatch" in mismatch.err);

    const view = View.create<number, Evt>({
      initial: 0,
      evolve: (s, e) => s + e.added,
    });
    assert.equal(view.fold([{ added: 3 }, { added: 4 }]), 7);

    const reactor = Reactor.create<Evt, Cmd>((e) =>
      e.added > 5 ? [{ add: 1 }] : [],
    );
    assert.deepEqual(reactor.react({ added: 10 }), [{ add: 1 }]);

    const fc = FakeClock.create(unwrap(Timestamp.parse(500n)));
    assert.ok(Result.isOk(fc.advance(250n)));
    assert.equal(fc.now(), 750n);
    const negAdv = fc.advance(-1n);
    assert.ok(Result.isErr(negAdv) && "negativeDelta" in negAdv.err);

    const ids = unwrap(SequentialIdGenerator.create("acc-"));
    assert.equal(ids.next(), "acc-1");
    assert.equal(ids.next(), "acc-2");
    assert.equal(ids.generatedCount, 2n);

    // Upcaster + EventCodec + SnapshotPolicy
    const v1Type = unwrap(EventType.parse("AddedV1"));
    const v2Type = unwrap(EventType.parse("AddedV2"));
    const up = Upcaster.forEventType(v1Type, (payload) => {
      if (!("json" in payload)) {
        return Result.err({
          payloadMismatch: {
            eventType: v1Type,
            expected: PayloadKind.json(),
            actual: PayloadKind.binary(),
          },
        });
      }
      const n = (payload.json as { n: number }).n;
      const p2 = unwrap(Payload.json({ amount: n * 2 }));
      return Result.ok([v2Type, p2] as const);
    });
    const codec = EventCodec.create<Evt>({
      encode: (e) =>
        Result.ok(
          EncodedEvent.create({
            eventType: v2Type,
            payload: unwrap(Payload.json({ amount: e.added })),
          }),
        ),
      decode: (et, payload) => {
        if (et !== v2Type || !("json" in payload)) {
          return Result.err({ unknownEventType: { eventType: et } });
        }
        return Result.ok({
          added: (payload.json as { amount: number }).amount,
        });
      },
    }).withUpcaster(up);
    assert.deepEqual(
      unwrap(codec.decode(v1Type, unwrap(Payload.json({ n: 7 })))),
      { added: 14 },
    );

    const every3 = unwrap(SnapshotPolicy.every(3));
    assert.equal(
      SnapshotPolicy.shouldSnapshot(every3, {
        newVersion: unwrap(StreamVersion.parse(3n)),
      }),
      true,
    );
    assert.equal(
      SnapshotPolicy.shouldSnapshot(every3, {
        previousSnapshotVersion: unwrap(StreamVersion.parse(3n)),
        newVersion: unwrap(StreamVersion.parse(5n)),
      }),
      false,
    );

    // Direct bridge defensive checks
    const cp = InMemoryCheckpointStore.create();
    const ss = InMemorySnapshotStore.create();
    assert.ok(cp !== undefined && ss !== undefined);
    const badFloat = coreBridge.parsePrimitive("batchSize", "1.5");
    assert.ok(badFloat.json.includes("storageError"));
  });
});
