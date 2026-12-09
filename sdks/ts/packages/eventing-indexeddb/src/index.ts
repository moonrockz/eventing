import {
  type AppendResult,
  BinaryValue,
  type CheckpointStore,
  Clock,
  cloneAndFreezeJson,
  type EventStore,
  type EventStoreError,
  type ExpectedVersion,
  type GlobalPosition,
  INT64_MAX,
  INT64_MIN,
  type JsonValidationError,
  type JsonValue,
  type Payload,
  type ProjectionName,
  type ProposedEvent,
  type ReadAllOptions,
  type ReadStreamOptions,
  Result,
  type Snapshot,
  type SnapshotStore,
  type StoredEvent,
  type StreamId,
  type StreamType,
  type StreamVersion,
} from "@moonrockz/eventing";
import {
  ClockWriteCoordinator,
  decodeAppendResultWire,
  decodeEventStoreErrorWire,
  decodeSnapshotWire,
  decodeStoredEventWire,
  encodeEventStoreErrorWire,
  encodeExpectedVersionWire,
  encodeProposedEventWire,
  encodeReadAllOptionsWire,
  encodeReadStreamOptionsWire,
  encodeSnapshotWire,
  inspectClock,
  type OpaqueHandle,
} from "@moonrockz/eventing/bridge";
import { indexedDbBridge, type RawIdbEnvSpec } from "./bridge/index.js";

export const MAX_INDEXEDDB_SCHEMA_VERSION = 9007199254740991n;

declare const indexedDbNameBrand: unique symbol;
declare const objectStoreNameBrand: unique symbol;
declare const indexedDbSchemaVersionBrand: unique symbol;
declare const broadcastChannelNameBrand: unique symbol;

export type IndexedDbName = string & {
  readonly [indexedDbNameBrand]: "IndexedDbName";
};
export type ObjectStoreName = string & {
  readonly [objectStoreNameBrand]: "ObjectStoreName";
};
export type IndexedDbSchemaVersion = bigint & {
  readonly [indexedDbSchemaVersionBrand]: "IndexedDbSchemaVersion";
};
export type BroadcastChannelName = string & {
  readonly [broadcastChannelNameBrand]: "BroadcastChannelName";
};

export type IndexedDbConfigError =
  | { readonly emptyName: { readonly field: string } }
  | {
      readonly controlCharacter: {
        readonly field: string;
        readonly input: string;
      };
    }
  | { readonly reservedStoreName: { readonly name: string } }
  | { readonly invalidSchemaVersion: { readonly value: bigint } }
  | { readonly duplicateStoreName: { readonly name: string } };

export type IndexedDbOpenError =
  | { readonly unavailable: { readonly reason: string } }
  | {
      readonly unsupportedSchemaVersion: {
        readonly found: number;
        readonly maxSupported: number;
      };
    }
  | {
      readonly versionTooLow: {
        readonly requested: bigint;
        readonly existing: bigint;
      };
    }
  | { readonly blocked: { readonly reason: string } }
  | { readonly upgradeAborted: { readonly reason: string } }
  | { readonly missingProjectionStore: { readonly name: ObjectStoreName } }
  | { readonly missingEventingStores: { readonly reason: string } }
  | { readonly storageError: { readonly reason: string } };

export type IdbDurability =
  | { readonly strict: Record<string, never> }
  | { readonly relaxed: Record<string, never> }
  | { readonly default: Record<string, never> };

export type IndexedDbCloseReason =
  | { readonly explicit: Record<string, never> }
  | { readonly versionChange: Record<string, never> }
  | { readonly abnormal: Record<string, never> };

const UNIT_OBJ: Record<string, never> = Object.freeze({});

export const IdbDurability = {
  strict(): IdbDurability {
    return Object.freeze({ strict: UNIT_OBJ });
  },
  relaxed(): IdbDurability {
    return Object.freeze({ relaxed: UNIT_OBJ });
  },
  default(): IdbDurability {
    return Object.freeze({ default: UNIT_OBJ });
  },
} as const;

function decodeConfigErrorWire(rawErr: unknown): IndexedDbConfigError {
  const o = rawErr as Record<string, Record<string, unknown>>;
  if ("emptyName" in o && o["emptyName"]) {
    return Object.freeze({
      emptyName: Object.freeze({ field: o["emptyName"]["field"] as string }),
    });
  }
  if ("controlCharacter" in o && o["controlCharacter"]) {
    return Object.freeze({
      controlCharacter: Object.freeze({
        field: o["controlCharacter"]["field"] as string,
        input: o["controlCharacter"]["input"] as string,
      }),
    });
  }
  if ("reservedStoreName" in o && o["reservedStoreName"]) {
    return Object.freeze({
      reservedStoreName: Object.freeze({
        name: o["reservedStoreName"]["name"] as string,
      }),
    });
  }
  if ("invalidSchemaVersion" in o && o["invalidSchemaVersion"]) {
    return Object.freeze({
      invalidSchemaVersion: Object.freeze({
        value: BigInt(o["invalidSchemaVersion"]["value"] as string),
      }),
    });
  }
  if ("duplicateStoreName" in o && o["duplicateStoreName"]) {
    return Object.freeze({
      duplicateStoreName: Object.freeze({
        name: o["duplicateStoreName"]["name"] as string,
      }),
    });
  }
  return Object.freeze({
    emptyName: Object.freeze({ field: JSON.stringify(rawErr) }),
  });
}

function decodeOpenErrorWire(rawErr: unknown): IndexedDbOpenError {
  const o = rawErr as Record<string, Record<string, unknown>>;
  if ("unavailable" in o && o["unavailable"]) {
    return Object.freeze({
      unavailable: Object.freeze({
        reason: o["unavailable"]["reason"] as string,
      }),
    });
  }
  if ("unsupportedSchemaVersion" in o && o["unsupportedSchemaVersion"]) {
    return Object.freeze({
      unsupportedSchemaVersion: Object.freeze({
        found: o["unsupportedSchemaVersion"]["found"] as number,
        maxSupported: o["unsupportedSchemaVersion"]["maxSupported"] as number,
      }),
    });
  }
  if ("versionTooLow" in o && o["versionTooLow"]) {
    return Object.freeze({
      versionTooLow: Object.freeze({
        requested: BigInt(o["versionTooLow"]["requested"] as string),
        existing: BigInt(o["versionTooLow"]["existing"] as string),
      }),
    });
  }
  if ("blocked" in o && o["blocked"]) {
    return Object.freeze({
      blocked: Object.freeze({ reason: o["blocked"]["reason"] as string }),
    });
  }
  if ("upgradeAborted" in o && o["upgradeAborted"]) {
    return Object.freeze({
      upgradeAborted: Object.freeze({
        reason: o["upgradeAborted"]["reason"] as string,
      }),
    });
  }
  if ("missingProjectionStore" in o && o["missingProjectionStore"]) {
    return Object.freeze({
      missingProjectionStore: Object.freeze({
        name: o["missingProjectionStore"]["name"] as ObjectStoreName,
      }),
    });
  }
  if ("missingEventingStores" in o && o["missingEventingStores"]) {
    return Object.freeze({
      missingEventingStores: Object.freeze({
        reason: o["missingEventingStores"]["reason"] as string,
      }),
    });
  }
  if ("storageError" in o && o["storageError"]) {
    return Object.freeze({
      storageError: Object.freeze({
        reason: o["storageError"]["reason"] as string,
      }),
    });
  }
  return Object.freeze({
    storageError: Object.freeze({ reason: JSON.stringify(rawErr) }),
  });
}

function parseIdbString<T extends string>(
  kind: string,
  input: string,
): Result<T, IndexedDbConfigError> {
  const reply = indexedDbBridge.parsePrimitive(kind, JSON.stringify(input));
  const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
  if ("ok" in parsed && parsed.ok !== undefined) {
    return Result.ok(parsed.ok as T);
  }
  return Result.err(decodeConfigErrorWire(parsed.err));
}

export const IndexedDbName = {
  parse(input: string): Result<IndexedDbName, IndexedDbConfigError> {
    return parseIdbString<IndexedDbName>("indexedDbName", input);
  },
  asString(name: IndexedDbName): string {
    return name;
  },
} as const;

export const ObjectStoreName = {
  parse(input: string): Result<ObjectStoreName, IndexedDbConfigError> {
    return parseIdbString<ObjectStoreName>("objectStoreName", input);
  },
  asString(name: ObjectStoreName): string {
    return name;
  },
} as const;

export const IndexedDbSchemaVersion = {
  parse(
    value: bigint,
  ): Result<IndexedDbSchemaVersion, IndexedDbConfigError> {
    if (typeof value !== "bigint" || value < INT64_MIN || value > INT64_MAX) {
      return Result.err({ invalidSchemaVersion: { value } });
    }
    const reply = indexedDbBridge.parsePrimitive(
      "indexedDbSchemaVersion",
      JSON.stringify(value.toString()),
    );
    const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
    if ("ok" in parsed && parsed.ok !== undefined) {
      return Result.ok(BigInt(parsed.ok) as IndexedDbSchemaVersion);
    }
    return Result.err(decodeConfigErrorWire(parsed.err));
  },
  first(): IndexedDbSchemaVersion {
    return 1n as IndexedDbSchemaVersion;
  },
  toBigInt(v: IndexedDbSchemaVersion): bigint {
    return v;
  },
} as const;

export const BroadcastChannelName = {
  parse(input: string): Result<BroadcastChannelName, IndexedDbConfigError> {
    return parseIdbString<BroadcastChannelName>("broadcastChannelName", input);
  },
  asString(name: BroadcastChannelName): string {
    return name;
  },
} as const;

export interface ProjectionStoreSpec {
  readonly name: ObjectStoreName;
}

export const ProjectionStoreSpec = {
  create(name: ObjectStoreName): ProjectionStoreSpec {
    return Object.freeze({ name });
  },
} as const;

export interface IndexedDbConfig {
  readonly database: IndexedDbName;
  readonly clock: Clock;
  readonly schemaVersion: IndexedDbSchemaVersion;
  readonly durability: IdbDurability;
  readonly projectionStores: readonly ProjectionStoreSpec[];
  readonly broadcastChannel: BroadcastChannelName | undefined;
}

export const IndexedDbConfig = {
  create(input: {
    readonly database: IndexedDbName;
    readonly clock?: Clock;
    readonly schemaVersion?: IndexedDbSchemaVersion;
    readonly durability?: IdbDurability;
    readonly projectionStores?: readonly ProjectionStoreSpec[];
    readonly broadcastChannel?: BroadcastChannelName;
  }): Result<IndexedDbConfig, IndexedDbConfigError> {
    const stores = input.projectionStores ?? [];
    const seen = new Set<string>();
    for (const spec of stores) {
      if (seen.has(spec.name)) {
        return Result.err({ duplicateStoreName: { name: spec.name } });
      }
      seen.add(spec.name);
    }
    return Result.ok(
      Object.freeze({
        database: input.database,
        clock: input.clock ?? Clock.system(),
        schemaVersion: input.schemaVersion ?? IndexedDbSchemaVersion.first(),
        durability: input.durability ?? IdbDurability.default(),
        projectionStores: Object.freeze([...stores]),
        broadcastChannel: input.broadcastChannel,
      }),
    );
  },
} as const;

export class IdbEnvironment {
  readonly #spec: RawIdbEnvSpec;

  private constructor(spec: RawIdbEnvSpec) {
    this.#spec = spec;
  }

  static global(): IdbEnvironment {
    return new IdbEnvironment({ kind: "global" });
  }

  static unavailable(): IdbEnvironment {
    return new IdbEnvironment({ kind: "unavailable" });
  }

  static custom(env: {
    readonly indexedDB: unknown;
    readonly IDBKeyRange: unknown;
  }): IdbEnvironment {
    return new IdbEnvironment({
      kind: "custom",
      indexedDB: env.indexedDB,
      IDBKeyRange: env.IDBKeyRange,
    });
  }

  _toRawSpec(): RawIdbEnvSpec {
    return this.#spec;
  }
}

export type IdbProjectionValue =
  | { readonly json: JsonValue }
  | { readonly binary: BinaryValue };

export const IdbProjectionValue = {
  json(value: JsonValue): Result<IdbProjectionValue, JsonValidationError> {
    return Result.map(cloneAndFreezeJson(value), (frozen) =>
      Object.freeze({ json: frozen }),
    );
  },
  binary(bytes: Uint8Array): IdbProjectionValue {
    return Object.freeze({ binary: new BinaryValue(bytes) });
  },
} as const;

export interface IdbProjectionKey {
  readonly store: ObjectStoreName;
  readonly key: string;
}

export const IdbProjectionKey = {
  create(store: ObjectStoreName, key: string): IdbProjectionKey {
    return Object.freeze({ store, key });
  },
} as const;

export type IdbProjectionOp =
  | {
      readonly put: {
        readonly store: ObjectStoreName;
        readonly key: string;
        readonly value: IdbProjectionValue;
      };
    }
  | {
      readonly delete: {
        readonly store: ObjectStoreName;
        readonly key: string;
      };
    };

export const IdbProjectionOp = {
  put(
    store: ObjectStoreName,
    key: string,
    value: IdbProjectionValue,
  ): IdbProjectionOp {
    return Object.freeze({ put: Object.freeze({ store, key, value }) });
  },
  delete(store: ObjectStoreName, key: string): IdbProjectionOp {
    return Object.freeze({ delete: Object.freeze({ store, key }) });
  },
} as const;

export class IdbProjectionSnapshot {
  readonly #entries: Map<string, IdbProjectionValue | undefined>;

  constructor(
    entries: readonly (readonly [
      ObjectStoreName,
      string,
      IdbProjectionValue | undefined,
    ])[],
  ) {
    this.#entries = new Map();
    for (const [store, key, value] of entries) {
      this.#entries.set(`${store}\0${key}`, value);
    }
  }

  get(key: IdbProjectionKey): IdbProjectionValue | undefined {
    return this.#entries.get(`${key.store}\0${key.key}`);
  }

  get length(): number {
    return this.#entries.size;
  }
}

export interface IndexedDbInlineProjection {
  readonly keysToRead?: (
    events: readonly StoredEvent<Payload>[],
  ) => readonly IdbProjectionKey[];
  readonly project: (
    events: readonly StoredEvent<Payload>[],
    snapshot: IdbProjectionSnapshot,
  ) => Result<readonly IdbProjectionOp[], EventStoreError>;
}

export interface CommitNotification {
  readonly database: IndexedDbName;
  readonly streamId: StreamId;
  readonly streamType: StreamType | undefined;
  readonly firstPosition: GlobalPosition;
  readonly lastPosition: GlobalPosition;
  readonly streamVersion: StreamVersion;
}

export class IdbSubscription {
  readonly #handle: OpaqueHandle<"IdbSubscription">;

  constructor(handle: OpaqueHandle<"IdbSubscription">) {
    this.#handle = handle;
  }

  unsubscribe(): void {
    indexedDbBridge.unsubscribe(this.#handle);
  }
}

function decodeProjectionValueWire(
  rawVal: unknown,
  blobs: readonly Uint8Array[],
): IdbProjectionValue {
  const o = rawVal as Record<string, unknown>;
  if ("json" in o) {
    const frozen = cloneAndFreezeJson(o["json"]);
    return Object.freeze({
      json: Result.isOk(frozen) ? frozen.ok : (o["json"] as JsonValue),
    });
  }
  const bin = o["binary"] as { blobIndex: number };
  return IdbProjectionValue.binary(blobs[bin.blobIndex] ?? new Uint8Array(0));
}

function encodeProjectionValueWire(
  val: IdbProjectionValue,
  blobs: Uint8Array[],
): unknown {
  if ("json" in val) {
    return { json: val.json };
  }
  const blobIndex = blobs.length;
  blobs.push(val.binary.toBytes());
  return { binary: { blobIndex } };
}

function encodeProjectionOpWire(
  op: IdbProjectionOp,
  blobs: Uint8Array[],
): unknown {
  if ("put" in op) {
    return {
      put: {
        store: op.put.store,
        key: op.put.key,
        value: encodeProjectionValueWire(op.put.value, blobs),
      },
    };
  }
  return {
    delete: {
      store: op.delete.store,
      key: op.delete.key,
    },
  };
}

function decodeCommitNotificationWire(rawJson: string): CommitNotification {
  const o = JSON.parse(rawJson) as {
    database: string;
    streamId: string;
    streamType?: string;
    firstPosition: string;
    lastPosition: string;
    streamVersion: string;
  };
  return Object.freeze({
    database: o.database as IndexedDbName,
    streamId: o.streamId as StreamId,
    streamType: o.streamType as StreamType | undefined,
    firstPosition: BigInt(o.firstPosition) as GlobalPosition,
    lastPosition: BigInt(o.lastPosition) as GlobalPosition,
    streamVersion: BigInt(o.streamVersion) as StreamVersion,
  });
}

export class IndexedDbEventStore implements EventStore {
  readonly #handle: OpaqueHandle<"IndexedDbStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;

  constructor(
    handle: OpaqueHandle<"IndexedDbStore">,
    clockCoordinator: ClockWriteCoordinator,
  ) {
    this.#handle = handle;
    this.#clockCoordinator = clockCoordinator;
  }

  async append(
    streamId: StreamId,
    expectedVersion: ExpectedVersion,
    events: readonly ProposedEvent[],
    options?: { readonly streamType?: StreamType },
  ): Promise<Result<AppendResult, EventStoreError>> {
    return this.#clockCoordinator.runWrite(async () => {
      const blobs: Uint8Array[] = [];
      const req: Record<string, unknown> = {
        streamId,
        expectedVersion: encodeExpectedVersionWire(expectedVersion),
        events: events.map((ev) => encodeProposedEventWire(ev, blobs)),
      };
      if (options?.streamType !== undefined) {
        req["streamType"] = options.streamType;
      }
      const reply = await indexedDbBridge.append(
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
    const req = {
      streamId,
      options: encodeReadStreamOptionsWire(options),
    };
    const reply = await indexedDbBridge.readStream(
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
    const reply = await indexedDbBridge.readAll(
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
    const reply = await indexedDbBridge.streamVersion(this.#handle, streamId);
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

export class IndexedDbCheckpointStore implements CheckpointStore {
  readonly #handle: OpaqueHandle<"IndexedDbStore">;

  constructor(handle: OpaqueHandle<"IndexedDbStore">) {
    this.#handle = handle;
  }

  async load(
    projectionName: ProjectionName,
  ): Promise<Result<GlobalPosition | undefined, EventStoreError>> {
    const reply = await indexedDbBridge.checkpointLoad(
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
    const reply = await indexedDbBridge.checkpointSave(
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

export class IndexedDbSnapshotStore implements SnapshotStore {
  readonly #handle: OpaqueHandle<"IndexedDbStore">;

  constructor(handle: OpaqueHandle<"IndexedDbStore">) {
    this.#handle = handle;
  }

  async load(
    streamId: StreamId,
  ): Promise<Result<Snapshot | undefined, EventStoreError>> {
    const reply = await indexedDbBridge.snapshotLoad(this.#handle, streamId);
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
    const reply = await indexedDbBridge.snapshotSave(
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

export class IndexedDbStore {
  readonly #handle: OpaqueHandle<"IndexedDbStore">;
  readonly #config: IndexedDbConfig;
  readonly #clockCoordinator: ClockWriteCoordinator;

  private constructor(
    handle: OpaqueHandle<"IndexedDbStore">,
    config: IndexedDbConfig,
    clockCoordinator: ClockWriteCoordinator,
  ) {
    this.#handle = handle;
    this.#config = config;
    this.#clockCoordinator = clockCoordinator;
  }

  static async open(
    config: IndexedDbConfig,
    options?: { readonly env?: IdbEnvironment },
  ): Promise<Result<IndexedDbStore, IndexedDbOpenError>> {
    const clockSpec = inspectClock(config.clock);
    const clockMode =
      clockSpec.kind === "system"
        ? "system"
        : clockSpec.kind === "fixed"
          ? "fixed"
          : "custom";
    const initialMillis =
      clockSpec.kind === "fixed"
        ? clockSpec.timestamp.toString()
        : clockSpec.kind === "slot"
          ? clockSpec.read().toString()
          : "0";
    const cfgPayload: Record<string, unknown> = {
      database: config.database,
      clockMode,
      initialMillis,
      schemaVersion: config.schemaVersion.toString(),
      durability: config.durability,
      projectionStores: config.projectionStores.map((s) => s.name),
    };
    if (config.broadcastChannel !== undefined) {
      cfgPayload["broadcastChannel"] = config.broadcastChannel;
    }
    const env = options?.env ?? IdbEnvironment.global();
    const reply = await indexedDbBridge.open(
      JSON.stringify(cfgPayload),
      env._toRawSpec(),
    );
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      return Result.err(decodeOpenErrorWire(parsed.err));
    }
    const rootHandle = reply.handle;
    const coordinator = new ClockWriteCoordinator(config.clock, (millisStr) => {
      const r = indexedDbBridge.setClock(rootHandle, millisStr);
      const p = JSON.parse(r.json) as { ok?: null; err?: unknown };
      if ("ok" in p) return Result.ok(undefined);
      return Result.err(decodeEventStoreErrorWire(p.err));
    });
    return Result.ok(new IndexedDbStore(rootHandle, config, coordinator));
  }

  get config(): IndexedDbConfig {
    return this.#config;
  }

  eventStore(): IndexedDbEventStore {
    return new IndexedDbEventStore(this.#handle, this.#clockCoordinator);
  }

  checkpointStore(): IndexedDbCheckpointStore {
    return new IndexedDbCheckpointStore(this.#handle);
  }

  snapshotStore(): IndexedDbSnapshotStore {
    return new IndexedDbSnapshotStore(this.#handle);
  }

  withInlineProjection(
    projection: IndexedDbInlineProjection,
  ): IndexedDbStore {
    const keysCb = (argJson: string, argBlobs: readonly Uint8Array[]) => {
      if (projection.keysToRead === undefined) {
        return { json: "[]" };
      }
      const rawEvents = JSON.parse(argJson) as readonly unknown[];
      const events = Object.freeze(
        rawEvents.map((e) => decodeStoredEventWire(e, argBlobs)),
      );
      const keys = projection.keysToRead(events);
      if (
        keys !== null &&
        typeof keys === "object" &&
        "then" in keys &&
        typeof (keys as { then?: unknown }).then === "function"
      ) {
        return keys as unknown as { readonly json: string };
      }
      return {
        json: JSON.stringify(
          keys.map((k) => ({ store: k.store, key: k.key })),
        ),
      };
    };

    const projectCb = (argJson: string, argBlobs: readonly Uint8Array[]) => {
      const payload = JSON.parse(argJson) as {
        events: readonly unknown[];
        snapshot: readonly { store: string; key: string; value: unknown }[];
      };
      const events = Object.freeze(
        payload.events.map((e) => decodeStoredEventWire(e, argBlobs)),
      );
      const snapEntries: (readonly [
        ObjectStoreName,
        string,
        IdbProjectionValue | undefined,
      ])[] = payload.snapshot.map((entry) => [
        entry.store as ObjectStoreName,
        entry.key,
        entry.value === null
          ? undefined
          : decodeProjectionValueWire(entry.value, argBlobs),
      ]);
      const result = projection.project(
        events,
        new IdbProjectionSnapshot(snapEntries),
      );
      if (
        result !== null &&
        typeof result === "object" &&
        "then" in result &&
        typeof (result as { then?: unknown }).then === "function"
      ) {
        return result as unknown as { readonly json: string };
      }
      if (Result.isErr(result)) {
        return {
          json: JSON.stringify({
            err: encodeEventStoreErrorWire(result.err),
          }),
        };
      }
      const outBlobs: Uint8Array[] = [];
      const encodedOps = result.ok.map((op) =>
        encodeProjectionOpWire(op, outBlobs),
      );
      return {
        json: JSON.stringify({ ok: encodedOps }),
        blobs: outBlobs,
      };
    };

    const reply = indexedDbBridge.withInlineProjection(
      this.#handle,
      keysCb,
      projectCb,
    );
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      throw new Error(
        `Failed to register IndexedDB inline projection: ${reply.json}`,
      );
    }
    return new IndexedDbStore(
      reply.handle,
      this.#config,
      this.#clockCoordinator,
    );
  }

  async readProjection(
    store: ObjectStoreName,
    key: string,
  ): Promise<Result<IdbProjectionValue | undefined, EventStoreError>> {
    const reply = await indexedDbBridge.readProjection(
      this.#handle,
      store,
      key,
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: unknown | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? decodeProjectionValueWire(parsed.ok, reply.blobs)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  subscribe(listener: (notification: CommitNotification) => void): IdbSubscription {
    const reply = indexedDbBridge.subscribe(this.#handle, (noteJson) => {
      listener(decodeCommitNotificationWire(noteJson));
    });
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if (!("ok" in parsed) || reply.handle === undefined) {
      throw new Error(`Failed to subscribe to IndexedDB store: ${reply.json}`);
    }
    return new IdbSubscription(reply.handle);
  }

  close(): void {
    indexedDbBridge.close(this.#handle);
  }

  isClosed(): boolean {
    const reply = indexedDbBridge.isClosed(this.#handle);
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  }

  closeReason(): IndexedDbCloseReason | undefined {
    const reply = indexedDbBridge.closeReason(this.#handle);
    const parsed = JSON.parse(reply.json) as {
      ok?: IndexedDbCloseReason | null;
    };
    return parsed.ok ?? undefined;
  }

  isBroadcastAvailable(): boolean {
    const reply = indexedDbBridge.isBroadcastAvailable(this.#handle);
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  }
}
