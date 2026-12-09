import {
  type AppendResult,
  type CheckpointStore,
  Clock,
  type EventStore,
  type EventStoreError,
  type ExpectedVersion,
  type GlobalPosition,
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
  encodeExpectedVersionWire,
  encodeProposedEventWire,
  encodeReadAllOptionsWire,
  encodeReadStreamOptionsWire,
  encodeSnapshotWire,
  inspectClock,
  type OpaqueHandle,
} from "@moonrockz/eventing/bridge";
import { jsonlBridge } from "./bridge/index.js";

const INT32_MIN = -2147483648;
const INT32_MAX = 2147483647;
const UNIT_OBJ: Record<string, never> = Object.freeze({});

declare const jsonlRootDirBrand: unique symbol;
declare const lockTimeoutBrand: unique symbol;
declare const staleLockTtlBrand: unique symbol;

export type JsonlRootDir = string & {
  readonly [jsonlRootDirBrand]: "JsonlRootDir";
};
export type LockTimeout = number & {
  readonly [lockTimeoutBrand]: "LockTimeout";
};
export type StaleLockTtl = number & {
  readonly [staleLockTtlBrand]: "StaleLockTtl";
};

export type JsonlConfigError =
  | { readonly emptyRootDir: Record<string, never> }
  | { readonly invalidRootDirWhitespace: { readonly input: string } }
  | { readonly invalidRootDirControlChar: { readonly input: string } }
  | { readonly negativeLockTimeout: { readonly millis: number } }
  | {
      readonly lockTimeoutTooLarge: {
        readonly millis: number;
        readonly maxMillis: number;
      };
    }
  | {
      readonly staleLockTtlTooSmall: {
        readonly millis: number;
        readonly minMillis: number;
      };
    }
  | {
      readonly staleLockTtlTooLarge: {
        readonly millis: number;
        readonly maxMillis: number;
      };
    }
  | { readonly invalidInteger: { readonly value: number } };

export type JsonlLayout =
  | { readonly singleLog: Record<string, never> }
  | { readonly perStream: Record<string, never> };

export type SyncPolicy =
  | { readonly noSync: Record<string, never> }
  | { readonly data: Record<string, never> }
  | { readonly full: Record<string, never> };

export type RecoveryPolicy =
  | { readonly repairTornTail: Record<string, never> }
  | { readonly strict: Record<string, never> };

export type JsonlOpenError =
  | {
      readonly layoutMismatch: {
        readonly expected: JsonlLayout;
        readonly found: JsonlLayout;
      };
    }
  | {
      readonly unsupportedFormatVersion: {
        readonly found: number;
        readonly maxSupported: number;
      };
    }
  | { readonly corruptManifest: { readonly reason: string } }
  | { readonly corruptLog: { readonly path: string; readonly reason: string } }
  | {
      readonly lockTimeoutExceeded: {
        readonly lockPath: string;
        readonly timeoutMillis: number;
      };
    }
  | { readonly ioError: { readonly reason: string } };

export const JsonlLayout = {
  singleLog(): JsonlLayout {
    return Object.freeze({ singleLog: UNIT_OBJ });
  },
  perStream(): JsonlLayout {
    return Object.freeze({ perStream: UNIT_OBJ });
  },
} as const;

export const SyncPolicy = {
  noSync(): SyncPolicy {
    return Object.freeze({ noSync: UNIT_OBJ });
  },
  data(): SyncPolicy {
    return Object.freeze({ data: UNIT_OBJ });
  },
  full(): SyncPolicy {
    return Object.freeze({ full: UNIT_OBJ });
  },
} as const;

export const RecoveryPolicy = {
  repairTornTail(): RecoveryPolicy {
    return Object.freeze({ repairTornTail: UNIT_OBJ });
  },
  strict(): RecoveryPolicy {
    return Object.freeze({ strict: UNIT_OBJ });
  },
} as const;

function decodeConfigError(raw: unknown): JsonlConfigError {
  if (typeof raw !== "object" || raw === null) {
    return Object.freeze({ emptyRootDir: UNIT_OBJ });
  }
  const obj = raw as Record<string, unknown>;
  if ("emptyRootDir" in obj) {
    return Object.freeze({ emptyRootDir: UNIT_OBJ });
  }
  if ("invalidRootDirWhitespace" in obj) {
    const inner = obj["invalidRootDirWhitespace"] as Record<string, unknown>;
    return Object.freeze({
      invalidRootDirWhitespace: Object.freeze({
        input: String(inner["input"]),
      }),
    });
  }
  if ("invalidRootDirControlChar" in obj) {
    const inner = obj["invalidRootDirControlChar"] as Record<string, unknown>;
    return Object.freeze({
      invalidRootDirControlChar: Object.freeze({
        input: String(inner["input"]),
      }),
    });
  }
  if ("negativeLockTimeout" in obj) {
    const inner = obj["negativeLockTimeout"] as Record<string, unknown>;
    return Object.freeze({
      negativeLockTimeout: Object.freeze({ millis: Number(inner["millis"]) }),
    });
  }
  if ("lockTimeoutTooLarge" in obj) {
    const inner = obj["lockTimeoutTooLarge"] as Record<string, unknown>;
    return Object.freeze({
      lockTimeoutTooLarge: Object.freeze({
        millis: Number(inner["millis"]),
        maxMillis: Number(inner["maxMillis"]),
      }),
    });
  }
  if ("staleLockTtlTooSmall" in obj) {
    const inner = obj["staleLockTtlTooSmall"] as Record<string, unknown>;
    return Object.freeze({
      staleLockTtlTooSmall: Object.freeze({
        millis: Number(inner["millis"]),
        minMillis: Number(inner["minMillis"]),
      }),
    });
  }
  if ("staleLockTtlTooLarge" in obj) {
    const inner = obj["staleLockTtlTooLarge"] as Record<string, unknown>;
    return Object.freeze({
      staleLockTtlTooLarge: Object.freeze({
        millis: Number(inner["millis"]),
        maxMillis: Number(inner["maxMillis"]),
      }),
    });
  }
  return Object.freeze({ emptyRootDir: UNIT_OBJ });
}

function decodeLayout(raw: unknown): JsonlLayout {
  if (typeof raw === "object" && raw !== null && "perStream" in raw) {
    return JsonlLayout.perStream();
  }
  return JsonlLayout.singleLog();
}

function decodeOpenError(raw: unknown): JsonlOpenError {
  if (typeof raw !== "object" || raw === null) {
    return Object.freeze({
      ioError: Object.freeze({ reason: "unknown open error" }),
    });
  }
  const obj = raw as Record<string, unknown>;
  if ("layoutMismatch" in obj) {
    const inner = obj["layoutMismatch"] as Record<string, unknown>;
    return Object.freeze({
      layoutMismatch: Object.freeze({
        expected: decodeLayout(inner["expected"]),
        found: decodeLayout(inner["found"]),
      }),
    });
  }
  if ("unsupportedFormatVersion" in obj) {
    const inner = obj["unsupportedFormatVersion"] as Record<string, unknown>;
    return Object.freeze({
      unsupportedFormatVersion: Object.freeze({
        found: Number(inner["found"]),
        maxSupported: Number(inner["maxSupported"]),
      }),
    });
  }
  if ("corruptManifest" in obj) {
    const inner = obj["corruptManifest"] as Record<string, unknown>;
    return Object.freeze({
      corruptManifest: Object.freeze({ reason: String(inner["reason"]) }),
    });
  }
  if ("corruptLog" in obj) {
    const inner = obj["corruptLog"] as Record<string, unknown>;
    return Object.freeze({
      corruptLog: Object.freeze({
        path: String(inner["path"]),
        reason: String(inner["reason"]),
      }),
    });
  }
  if ("lockTimeoutExceeded" in obj) {
    const inner = obj["lockTimeoutExceeded"] as Record<string, unknown>;
    return Object.freeze({
      lockTimeoutExceeded: Object.freeze({
        lockPath: String(inner["lockPath"]),
        timeoutMillis: Number(inner["timeoutMillis"]),
      }),
    });
  }
  if ("ioError" in obj) {
    const inner = obj["ioError"] as Record<string, unknown>;
    return Object.freeze({
      ioError: Object.freeze({ reason: String(inner["reason"]) }),
    });
  }
  return Object.freeze({
    ioError: Object.freeze({ reason: JSON.stringify(raw) }),
  });
}

export const JsonlRootDir = {
  parse(value: string): Result<JsonlRootDir, JsonlConfigError> {
    const reply = jsonlBridge.parsePrimitive(
      "jsonlRootDir",
      JSON.stringify(value),
    );
    const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "string") {
      return Result.ok(parsed.ok as JsonlRootDir);
    }
    return Result.err(decodeConfigError(parsed.err));
  },
} as const;

export const LockTimeout = {
  parse(millis: number): Result<LockTimeout, JsonlConfigError> {
    if (!Number.isInteger(millis)) {
      return Result.err(
        Object.freeze({ invalidInteger: Object.freeze({ value: millis }) }),
      );
    }
    if (millis < INT32_MIN || millis > INT32_MAX) {
      return Result.err(
        millis < 0
          ? Object.freeze({
              negativeLockTimeout: Object.freeze({ millis }),
            })
          : Object.freeze({
              lockTimeoutTooLarge: Object.freeze({
                millis,
                maxMillis: 300_000,
              }),
            }),
      );
    }
    const reply = jsonlBridge.parsePrimitive(
      "lockTimeout",
      JSON.stringify(millis),
    );
    const parsed = JSON.parse(reply.json) as { ok?: number; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "number") {
      return Result.ok(parsed.ok as LockTimeout);
    }
    return Result.err(decodeConfigError(parsed.err));
  },
} as const;

export const StaleLockTtl = {
  parse(millis: number): Result<StaleLockTtl, JsonlConfigError> {
    if (!Number.isInteger(millis)) {
      return Result.err(
        Object.freeze({ invalidInteger: Object.freeze({ value: millis }) }),
      );
    }
    if (millis < INT32_MIN || millis > INT32_MAX) {
      return Result.err(
        millis < 1000
          ? Object.freeze({
              staleLockTtlTooSmall: Object.freeze({
                millis,
                minMillis: 1000,
              }),
            })
          : Object.freeze({
              staleLockTtlTooLarge: Object.freeze({
                millis,
                maxMillis: 86_400_000,
              }),
            }),
      );
    }
    const reply = jsonlBridge.parsePrimitive(
      "staleLockTtl",
      JSON.stringify(millis),
    );
    const parsed = JSON.parse(reply.json) as { ok?: number; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "number") {
      return Result.ok(parsed.ok as StaleLockTtl);
    }
    return Result.err(decodeConfigError(parsed.err));
  },
} as const;

export class JsonlConfig {
  readonly rootDir: JsonlRootDir;
  readonly clock: Clock;
  readonly layout: JsonlLayout;
  readonly syncPolicy: SyncPolicy | undefined;
  readonly recoveryPolicy: RecoveryPolicy | undefined;
  readonly lockTimeout: LockTimeout | undefined;
  readonly staleLockTtl: StaleLockTtl | undefined;

  private constructor(fields: {
    readonly rootDir: JsonlRootDir;
    readonly clock: Clock;
    readonly layout: JsonlLayout;
    readonly syncPolicy: SyncPolicy | undefined;
    readonly recoveryPolicy: RecoveryPolicy | undefined;
    readonly lockTimeout: LockTimeout | undefined;
    readonly staleLockTtl: StaleLockTtl | undefined;
  }) {
    this.rootDir = fields.rootDir;
    this.clock = fields.clock;
    this.layout = fields.layout;
    this.syncPolicy = fields.syncPolicy;
    this.recoveryPolicy = fields.recoveryPolicy;
    this.lockTimeout = fields.lockTimeout;
    this.staleLockTtl = fields.staleLockTtl;
    Object.freeze(this);
  }

  static directory(
    rootDir: JsonlRootDir,
    options?: {
      readonly clock?: Clock;
      readonly layout?: JsonlLayout;
    },
  ): JsonlConfig {
    return new JsonlConfig({
      rootDir,
      clock: options?.clock ?? Clock.system(),
      layout: options?.layout ?? JsonlLayout.singleLog(),
      syncPolicy: undefined,
      recoveryPolicy: undefined,
      lockTimeout: undefined,
      staleLockTtl: undefined,
    });
  }

  withSyncPolicy(syncPolicy: SyncPolicy): JsonlConfig {
    return new JsonlConfig({ ...this, syncPolicy });
  }

  withRecoveryPolicy(recoveryPolicy: RecoveryPolicy): JsonlConfig {
    return new JsonlConfig({ ...this, recoveryPolicy });
  }

  withLockTimeout(lockTimeout: LockTimeout): JsonlConfig {
    return new JsonlConfig({ ...this, lockTimeout });
  }

  withStaleLockTtl(staleLockTtl: StaleLockTtl): JsonlConfig {
    return new JsonlConfig({ ...this, staleLockTtl });
  }
}

export class JsonlEventStore implements EventStore {
  readonly #handle: OpaqueHandle<"JsonlStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;

  constructor(
    handle: OpaqueHandle<"JsonlStore">,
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
      const reply = await jsonlBridge.append(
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
  ): Promise<Result<readonly StoredEvent[], EventStoreError>> {
    const req: Record<string, unknown> = { streamId };
    if (options !== undefined) {
      req["options"] = encodeReadStreamOptionsWire(options);
    }
    const reply = await jsonlBridge.readStream(
      this.#handle,
      JSON.stringify(req),
    );
    const parsed = JSON.parse(reply.json) as { ok?: unknown[]; err?: unknown };
    if ("ok" in parsed && Array.isArray(parsed.ok)) {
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
  ): Promise<Result<readonly StoredEvent[], EventStoreError>> {
    const req =
      options !== undefined ? encodeReadAllOptionsWire(options) : {};
    const reply = await jsonlBridge.readAll(this.#handle, JSON.stringify(req));
    const parsed = JSON.parse(reply.json) as { ok?: unknown[]; err?: unknown };
    if ("ok" in parsed && Array.isArray(parsed.ok)) {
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
    const reply = await jsonlBridge.streamVersion(this.#handle, streamId);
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

export class JsonlCheckpointStore implements CheckpointStore {
  readonly #handle: OpaqueHandle<"JsonlStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;

  constructor(
    handle: OpaqueHandle<"JsonlStore">,
    clockCoordinator: ClockWriteCoordinator,
  ) {
    this.#handle = handle;
    this.#clockCoordinator = clockCoordinator;
  }

  async load(
    projectionName: ProjectionName,
  ): Promise<Result<GlobalPosition | undefined, EventStoreError>> {
    const reply = await jsonlBridge.checkpointLoad(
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
    return this.#clockCoordinator.runWrite(async () => {
      const reply = await jsonlBridge.checkpointSave(
        this.#handle,
        projectionName,
        position.toString(),
      );
      const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
      if ("ok" in parsed) {
        return Result.ok(undefined);
      }
      return Result.err(decodeEventStoreErrorWire(parsed.err));
    });
  }
}

export class JsonlSnapshotStore implements SnapshotStore {
  readonly #handle: OpaqueHandle<"JsonlStore">;

  constructor(handle: OpaqueHandle<"JsonlStore">) {
    this.#handle = handle;
  }

  async load(
    streamId: StreamId,
  ): Promise<Result<Snapshot | undefined, EventStoreError>> {
    const reply = await jsonlBridge.snapshotLoad(this.#handle, streamId);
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
    const reply = await jsonlBridge.snapshotSave(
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

export class JsonlStore {
  readonly #handle: OpaqueHandle<"JsonlStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;

  private constructor(
    handle: OpaqueHandle<"JsonlStore">,
    clockCoordinator: ClockWriteCoordinator,
  ) {
    this.#handle = handle;
    this.#clockCoordinator = clockCoordinator;
  }

  static async open(
    config: JsonlConfig,
  ): Promise<Result<JsonlStore, JsonlOpenError>> {
    const clockSpec = inspectClock(config.clock);
    const clockMode =
      clockSpec.kind === "system"
        ? "system"
        : clockSpec.kind === "fixed"
          ? "fixed"
          : "custom";
    const initialMillis =
      clockSpec.kind === "fixed" ? clockSpec.timestamp.toString() : "0";
    const wireCfg: Record<string, unknown> = {
      rootDir: config.rootDir,
      layout: config.layout,
      clockMode,
      initialMillis,
    };
    if (config.syncPolicy !== undefined) {
      wireCfg["syncPolicy"] = config.syncPolicy;
    }
    if (config.recoveryPolicy !== undefined) {
      wireCfg["recoveryPolicy"] = config.recoveryPolicy;
    }
    if (config.lockTimeout !== undefined) {
      wireCfg["lockTimeoutMillis"] = config.lockTimeout;
    }
    if (config.staleLockTtl !== undefined) {
      wireCfg["staleLockTtlMillis"] = config.staleLockTtl;
    }
    const reply = await jsonlBridge.open(JSON.stringify(wireCfg));
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if ("ok" in parsed && reply.handle !== undefined) {
      const handle = reply.handle;
      const coordinator = new ClockWriteCoordinator(
        config.clock,
        (millisStr) => {
          const clockReply = jsonlBridge.setClock(handle, millisStr);
          const clockParsed = JSON.parse(clockReply.json) as {
            ok?: null;
            err?: unknown;
          };
          if ("ok" in clockParsed) {
            return Result.ok(undefined);
          }
          return Result.err(
            Object.freeze({
              storageError: Object.freeze({
                reason: `Failed to set JSONL clock: ${clockReply.json}`,
              }),
            }),
          );
        },
      );
      return Result.ok(new JsonlStore(handle, coordinator));
    }
    return Result.err(decodeOpenError(parsed.err));
  }

  eventStore(): JsonlEventStore {
    return new JsonlEventStore(this.#handle, this.#clockCoordinator);
  }

  checkpointStore(): JsonlCheckpointStore {
    return new JsonlCheckpointStore(this.#handle, this.#clockCoordinator);
  }

  snapshotStore(): JsonlSnapshotStore {
    return new JsonlSnapshotStore(this.#handle);
  }

  isClosed(): boolean {
    const reply = jsonlBridge.isClosed(this.#handle);
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  }

  async close(): Promise<void> {
    await jsonlBridge.close(this.#handle);
  }
}
