import * as fs from "node:fs";
import { createRequire } from "node:module";
import * as path from "node:path";
import {
  type AppendResult,
  BinaryValue,
  type CheckpointStore,
  Clock,
  type EventStore,
  type EventStoreError,
  type ExpectedVersion,
  type GlobalPosition,
  INT64_MAX,
  INT64_MIN,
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
import { sqliteBridge } from "./bridge/index.js";

const INT32_MIN = -2147483648;
const INT32_MAX = 2147483647;
const UNIT_OBJ: Record<string, never> = Object.freeze({});
const REENTRANT_REASON =
  "re-entrant database call inside inline projection; use the transaction handle";
const INACTIVE_TX_REASON = "SQLite transaction handle is no longer active";

declare const sqliteFilePathBrand: unique symbol;
declare const busyTimeoutBrand: unique symbol;

export type SqliteFilePath = string & {
  readonly [sqliteFilePathBrand]: "SqliteFilePath";
};
export type BusyTimeout = number & {
  readonly [busyTimeoutBrand]: "BusyTimeout";
};

export type SqliteConfigError =
  | { readonly emptyPath: Record<string, never> }
  | { readonly invalidPathWhitespace: { readonly input: string } }
  | { readonly invalidPathControlChar: { readonly input: string } }
  | { readonly reservedMemoryPath: Record<string, never> }
  | { readonly negativeBusyTimeout: { readonly millis: number } }
  | {
      readonly busyTimeoutTooLarge: {
        readonly millis: number;
        readonly maxMillis: number;
      };
    }
  | { readonly invalidInteger: { readonly value: number } };

export type FileJournalMode =
  | { readonly wal: Record<string, never> }
  | { readonly delete: Record<string, never> };

export type SqliteStorage =
  | { readonly memory: Record<string, never> }
  | {
      readonly file: {
        readonly path: SqliteFilePath;
        readonly journalMode?: FileJournalMode;
      };
    };

export type SqliteOpenError =
  | {
      readonly unsupportedTargetStorage: {
        readonly target: string;
        readonly reason: string;
      };
    }
  | {
      readonly unsupportedSchemaVersion: {
        readonly found: number;
        readonly maxSupported: number;
      };
    }
  | { readonly driverError: { readonly reason: string } };

export type SqliteValue =
  | { readonly null: Record<string, never> }
  | { readonly bool: boolean }
  | { readonly int: number }
  | { readonly int64: bigint }
  | { readonly double: number }
  | { readonly text: string }
  | { readonly blob: BinaryValue }
  | { readonly time: string }
  | { readonly numeric: string }
  | { readonly uuid: BinaryValue }
  | { readonly json: string }
  | { readonly array: readonly SqliteValue[] };

export interface SqliteRow {
  readonly columns: readonly string[];
  readonly values: readonly SqliteValue[];
  get(index: number): Result<SqliteValue, EventStoreError>;
  byName(name: string): SqliteValue | undefined;
}

export type SqliteInlineProjection = (
  tx: SqliteTransaction,
  events: readonly StoredEvent[],
) => Result<void, EventStoreError>;

export const FileJournalMode = {
  wal(): FileJournalMode {
    return Object.freeze({ wal: UNIT_OBJ });
  },
  delete(): FileJournalMode {
    return Object.freeze({ delete: UNIT_OBJ });
  },
} as const;

export const SqliteStorage = {
  memory(): SqliteStorage {
    return Object.freeze({ memory: UNIT_OBJ });
  },
  file(
    filePath: SqliteFilePath,
    journalMode?: FileJournalMode,
  ): SqliteStorage {
    if (journalMode !== undefined) {
      return Object.freeze({
        file: Object.freeze({ path: filePath, journalMode }),
      });
    }
    return Object.freeze({ file: Object.freeze({ path: filePath }) });
  },
} as const;

export const SqliteValue = {
  null(): SqliteValue {
    return Object.freeze({ null: UNIT_OBJ });
  },
  bool(value: boolean): SqliteValue {
    return Object.freeze({ bool: value });
  },
  int(value: number): Result<SqliteValue, EventStoreError> {
    if (!Number.isInteger(value) || value < INT32_MIN || value > INT32_MAX) {
      return Result.err(
        Object.freeze({
          storageError: Object.freeze({
            reason: `SqliteValue.int out of 32-bit signed integer range: ${String(value)}`,
          }),
        }),
      );
    }
    return Result.ok(Object.freeze({ int: value }));
  },
  int64(value: bigint): Result<SqliteValue, EventStoreError> {
    if (value < INT64_MIN || value > INT64_MAX) {
      return Result.err(
        Object.freeze({
          storageError: Object.freeze({
            reason: `SqliteValue.int64 out of 64-bit signed integer range: ${value.toString()}`,
          }),
        }),
      );
    }
    return Result.ok(Object.freeze({ int64: value }));
  },
  double(value: number): SqliteValue {
    return Object.freeze({ double: value });
  },
  text(value: string): SqliteValue {
    return Object.freeze({ text: value });
  },
  blob(bytes: Uint8Array | BinaryValue): SqliteValue {
    const val = bytes instanceof BinaryValue ? bytes : new BinaryValue(bytes);
    return Object.freeze({ blob: val });
  },
  time(value: string): SqliteValue {
    return Object.freeze({ time: value });
  },
  numeric(value: string): SqliteValue {
    return Object.freeze({ numeric: value });
  },
  uuid(bytes: Uint8Array | BinaryValue): SqliteValue {
    const val = bytes instanceof BinaryValue ? bytes : new BinaryValue(bytes);
    return Object.freeze({ uuid: val });
  },
  json(value: string): SqliteValue {
    return Object.freeze({ json: value });
  },
  array(items: readonly SqliteValue[]): SqliteValue {
    return Object.freeze({ array: Object.freeze([...items]) });
  },
} as const;

function decodeConfigError(raw: unknown): SqliteConfigError {
  if (typeof raw !== "object" || raw === null) {
    return Object.freeze({ emptyPath: UNIT_OBJ });
  }
  const obj = raw as Record<string, unknown>;
  if ("emptyPath" in obj) {
    return Object.freeze({ emptyPath: UNIT_OBJ });
  }
  if ("invalidPathWhitespace" in obj) {
    const inner = obj["invalidPathWhitespace"] as Record<string, unknown>;
    return Object.freeze({
      invalidPathWhitespace: Object.freeze({ input: String(inner["input"]) }),
    });
  }
  if ("invalidPathControlChar" in obj) {
    const inner = obj["invalidPathControlChar"] as Record<string, unknown>;
    return Object.freeze({
      invalidPathControlChar: Object.freeze({ input: String(inner["input"]) }),
    });
  }
  if ("reservedMemoryPath" in obj) {
    return Object.freeze({ reservedMemoryPath: UNIT_OBJ });
  }
  if ("negativeBusyTimeout" in obj) {
    const inner = obj["negativeBusyTimeout"] as Record<string, unknown>;
    return Object.freeze({
      negativeBusyTimeout: Object.freeze({ millis: Number(inner["millis"]) }),
    });
  }
  if ("busyTimeoutTooLarge" in obj) {
    const inner = obj["busyTimeoutTooLarge"] as Record<string, unknown>;
    return Object.freeze({
      busyTimeoutTooLarge: Object.freeze({
        millis: Number(inner["millis"]),
        maxMillis: Number(inner["maxMillis"]),
      }),
    });
  }
  return Object.freeze({ emptyPath: UNIT_OBJ });
}

function decodeOpenError(raw: unknown): SqliteOpenError {
  if (typeof raw !== "object" || raw === null) {
    return Object.freeze({
      driverError: Object.freeze({ reason: "unknown SQLite open error" }),
    });
  }
  const obj = raw as Record<string, unknown>;
  if ("unsupportedTargetStorage" in obj) {
    const inner = obj["unsupportedTargetStorage"] as Record<string, unknown>;
    return Object.freeze({
      unsupportedTargetStorage: Object.freeze({
        target: String(inner["target"]),
        reason: String(inner["reason"]),
      }),
    });
  }
  if ("unsupportedSchemaVersion" in obj) {
    const inner = obj["unsupportedSchemaVersion"] as Record<string, unknown>;
    return Object.freeze({
      unsupportedSchemaVersion: Object.freeze({
        found: Number(inner["found"]),
        maxSupported: Number(inner["maxSupported"]),
      }),
    });
  }
  if ("driverError" in obj) {
    const inner = obj["driverError"] as Record<string, unknown>;
    return Object.freeze({
      driverError: Object.freeze({ reason: String(inner["reason"]) }),
    });
  }
  return Object.freeze({
    driverError: Object.freeze({ reason: JSON.stringify(raw) }),
  });
}

function encodeDoubleWire(value: number): number | string {
  if (Number.isNaN(value)) {
    return "NaN";
  }
  if (value === Infinity) {
    return "Infinity";
  }
  if (value === -Infinity) {
    return "-Infinity";
  }
  return value;
}

function decodeDoubleWire(raw: unknown): number {
  if (typeof raw === "number") {
    return raw;
  }
  if (raw === "NaN") {
    return Number.NaN;
  }
  if (raw === "Infinity") {
    return Infinity;
  }
  if (raw === "-Infinity") {
    return -Infinity;
  }
  throw new Error(`Invalid wire double value: ${String(raw)}`);
}

function encodeSqliteValueWire(
  value: SqliteValue,
  blobs: Uint8Array[],
): unknown {
  if ("null" in value) {
    return { null: {} };
  }
  if ("bool" in value) {
    return { bool: value.bool };
  }
  if ("int" in value) {
    return { int: value.int };
  }
  if ("int64" in value) {
    return { int64: value.int64.toString() };
  }
  if ("double" in value) {
    return { double: encodeDoubleWire(value.double) };
  }
  if ("text" in value) {
    return { text: value.text };
  }
  if ("blob" in value) {
    const idx = blobs.length;
    blobs.push(value.blob.toBytes());
    return { blob: { blobIndex: idx } };
  }
  if ("time" in value) {
    return { time: value.time };
  }
  if ("numeric" in value) {
    return { numeric: value.numeric };
  }
  if ("uuid" in value) {
    const idx = blobs.length;
    blobs.push(value.uuid.toBytes());
    return { uuid: { blobIndex: idx } };
  }
  if ("json" in value) {
    return { json: value.json };
  }
  return {
    array: value.array.map((item) => encodeSqliteValueWire(item, blobs)),
  };
}

function decodeSqliteValueWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): SqliteValue {
  const obj = raw as Record<string, unknown>;
  if ("null" in obj) {
    return SqliteValue.null();
  }
  if ("bool" in obj) {
    return SqliteValue.bool(Boolean(obj["bool"]));
  }
  if ("int" in obj) {
    return Object.freeze({ int: Number(obj["int"]) });
  }
  if ("int64" in obj) {
    return Object.freeze({ int64: BigInt(String(obj["int64"])) });
  }
  if ("double" in obj) {
    return SqliteValue.double(decodeDoubleWire(obj["double"]));
  }
  if ("text" in obj) {
    return SqliteValue.text(String(obj["text"]));
  }
  if ("blob" in obj) {
    const inner = obj["blob"] as Record<string, unknown>;
    const idx = Number(inner["blobIndex"]);
    const bytes = blobs[idx];
    if (bytes === undefined) {
      throw new Error(`Missing SQLite blob sidecar at index ${idx}`);
    }
    return SqliteValue.blob(bytes);
  }
  if ("time" in obj) {
    return SqliteValue.time(String(obj["time"]));
  }
  if ("numeric" in obj) {
    return SqliteValue.numeric(String(obj["numeric"]));
  }
  if ("uuid" in obj) {
    const inner = obj["uuid"] as Record<string, unknown>;
    const idx = Number(inner["blobIndex"]);
    const bytes = blobs[idx];
    if (bytes === undefined) {
      throw new Error(`Missing SQLite uuid sidecar at index ${idx}`);
    }
    return SqliteValue.uuid(bytes);
  }
  if ("json" in obj) {
    return SqliteValue.json(String(obj["json"]));
  }
  if ("array" in obj && Array.isArray(obj["array"])) {
    return SqliteValue.array(
      obj["array"].map((item) => decodeSqliteValueWire(item, blobs)),
    );
  }
  throw new Error(`Unknown SqliteValue wire payload: ${JSON.stringify(raw)}`);
}

function decodeSqliteRowWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): SqliteRow {
  const obj = raw as Record<string, unknown>;
  const columns = Object.freeze(
    (obj["columns"] as readonly unknown[]).map((c) => String(c)),
  );
  const values = Object.freeze(
    (obj["values"] as readonly unknown[]).map((v) =>
      decodeSqliteValueWire(v, blobs),
    ),
  );
  const indexByName = new Map<string, number>();
  for (let i = 0; i < columns.length; i += 1) {
    const name = columns[i];
    if (name !== undefined && !indexByName.has(name)) {
      indexByName.set(name, i);
    }
  }
  return Object.freeze({
    columns,
    values,
    get(index: number): Result<SqliteValue, EventStoreError> {
      if (!Number.isInteger(index) || index < 0 || index >= values.length) {
        return Result.err(
          Object.freeze({
            storageError: Object.freeze({
              reason: `SQLite row column index out of bounds: ${String(index)} (length ${values.length})`,
            }),
          }),
        );
      }
      const value = values[index];
      if (value === undefined) {
        return Result.err(
          Object.freeze({
            storageError: Object.freeze({
              reason: `SQLite row column index out of bounds: ${String(index)}`,
            }),
          }),
        );
      }
      return Result.ok(value);
    },
    byName(name: string): SqliteValue | undefined {
      const idx = indexByName.get(name);
      return idx !== undefined ? values[idx] : undefined;
    },
  });
}

function makeStorageError(reason: string): EventStoreError {
  return Object.freeze({
    storageError: Object.freeze({ reason }),
  });
}

function formatThrown(err: unknown): string {
  if (err instanceof Error) {
    return err.message;
  }
  return String(err);
}

function isThenable(value: unknown): boolean {
  return (
    value !== null &&
    (typeof value === "object" || typeof value === "function") &&
    typeof (value as { readonly then?: unknown }).then === "function"
  );
}

function resolveSqliteWasmDistDir(): string | undefined {
  const tryResolveFrom = (baseUrlOrPath: string): string | undefined => {
    try {
      const req = createRequire(baseUrlOrPath);
      const pkgJsonPath = req.resolve("@sqlite.org/sqlite-wasm/package.json");
      const pkgDir = path.dirname(pkgJsonPath);
      const distDir = path.join(pkgDir, "dist");
      if (fs.existsSync(path.join(distDir, "node.mjs"))) {
        return distDir;
      }
      if (fs.existsSync(path.join(pkgDir, "node.mjs"))) {
        return pkgDir;
      }
      return undefined;
    } catch {
      return undefined;
    }
  };
  const fromModule = tryResolveFrom(import.meta.url);
  if (fromModule !== undefined) {
    return fromModule;
  }
  return tryResolveFrom(path.join(process.cwd(), "package.json"));
}

export const SqliteFilePath = {
  parse(value: string): Result<SqliteFilePath, SqliteConfigError> {
    const reply = sqliteBridge.parsePrimitive(
      "sqliteFilePath",
      JSON.stringify(value),
    );
    const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "string") {
      return Result.ok(parsed.ok as SqliteFilePath);
    }
    return Result.err(decodeConfigError(parsed.err));
  },
} as const;

export const BusyTimeout = {
  parse(millis: number): Result<BusyTimeout, SqliteConfigError> {
    if (!Number.isInteger(millis)) {
      return Result.err(
        Object.freeze({ invalidInteger: Object.freeze({ value: millis }) }),
      );
    }
    if (millis < INT32_MIN || millis > INT32_MAX) {
      return Result.err(
        millis < 0
          ? Object.freeze({
              negativeBusyTimeout: Object.freeze({ millis }),
            })
          : Object.freeze({
              busyTimeoutTooLarge: Object.freeze({
                millis,
                maxMillis: 300_000,
              }),
            }),
      );
    }
    const reply = sqliteBridge.parsePrimitive(
      "busyTimeout",
      JSON.stringify(millis),
    );
    const parsed = JSON.parse(reply.json) as { ok?: number; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "number") {
      return Result.ok(parsed.ok as BusyTimeout);
    }
    return Result.err(decodeConfigError(parsed.err));
  },
} as const;

export class SqliteConfig {
  readonly storage: SqliteStorage;
  readonly clock: Clock;
  readonly busyTimeout: BusyTimeout | undefined;

  private constructor(fields: {
    readonly storage: SqliteStorage;
    readonly clock: Clock;
    readonly busyTimeout: BusyTimeout | undefined;
  }) {
    this.storage = fields.storage;
    this.clock = fields.clock;
    this.busyTimeout = fields.busyTimeout;
    Object.freeze(this);
  }

  static inMemory(options?: { readonly clock?: Clock }): SqliteConfig {
    return new SqliteConfig({
      storage: SqliteStorage.memory(),
      clock: options?.clock ?? Clock.system(),
      busyTimeout: undefined,
    });
  }

  static file(
    filePath: SqliteFilePath,
    options?: {
      readonly clock?: Clock;
      readonly journalMode?: FileJournalMode;
    },
  ): SqliteConfig {
    return new SqliteConfig({
      storage: SqliteStorage.file(filePath, options?.journalMode),
      clock: options?.clock ?? Clock.system(),
      busyTimeout: undefined,
    });
  }

  withBusyTimeout(busyTimeout: BusyTimeout): SqliteConfig {
    return new SqliteConfig({ ...this, busyTimeout });
  }
}

interface SqliteRuntimeState {
  inInlineProjection: boolean;
}

export class SqliteTransaction {
  readonly #handle: OpaqueHandle<"SqliteTransaction">;
  readonly #activeRef: { active: boolean };

  constructor(
    handle: OpaqueHandle<"SqliteTransaction">,
    activeRef: { active: boolean },
  ) {
    this.#handle = handle;
    this.#activeRef = activeRef;
  }

  execute(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Result<bigint, EventStoreError> {
    if (!this.#activeRef.active) {
      return Result.err(makeStorageError(INACTIVE_TX_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = sqliteBridge.txExecute(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "string") {
      return Result.ok(BigInt(parsed.ok));
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  query(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Result<readonly SqliteRow[], EventStoreError> {
    if (!this.#activeRef.active) {
      return Result.err(makeStorageError(INACTIVE_TX_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = sqliteBridge.txQuery(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as { ok?: unknown[]; err?: unknown };
    if ("ok" in parsed && Array.isArray(parsed.ok)) {
      return Result.ok(
        Object.freeze(
          parsed.ok.map((row) => decodeSqliteRowWire(row, reply.blobs)),
        ),
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  queryOne(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Result<SqliteRow | undefined, EventStoreError> {
    if (!this.#activeRef.active) {
      return Result.err(makeStorageError(INACTIVE_TX_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = sqliteBridge.txQueryOne(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: unknown | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? decodeSqliteRowWire(parsed.ok, reply.blobs)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }
}

export class SqliteEventStore implements EventStore {
  readonly #dbHandle: OpaqueHandle<"SqliteDatabase">;
  readonly #storeHandle: OpaqueHandle<"SqliteEventStore">;
  readonly #clockCoordinator: ClockWriteCoordinator;
  readonly #runtimeState: SqliteRuntimeState;

  constructor(
    dbHandle: OpaqueHandle<"SqliteDatabase">,
    storeHandle: OpaqueHandle<"SqliteEventStore">,
    clockCoordinator: ClockWriteCoordinator,
    runtimeState: SqliteRuntimeState,
  ) {
    this.#dbHandle = dbHandle;
    this.#storeHandle = storeHandle;
    this.#clockCoordinator = clockCoordinator;
    this.#runtimeState = runtimeState;
  }

  withInlineProjection(projection: SqliteInlineProjection): SqliteEventStore {
    const runtimeState = this.#runtimeState;
    const reply = sqliteBridge.withInlineProjection(
      this.#storeHandle,
      (txHandle, eventsJson, blobs) => {
        const activeRef = { active: true };
        const tx = new SqliteTransaction(txHandle, activeRef);
        const rawEvents = JSON.parse(eventsJson) as unknown[];
        const storedEvents = Object.freeze(
          rawEvents.map((ev) => decodeStoredEventWire(ev, blobs)),
        );
        const prev = runtimeState.inInlineProjection;
        runtimeState.inInlineProjection = true;
        try {
          const res: unknown = projection(tx, storedEvents);
          if (isThenable(res)) {
            return {
              json: JSON.stringify({
                err: encodeEventStoreErrorWire(
                  makeStorageError(
                    "SQLite inline projection returned a Promise/thenable; inline projections must be synchronous",
                  ),
                ),
              }),
            };
          }
          if (typeof res === "object" && res !== null && "err" in res) {
            return {
              json: JSON.stringify({
                err: encodeEventStoreErrorWire(
                  (res as { readonly err: EventStoreError }).err,
                ),
              }),
            };
          }
          if (typeof res === "object" && res !== null && "ok" in res) {
            return { json: JSON.stringify({ ok: null }) };
          }
          return {
            json: JSON.stringify({
              err: encodeEventStoreErrorWire(
                makeStorageError(
                  "SQLite inline projection must return a Result<void, EventStoreError>",
                ),
              ),
            }),
          };
        } catch (err) {
          return {
            json: JSON.stringify({
              err: encodeEventStoreErrorWire(
                makeStorageError(
                  `SQLite inline projection threw: ${formatThrown(err)}`,
                ),
              ),
            }),
          };
        } finally {
          activeRef.active = false;
          runtimeState.inInlineProjection = prev;
        }
      },
    );
    if (reply.handle === undefined) {
      throw new Error(`Failed to register inline projection: ${reply.json}`);
    }
    return new SqliteEventStore(
      this.#dbHandle,
      reply.handle,
      this.#clockCoordinator,
      this.#runtimeState,
    );
  }

  async append(
    streamId: StreamId,
    expectedVersion: ExpectedVersion,
    events: readonly ProposedEvent[],
    options?: { readonly streamType?: StreamType },
  ): Promise<Result<AppendResult, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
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
      const reply = await sqliteBridge.append(
        this.#storeHandle,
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
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const req: Record<string, unknown> = { streamId };
    if (options !== undefined) {
      req["options"] = encodeReadStreamOptionsWire(options);
    }
    const reply = await sqliteBridge.readStream(
      this.#storeHandle,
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
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const req =
      options !== undefined ? encodeReadAllOptionsWire(options) : {};
    const reply = await sqliteBridge.readAll(
      this.#storeHandle,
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

  async streamVersion(
    streamId: StreamId,
  ): Promise<Result<StreamVersion | undefined, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const reply = await sqliteBridge.streamVersion(this.#storeHandle, streamId);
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

export class SqliteCheckpointStore implements CheckpointStore {
  readonly #dbHandle: OpaqueHandle<"SqliteDatabase">;
  readonly #clockCoordinator: ClockWriteCoordinator;
  readonly #runtimeState: SqliteRuntimeState;

  constructor(
    dbHandle: OpaqueHandle<"SqliteDatabase">,
    clockCoordinator: ClockWriteCoordinator,
    runtimeState: SqliteRuntimeState,
  ) {
    this.#dbHandle = dbHandle;
    this.#clockCoordinator = clockCoordinator;
    this.#runtimeState = runtimeState;
  }

  async load(
    projectionName: ProjectionName,
  ): Promise<Result<GlobalPosition | undefined, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const reply = await sqliteBridge.checkpointLoad(
      this.#dbHandle,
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
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    return this.#clockCoordinator.runWrite(async () => {
      const reply = await sqliteBridge.checkpointSave(
        this.#dbHandle,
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

export class SqliteSnapshotStore implements SnapshotStore {
  readonly #dbHandle: OpaqueHandle<"SqliteDatabase">;
  readonly #runtimeState: SqliteRuntimeState;

  constructor(
    dbHandle: OpaqueHandle<"SqliteDatabase">,
    runtimeState: SqliteRuntimeState,
  ) {
    this.#dbHandle = dbHandle;
    this.#runtimeState = runtimeState;
  }

  async load(
    streamId: StreamId,
  ): Promise<Result<Snapshot | undefined, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const reply = await sqliteBridge.snapshotLoad(this.#dbHandle, streamId);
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
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = encodeSnapshotWire(snapshot, blobs);
    const reply = await sqliteBridge.snapshotSave(
      this.#dbHandle,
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

export class SqliteDatabase {
  readonly #handle: OpaqueHandle<"SqliteDatabase">;
  readonly #clockCoordinator: ClockWriteCoordinator;
  readonly #runtimeState: SqliteRuntimeState;

  private constructor(
    handle: OpaqueHandle<"SqliteDatabase">,
    clockCoordinator: ClockWriteCoordinator,
    runtimeState: SqliteRuntimeState,
  ) {
    this.#handle = handle;
    this.#clockCoordinator = clockCoordinator;
    this.#runtimeState = runtimeState;
  }

  static async open(
    config: SqliteConfig,
  ): Promise<Result<SqliteDatabase, SqliteOpenError>> {
    if (
      "memory" in config.storage &&
      (process.env["MOONSQLITE_ENGINE"] === undefined ||
        process.env["MOONSQLITE_ENGINE"] === "")
    ) {
      const distDir = resolveSqliteWasmDistDir();
      if (distDir !== undefined) {
        process.env["MOONSQLITE_ENGINE"] = distDir;
      } else {
        return Result.err(
          Object.freeze({
            driverError: Object.freeze({
              reason:
                "Could not resolve peer dependency @sqlite.org/sqlite-wasm. Install @sqlite.org/sqlite-wasm@3.54.1-build1 or set MOONSQLITE_ENGINE.",
            }),
          }),
        );
      }
    }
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
      storage: config.storage,
      clockMode,
      initialMillis,
    };
    if (config.busyTimeout !== undefined) {
      wireCfg["busyTimeoutMillis"] = config.busyTimeout;
    }
    const reply = await sqliteBridge.open(JSON.stringify(wireCfg));
    const parsed = JSON.parse(reply.json) as { ok?: null; err?: unknown };
    if ("ok" in parsed && reply.handle !== undefined) {
      const handle = reply.handle;
      const coordinator = new ClockWriteCoordinator(
        config.clock,
        (millisStr) => {
          const clockReply = sqliteBridge.setClock(handle, millisStr);
          const clockParsed = JSON.parse(clockReply.json) as {
            ok?: null;
            err?: unknown;
          };
          if ("ok" in clockParsed) {
            return Result.ok(undefined);
          }
          return Result.err(
            makeStorageError(`Failed to set SQLite clock: ${clockReply.json}`),
          );
        },
      );
      return Result.ok(
        new SqliteDatabase(handle, coordinator, { inInlineProjection: false }),
      );
    }
    return Result.err(decodeOpenError(parsed.err));
  }

  eventStore(): SqliteEventStore {
    const reply = sqliteBridge.eventStore(this.#handle);
    if (reply.handle === undefined) {
      throw new Error(`Failed to obtain SqliteEventStore handle: ${reply.json}`);
    }
    return new SqliteEventStore(
      this.#handle,
      reply.handle,
      this.#clockCoordinator,
      this.#runtimeState,
    );
  }

  checkpointStore(): SqliteCheckpointStore {
    return new SqliteCheckpointStore(
      this.#handle,
      this.#clockCoordinator,
      this.#runtimeState,
    );
  }

  snapshotStore(): SqliteSnapshotStore {
    return new SqliteSnapshotStore(this.#handle, this.#runtimeState);
  }

  async execute(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Promise<Result<bigint, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = await sqliteBridge.execute(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as { ok?: string; err?: unknown };
    if ("ok" in parsed && typeof parsed.ok === "string") {
      return Result.ok(BigInt(parsed.ok));
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async query(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Promise<Result<readonly SqliteRow[], EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = await sqliteBridge.query(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as { ok?: unknown[]; err?: unknown };
    if ("ok" in parsed && Array.isArray(parsed.ok)) {
      return Result.ok(
        Object.freeze(
          parsed.ok.map((row) => decodeSqliteRowWire(row, reply.blobs)),
        ),
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  async queryOne(
    sql: string,
    params: readonly SqliteValue[] = [],
  ): Promise<Result<SqliteRow | undefined, EventStoreError>> {
    if (this.#runtimeState.inInlineProjection) {
      return Result.err(makeStorageError(REENTRANT_REASON));
    }
    const blobs: Uint8Array[] = [];
    const encoded = params.map((p) => encodeSqliteValueWire(p, blobs));
    const reply = await sqliteBridge.queryOne(
      this.#handle,
      sql,
      JSON.stringify(encoded),
      blobs,
    );
    const parsed = JSON.parse(reply.json) as {
      ok?: unknown | null;
      err?: unknown;
    };
    if ("ok" in parsed) {
      return Result.ok(
        parsed.ok !== null && parsed.ok !== undefined
          ? decodeSqliteRowWire(parsed.ok, reply.blobs)
          : undefined,
      );
    }
    return Result.err(decodeEventStoreErrorWire(parsed.err));
  }

  isClosed(): boolean {
    const reply = sqliteBridge.isClosed(this.#handle);
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  }

  async close(): Promise<void> {
    if (this.#runtimeState.inInlineProjection) {
      throw new Error(REENTRANT_REASON);
    }
    await sqliteBridge.close(this.#handle);
  }
}
