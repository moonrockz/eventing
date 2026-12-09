import {
  coreBridge,
  ClockWriteCoordinator,
  decodeAppendResultWire,
  decodeEventStoreErrorWire,
  decodeSnapshotWire,
  decodeStoredEventWire,
  encodeExpectedVersionWire,
  encodeProposedEventWire,
  encodeReadAllOptionsWire,
  encodeReadStreamOptionsWire,
  encodeSnapshotWire,
  inspectClock,
  type OpaqueHandle,
} from "../bridge/index.js";
import type {
  CheckpointStore,
  EventStore,
  SnapshotStore,
} from "../functional.js";
import {
  type AppendResult,
  Clock,
  type EventStoreError,
  type ExpectedVersion,
  type Payload,
  type ProposedEvent,
  type ReadAllOptions,
  type ReadStreamOptions,
  type Snapshot,
  type StoredEvent,
} from "../models.js";
import type {
  GlobalPosition,
  ProjectionName,
  StreamId,
  StreamType,
  StreamVersion,
} from "../primitives.js";
import { Result } from "../result.js";

export class InMemoryEventStore implements EventStore {
  readonly #handle: OpaqueHandle<"InMemoryEventStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;

  private constructor(
    handle: OpaqueHandle<"InMemoryEventStore">,
    clockCoordinator: ClockWriteCoordinator,
  ) {
    this.#handle = handle;
    this.#clockCoordinator = clockCoordinator;
  }

  static create(options?: { readonly clock?: Clock }): InMemoryEventStore {
    const clock = options?.clock ?? Clock.system();
    const spec = inspectClock(clock);
    const mode =
      spec.kind === "system"
        ? "system"
        : spec.kind === "fixed"
          ? "fixed"
          : "custom";
    const initial =
      spec.kind === "fixed" ? spec.timestamp.toString() : "0";
    const reply = coreBridge.inMemoryEventStoreNew(mode, initial);
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      throw new Error(`Failed to construct InMemoryEventStore: ${reply.json}`);
    }
    const handle = reply.handle;
    const coordinator = new ClockWriteCoordinator(clock, (millisStr) => {
      const res = coreBridge.inMemoryEventStoreSetClock(handle, millisStr);
      const parsed = JSON.parse(res.json) as { ok?: null; err?: unknown };
      if ("ok" in parsed) {
        return Result.ok(undefined);
      }
      return Result.err(decodeEventStoreErrorWire(parsed.err));
    });
    return new InMemoryEventStore(handle, coordinator);
  }

  async append(
    streamId: StreamId,
    expectedVersion: ExpectedVersion,
    events: readonly ProposedEvent[],
    options?: { readonly streamType?: StreamType },
  ): Promise<Result<AppendResult, EventStoreError>> {
    return this.#clockCoordinator.runWrite(() => {
      const blobs: Uint8Array[] = [];
      const req: Record<string, unknown> = {
        streamId,
        expectedVersion: encodeExpectedVersionWire(expectedVersion),
        events: events.map((ev) => encodeProposedEventWire(ev, blobs)),
      };
      if (options?.streamType !== undefined) {
        req["streamType"] = options.streamType;
      }
      const reply = coreBridge.inMemoryEventStoreAppend(
        this.#handle,
        JSON.stringify(req),
        blobs,
      );
      const parsed = JSON.parse(reply.json) as { ok?: unknown; err?: unknown };
      if ("ok" in parsed) {
        return Result.ok(decodeAppendResultWire(parsed.ok, reply.blobs));
      }
      return Result.err(decodeEventStoreErrorWire(parsed.err));
    });
  }

  async readStream(
    streamId: StreamId,
    options?: ReadStreamOptions,
  ): Promise<Result<readonly StoredEvent<Payload>[], EventStoreError>> {
    const req: Record<string, unknown> = {
      streamId,
      options: encodeReadStreamOptionsWire(options),
    };
    const reply = coreBridge.inMemoryEventStoreReadStream(
      this.#handle,
      JSON.stringify(req),
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: readonly unknown[];
      err?: unknown;
    };
    if ("ok" in parsed && parsed.ok !== undefined) {
      return Result.ok(
        Object.freeze(
          parsed.ok.map((ev) => decodeStoredEventWire(ev, reply.blobs)),
        ),
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async readAll(
    options?: ReadAllOptions,
  ): Promise<Result<readonly StoredEvent<Payload>[], EventStoreError>> {
    const reply = coreBridge.inMemoryEventStoreReadAll(
      this.#handle,
      JSON.stringify(encodeReadAllOptionsWire(options)),
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: readonly unknown[];
      err?: unknown;
    };
    if ("ok" in parsed && parsed.ok !== undefined) {
      return Result.ok(
        Object.freeze(
          parsed.ok.map((ev) => decodeStoredEventWire(ev, reply.blobs)),
        ),
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async streamVersion(
    streamId: StreamId,
  ): Promise<Result<StreamVersion | undefined, EventStoreError>> {
    const reply = coreBridge.inMemoryEventStoreStreamVersion(
      this.#handle,
      streamId,
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: string | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? (BigInt(parsed.ok) as StreamVersion)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }
}

export class InMemoryCheckpointStore implements CheckpointStore {
  readonly #handle: OpaqueHandle<"InMemoryCheckpointStore">;

  private constructor(handle: OpaqueHandle<"InMemoryCheckpointStore">) {
    this.#handle = handle;
  }

  static create(): InMemoryCheckpointStore {
    const reply = coreBridge.inMemoryCheckpointStoreNew();
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      throw new Error(
        `Failed to construct InMemoryCheckpointStore: ${reply.json}`,
      );
    }
    return new InMemoryCheckpointStore(reply.handle);
  }

  async load(
    projectionName: ProjectionName,
  ): Promise<Result<GlobalPosition | undefined, EventStoreError>> {
    const reply = coreBridge.inMemoryCheckpointStoreLoad(
      this.#handle,
      projectionName,
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: string | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? (BigInt(parsed.ok) as GlobalPosition)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async save(
    projectionName: ProjectionName,
    position: GlobalPosition,
  ): Promise<Result<void, EventStoreError>> {
    const reply = coreBridge.inMemoryCheckpointStoreSave(
      this.#handle,
      projectionName,
      position.toString(),
    );
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if ("ok" in parsed) {
      return Result.ok(undefined);
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }
}

export class InMemorySnapshotStore implements SnapshotStore {
  readonly #handle: OpaqueHandle<"InMemorySnapshotStore">;

  private constructor(handle: OpaqueHandle<"InMemorySnapshotStore">) {
    this.#handle = handle;
  }

  static create(): InMemorySnapshotStore {
    const reply = coreBridge.inMemorySnapshotStoreNew();
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      throw new Error(
        `Failed to construct InMemorySnapshotStore: ${reply.json}`,
      );
    }
    return new InMemorySnapshotStore(reply.handle);
  }

  async load(
    streamId: StreamId,
  ): Promise<Result<Snapshot | undefined, EventStoreError>> {
    const reply = coreBridge.inMemorySnapshotStoreLoad(this.#handle, streamId);
    const parsed = JSON.parse(reply.json) as {
      ok?: unknown | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? decodeSnapshotWire(parsed.ok, reply.blobs)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async save(snapshot: Snapshot): Promise<Result<void, EventStoreError>> {
    const blobs: Uint8Array[] = [];
    const encoded = encodeSnapshotWire(snapshot, blobs);
    const reply = coreBridge.inMemorySnapshotStoreSave(
      this.#handle,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if ("ok" in parsed) {
      return Result.ok(undefined);
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }
}
