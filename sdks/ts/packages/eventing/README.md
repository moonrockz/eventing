# `@moonrockz/eventing`

Zero-dependency TypeScript ESM bindings for [`moonrockz/eventing`](https://moonrockz.github.io/eventing/), backed directly by the MoonBit functional core.

## Installation

```shell
npm install @moonrockz/eventing
```

## Entry Points

- `@moonrockz/eventing`: Opaque branded domain primitives (`StreamId`, `StreamVersion`, `GlobalPosition`, `Timestamp`, etc.) with smart constructors returning externally tagged `Result<T, E>` (`{ ok } | { err }`), immutable `Payload` and `EventMetadata`, `Decider`, `View`, `Reactor`, `EventCodec`, `Upcaster`, `SnapshotCodec`, `SnapshotPolicy`, `DeciderRunner`, `CatchUpRunner`, and `projectStream`.
- `@moonrockz/eventing/memory`: `InMemoryEventStore`, `InMemoryCheckpointStore`, and `InMemorySnapshotStore`.
- `@moonrockz/eventing/testing`: `given`, `FakeClock`, and `SequentialIdGenerator`.
- `@moonrockz/eventing/bridge`: Low-level versioned `BridgeReply` (`WIRE_VERSION = 1`) for sibling storage adapters and Scala.js hosts.

## Quick Example

```ts
import {
  Clock,
  Decider,
  DeciderRunner,
  EncodedEvent,
  EventCodec,
  EventType,
  Payload,
  Result,
  StreamId,
} from "@moonrockz/eventing";
import { InMemoryEventStore } from "@moonrockz/eventing/memory";
import { SequentialIdGenerator } from "@moonrockz/eventing/testing";

type Cmd = { readonly deposit: number };
type Evt = { readonly deposited: number };

const decider = Decider.create<Cmd, number, Evt, string>({
  initial: 0,
  decide: (cmd) =>
    cmd.deposit > 0
      ? Result.ok([{ deposited: cmd.deposit }])
      : Result.err("amount must be positive"),
  evolve: (balance, evt) => balance + evt.deposited,
});

const depositedType = EventType.parse("Deposited");
if (Result.isErr(depositedType)) throw new Error("invalid event type");

const codec = EventCodec.create<Evt>({
  encode: (evt) => {
    const payload = Payload.json({ amount: evt.deposited });
    if (Result.isErr(payload)) {
      return Result.err({ encodeFailed: { reason: payload.err.invalidJsonValue.reason } });
    }
    return Result.ok(EncodedEvent.create({ eventType: depositedType.ok, payload: payload.ok }));
  },
  decode: (eventType, payload) => {
    if (eventType !== depositedType.ok || !("json" in payload)) {
      return Result.err({ unknownEventType: { eventType } });
    }
    const amount = (payload.json as { amount: number }).amount;
    return Result.ok({ deposited: amount });
  },
});

const store = InMemoryEventStore.create({ clock: Clock.system() });
const runner = DeciderRunner.create({
  store,
  decider,
  codec,
  idGenerator: SequentialIdGenerator.defaultGenerator().idGenerator(),
});

const streamId = StreamId.parse("account-1");
if (Result.isOk(streamId)) {
  const outcome = await runner.execute(streamId.ok, { deposit: 50 });
  console.log(outcome);
}
```
