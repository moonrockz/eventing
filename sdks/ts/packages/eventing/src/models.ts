import * as raw from "./bridge/raw.js";
import {
  BatchSize,
  CausationId,
  ContentType,
  CorrelationId,
  EventId,
  EventType,
  GlobalPosition,
  isValidInt32,
  isValidInt64,
  SchemaVersion,
  StreamId,
  StreamType,
  StreamVersion,
  Timestamp,
} from "./primitives.js";
import { Result } from "./result.js";

export type JsonPrimitive = string | number | boolean | null;
export type JsonValue =
  | JsonPrimitive
  | readonly JsonValue[]
  | { readonly [key: string]: JsonValue };

export type JsonValidationError = {
  readonly invalidJsonValue: { readonly reason: string };
};

export function cloneAndFreezeJson(
  value: unknown,
): Result<JsonValue, JsonValidationError> {
  const seen = new Set<object>();
  function walk(v: unknown, path: string): Result<JsonValue, JsonValidationError> {
    if (v === null || typeof v === "string" || typeof v === "boolean") {
      return Result.ok(v);
    }
    if (typeof v === "number") {
      if (!Number.isFinite(v)) {
        return Result.err({
          invalidJsonValue: {
            reason: `non-finite number at ${path}`,
          },
        });
      }
      return Result.ok(v);
    }
    if (Array.isArray(v)) {
      if (seen.has(v)) {
        return Result.err({
          invalidJsonValue: { reason: `circular reference at ${path}` },
        });
      }
      seen.add(v);
      const out: JsonValue[] = [];
      for (let i = 0; i < v.length; i++) {
        const item = walk(v[i], `${path}[${i}]`);
        if (Result.isErr(item)) {
          seen.delete(v);
          return item;
        }
        out.push(item.ok);
      }
      seen.delete(v);
      return Result.ok(Object.freeze(out));
    }
    if (typeof v === "object") {
      if (seen.has(v)) {
        return Result.err({
          invalidJsonValue: { reason: `circular reference at ${path}` },
        });
      }
      const proto = Object.getPrototypeOf(v);
      if (proto !== Object.prototype && proto !== null) {
        return Result.err({
          invalidJsonValue: {
            reason: `unsupported non-plain object at ${path}`,
          },
        });
      }
      seen.add(v);
      const out: Record<string, JsonValue> = {};
      for (const [k, child] of Object.entries(v as Record<string, unknown>)) {
        const walked = walk(child, `${path}.${k}`);
        if (Result.isErr(walked)) {
          seen.delete(v);
          return walked;
        }
        Object.defineProperty(out, k, {
          value: walked.ok,
          enumerable: true,
          writable: false,
          configurable: false,
        });
      }
      seen.delete(v);
      return Result.ok(Object.freeze(out));
    }
    return Result.err({
      invalidJsonValue: {
        reason: `unsupported value of type ${typeof v} at ${path}`,
      },
    });
  }
  return walk(value, "$");
}

/**
 * Immutable binary buffer exposing defensive copy-on-read `toBytes()`.
 */
export class BinaryValue {
  readonly #bytes: Uint8Array;

  constructor(bytes: Uint8Array) {
    this.#bytes = Uint8Array.from(bytes);
  }

  get byteLength(): number {
    return this.#bytes.byteLength;
  }

  toBytes(): Uint8Array {
    return Uint8Array.from(this.#bytes);
  }
}

/**
 * Immutable binary payload carrying a validated `ContentType` and copy-on-read `toBytes()`.
 */
export class BinaryPayload {
  readonly #bytes: Uint8Array;
  readonly contentType: ContentType;

  constructor(bytes: Uint8Array, contentType: ContentType) {
    this.#bytes = Uint8Array.from(bytes);
    this.contentType = contentType;
  }

  get byteLength(): number {
    return this.#bytes.byteLength;
  }

  toBytes(): Uint8Array {
    return Uint8Array.from(this.#bytes);
  }
}

declare const payloadBrand: unique symbol;

export type Payload =
  | { readonly json: JsonValue; readonly [payloadBrand]: "Payload" }
  | { readonly binary: BinaryPayload; readonly [payloadBrand]: "Payload" };

export type PayloadKind =
  | { readonly json: Record<string, never> }
  | { readonly binary: Record<string, never> };

const UNIT_OBJ: Record<string, never> = Object.freeze({});

export const PayloadKind = {
  json(): PayloadKind {
    return Object.freeze({ json: UNIT_OBJ });
  },
  binary(): PayloadKind {
    return Object.freeze({ binary: UNIT_OBJ });
  },
} as const;

export const Payload = {
  json(value: JsonValue): Result<Payload, JsonValidationError> {
    return Result.map(
      cloneAndFreezeJson(value),
      (frozen) => Object.freeze({ json: frozen }) as Payload,
    );
  },
  binary(bytes: Uint8Array, contentType: ContentType): Payload {
    return Object.freeze({
      binary: new BinaryPayload(bytes, contentType),
    }) as Payload;
  },
  kind(payload: Payload): PayloadKind {
    return "json" in payload ? PayloadKind.json() : PayloadKind.binary();
  },
} as const;

function normalizePayload(payload: Payload): Payload {
  if ("json" in payload) {
    const frozen = cloneAndFreezeJson(payload.json);
    if (Result.isErr(frozen)) {
      throw new Error(
        `Invalid JSON payload passed to domain model: ${frozen.err.invalidJsonValue.reason}`,
      );
    }
    return Object.freeze({ json: frozen.ok }) as Payload;
  }
  return payload;
}

export type ExpectedVersion =
  | { readonly any: Record<string, never> }
  | { readonly noStream: Record<string, never> }
  | { readonly streamExists: Record<string, never> }
  | { readonly exact: StreamVersion };

export const ExpectedVersion = {
  any(): ExpectedVersion {
    return Object.freeze({ any: UNIT_OBJ });
  },
  noStream(): ExpectedVersion {
    return Object.freeze({ noStream: UNIT_OBJ });
  },
  streamExists(): ExpectedVersion {
    return Object.freeze({ streamExists: UNIT_OBJ });
  },
  exact(version: StreamVersion): ExpectedVersion {
    return Object.freeze({ exact: version });
  },
  matches(expected: ExpectedVersion, actual?: StreamVersion): boolean {
    const req: Record<string, unknown> = {
      expected: encodeExpectedVersionWire(expected),
    };
    if (actual !== undefined) {
      req["actual"] = actual.toString();
    }
    const reply = raw.expected_version_matches(JSON.stringify(req));
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  },
} as const;

export type ReadDirection =
  | { readonly forward: Record<string, never> }
  | { readonly backward: Record<string, never> };

export const ReadDirection = {
  forward(): ReadDirection {
    return Object.freeze({ forward: UNIT_OBJ });
  },
  backward(): ReadDirection {
    return Object.freeze({ backward: UNIT_OBJ });
  },
} as const;

/**
 * Immutable event metadata backed by a `Map<string, string>` (safe against `__proto__` keys).
 */
export class EventMetadata {
  readonly #correlationId: CorrelationId | undefined;
  readonly #causationId: CausationId | undefined;
  readonly #custom: Map<string, string>;

  private constructor(
    correlationId: CorrelationId | undefined,
    causationId: CausationId | undefined,
    custom: Map<string, string>,
  ) {
    this.#correlationId = correlationId;
    this.#causationId = causationId;
    this.#custom = custom;
  }

  static empty(): EventMetadata {
    return new EventMetadata(undefined, undefined, new Map());
  }

  static create(options?: {
    readonly correlationId?: CorrelationId;
    readonly causationId?: CausationId;
    readonly custom?:
      | ReadonlyMap<string, string>
      | readonly (readonly [string, string])[]
      | Readonly<Record<string, string>>;
  }): EventMetadata {
    const map = new Map<string, string>();
    if (options?.custom !== undefined) {
      if (options.custom instanceof Map) {
        for (const [k, v] of options.custom.entries()) {
          map.set(k, v);
        }
      } else if (Array.isArray(options.custom)) {
        for (const [k, v] of options.custom) {
          map.set(k, v);
        }
      } else {
        for (const k of Object.keys(options.custom)) {
          const val = (options.custom as Record<string, string>)[k];
          if (val !== undefined) {
            map.set(k, val);
          }
        }
      }
    }
    return new EventMetadata(options?.correlationId, options?.causationId, map);
  }

  get correlationId(): CorrelationId | undefined {
    return this.#correlationId;
  }

  get causationId(): CausationId | undefined {
    return this.#causationId;
  }

  get(key: string): string | undefined {
    return this.#custom.get(key);
  }

  contains(key: string): boolean {
    return this.#custom.has(key);
  }

  entries(): readonly (readonly [string, string])[] {
    const pairs = Array.from(this.#custom.entries());
    pairs.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
    return Object.freeze(pairs.map(([k, v]) => Object.freeze([k, v] as const)));
  }

  toMap(): Map<string, string> {
    return new Map(this.#custom);
  }

  withCorrelationId(correlationId: CorrelationId | undefined): EventMetadata {
    return new EventMetadata(
      correlationId,
      this.#causationId,
      new Map(this.#custom),
    );
  }

  withCausationId(causationId: CausationId | undefined): EventMetadata {
    return new EventMetadata(
      this.#correlationId,
      causationId,
      new Map(this.#custom),
    );
  }

  withCustom(key: string, value: string): EventMetadata {
    const next = new Map(this.#custom);
    next.set(key, value);
    return new EventMetadata(this.#correlationId, this.#causationId, next);
  }

  withoutCustom(key: string): EventMetadata {
    const next = new Map(this.#custom);
    next.delete(key);
    return new EventMetadata(this.#correlationId, this.#causationId, next);
  }
}

export interface ProposedEvent {
  readonly eventId: EventId;
  readonly eventType: EventType;
  readonly schemaVersion: SchemaVersion;
  readonly payload: Payload;
  readonly metadata: EventMetadata;
}

export const ProposedEvent = {
  create(input: {
    readonly eventId: EventId;
    readonly eventType: EventType;
    readonly schemaVersion?: SchemaVersion;
    readonly payload: Payload;
    readonly metadata?: EventMetadata;
  }): ProposedEvent {
    return Object.freeze({
      eventId: input.eventId,
      eventType: input.eventType,
      schemaVersion: input.schemaVersion ?? SchemaVersion.first(),
      payload: normalizePayload(input.payload),
      metadata: input.metadata ?? EventMetadata.empty(),
    });
  },
} as const;

export interface StoredEvent<E = Payload> {
  readonly eventId: EventId;
  readonly streamId: StreamId;
  readonly streamType: StreamType | undefined;
  readonly streamVersion: StreamVersion;
  readonly globalPosition: GlobalPosition;
  readonly eventType: EventType;
  readonly schemaVersion: SchemaVersion;
  readonly recordedAt: Timestamp;
  readonly metadata: EventMetadata;
  readonly data: E;
}

export const StoredEvent = {
  mapData<E, U>(event: StoredEvent<E>, fn: (data: E) => U): StoredEvent<U> {
    return Object.freeze({
      eventId: event.eventId,
      streamId: event.streamId,
      streamType: event.streamType,
      streamVersion: event.streamVersion,
      globalPosition: event.globalPosition,
      eventType: event.eventType,
      schemaVersion: event.schemaVersion,
      recordedAt: event.recordedAt,
      metadata: event.metadata,
      data: fn(event.data),
    });
  },
} as const;

export interface AppendResult {
  readonly streamId: StreamId;
  readonly nextExpectedVersion: StreamVersion | undefined;
  readonly lastGlobalPosition: GlobalPosition | undefined;
  readonly recordedEvents: readonly StoredEvent<Payload>[];
}

export interface ReadStreamOptions {
  readonly fromVersion?: StreamVersion;
  readonly direction?: ReadDirection;
  readonly batchSize?: BatchSize;
}

export interface ReadAllOptions {
  readonly afterPosition?: GlobalPosition;
  readonly streamType?: StreamType;
  readonly batchSize?: BatchSize;
}

export interface Snapshot {
  readonly streamId: StreamId;
  readonly streamVersion: StreamVersion;
  readonly schemaVersion: SchemaVersion;
  readonly payload: Payload;
  readonly recordedAt: Timestamp;
}

export const Snapshot = {
  create(input: {
    readonly streamId: StreamId;
    readonly streamVersion: StreamVersion;
    readonly schemaVersion?: SchemaVersion;
    readonly payload: Payload;
    readonly recordedAt: Timestamp;
  }): Snapshot {
    return Object.freeze({
      streamId: input.streamId,
      streamVersion: input.streamVersion,
      schemaVersion: input.schemaVersion ?? SchemaVersion.first(),
      payload: normalizePayload(input.payload),
      recordedAt: input.recordedAt,
    });
  },
} as const;

export type SnapshotPolicyError =
  | { readonly nonPositiveInterval: { readonly interval: number } }
  | { readonly invalidInteger: { readonly value: number } };

declare const snapshotPolicyBrand: unique symbol;

export type SnapshotPolicy =
  | { readonly never: Record<string, never>; readonly [snapshotPolicyBrand]: "SnapshotPolicy" }
  | { readonly always: Record<string, never>; readonly [snapshotPolicyBrand]: "SnapshotPolicy" }
  | { readonly every: { readonly interval: number }; readonly [snapshotPolicyBrand]: "SnapshotPolicy" };

export const SnapshotPolicy = {
  never(): SnapshotPolicy {
    return Object.freeze({ never: UNIT_OBJ }) as SnapshotPolicy;
  },
  always(): SnapshotPolicy {
    return Object.freeze({ always: UNIT_OBJ }) as SnapshotPolicy;
  },
  every(interval: number): Result<SnapshotPolicy, SnapshotPolicyError> {
    if (!isValidInt32(interval)) {
      return Result.err({ invalidInteger: { value: interval } });
    }
    if (interval <= 0) {
      return Result.err({ nonPositiveInterval: { interval } });
    }
    if (interval === 1) {
      return Result.ok(SnapshotPolicy.always());
    }
    return Result.ok(
      Object.freeze({ every: Object.freeze({ interval }) }) as SnapshotPolicy,
    );
  },
  interval(policy: SnapshotPolicy): number | undefined {
    if ("never" in policy) return undefined;
    if ("always" in policy) return 1;
    return policy.every.interval;
  },
  shouldSnapshot(
    policy: SnapshotPolicy,
    params: {
      readonly previousSnapshotVersion?: StreamVersion;
      readonly newVersion: StreamVersion;
    },
  ): boolean {
    const req: Record<string, unknown> = {
      policy,
      newVersion: params.newVersion.toString(),
    };
    if (params.previousSnapshotVersion !== undefined) {
      req["previousSnapshotVersion"] = params.previousSnapshotVersion.toString();
    }
    const reply = raw.snapshot_policy_should_snapshot(JSON.stringify(req));
    const parsed = JSON.parse(reply.json) as { ok?: boolean };
    return parsed.ok === true;
  },
} as const;

export type CodecError =
  | { readonly unknownEventType: { readonly eventType: EventType } }
  | {
      readonly payloadMismatch: {
        readonly eventType: EventType;
        readonly expected: PayloadKind;
        readonly actual: PayloadKind;
      };
    }
  | {
      readonly malformedPayload: {
        readonly eventType: EventType;
        readonly reason: string;
      };
    }
  | { readonly encodeFailed: { readonly reason: string } }
  | {
      readonly upcastFailed: {
        readonly eventType: EventType;
        readonly reason: string;
      };
    };

export type EventStoreError =
  | {
      readonly concurrencyConflict: {
        readonly streamId: StreamId;
        readonly expected: ExpectedVersion;
        readonly actual: StreamVersion | undefined;
      };
    }
  | {
      readonly duplicateEventId: {
        readonly streamId: StreamId;
        readonly eventId: EventId;
      };
    }
  | { readonly codecError: CodecError }
  | {
      readonly invalidStream: {
        readonly streamId: StreamId;
        readonly reason: string;
      };
    }
  | { readonly storageError: { readonly reason: string } };

// ---- Clock & IdGenerator ----

export type ClockSpec =
  | { readonly kind: "system" }
  | { readonly kind: "fixed"; readonly timestamp: Timestamp }
  | { readonly kind: "slot"; readonly read: () => Timestamp }
  | { readonly kind: "custom"; readonly fn: () => Timestamp };

const clockSpecs = new WeakMap<Clock, ClockSpec>();

export class Clock {
  readonly #spec: ClockSpec;

  private constructor(spec: ClockSpec) {
    this.#spec = Object.freeze(spec);
    clockSpecs.set(this, this.#spec);
    Object.freeze(this);
  }

  static system(): Clock {
    return new Clock({ kind: "system" });
  }

  static fixed(timestamp: Timestamp): Clock {
    return new Clock({ kind: "fixed", timestamp });
  }

  static custom(fn: () => Timestamp): Clock {
    return new Clock({ kind: "custom", fn });
  }

  now(): Timestamp {
    const spec = this.#spec;
    switch (spec.kind) {
      case "system": {
        const ms = BigInt(Date.now());
        return (ms < 0n ? 0n : ms) as Timestamp;
      }
      case "fixed":
        return spec.timestamp;
      case "slot":
        return spec.read();
      case "custom":
        return spec.fn();
    }
  }
}

export function createSlotClock(read: () => Timestamp): Clock {
  return Clock.custom(read);
}

export function inspectClock(clock: Clock): ClockSpec {
  const spec = clockSpecs.get(clock);
  if (spec === undefined) {
    throw new Error("Invalid Clock instance");
  }
  return spec;
}

/**
 * Safely sample a `Clock` before entering MoonBit FFI, failing closed if a custom clock throws
 * or returns a non-bigint / negative / out-of-range value.
 */
export function sampleClockSafely(
  clock: Clock,
): Result<Timestamp, EventStoreError> {
  let spec: ClockSpec;
  try {
    spec = inspectClock(clock);
  } catch (err) {
    return Result.err({
      storageError: {
        reason: err instanceof Error ? err.message : String(err),
      },
    });
  }
  if (spec.kind === "system") {
    const ms = BigInt(Date.now());
    return Result.ok((ms < 0n ? 0n : ms) as Timestamp);
  }
  if (spec.kind === "fixed") {
    if (
      typeof spec.timestamp !== "bigint" ||
      !isValidInt64(spec.timestamp) ||
      spec.timestamp < 0n
    ) {
      return Result.err({
        storageError: {
          reason: `Clock.fixed holds invalid Timestamp: ${String(spec.timestamp)}`,
        },
      });
    }
    return Result.ok(spec.timestamp);
  }
  const reader = spec.kind === "slot" ? spec.read : spec.fn;
  try {
    const value = reader();
    if (typeof value !== "bigint" || !isValidInt64(value) || value < 0n) {
      return Result.err({
        storageError: {
          reason: `Clock.custom returned invalid Timestamp: ${String(value)}`,
        },
      });
    }
    return Result.ok(value as Timestamp);
  } catch (err) {
    return Result.err({
      storageError: {
        reason: `Clock.custom threw: ${err instanceof Error ? err.message : String(err)}`,
      },
    });
  }
}

/**
 * Per-database-handle write coordinator ensuring concurrent writes under `Clock.custom`
 * (or `FakeClock` slots) never race on the store's MoonBit clock slot.
 */
export class ClockWriteCoordinator {
  readonly #clock: Clock;
  readonly #setClock: (millisStr: string) => Result<void, EventStoreError>;
  #queue: Promise<void> = Promise.resolve();

  constructor(
    clock: Clock,
    setClock: (millisStr: string) => Result<void, EventStoreError>,
  ) {
    this.#clock = clock;
    this.#setClock = setClock;
  }

  get clockMode(): "system" | "fixed" | "custom" {
    const kind = inspectClock(this.#clock).kind;
    if (kind === "system") return "system";
    if (kind === "fixed") return "fixed";
    return "custom";
  }

  get initialMillisStr(): string {
    const spec = inspectClock(this.#clock);
    if (spec.kind === "fixed") return spec.timestamp.toString();
    return "0";
  }

  async runWrite<T>(
    action: () => Promise<Result<T, EventStoreError>> | Result<T, EventStoreError>,
  ): Promise<Result<T, EventStoreError>> {
    const kind = inspectClock(this.#clock).kind;
    if (kind === "system" || kind === "fixed") {
      return await action();
    }
    let release!: () => void;
    const prev = this.#queue;
    this.#queue = new Promise<void>((resolve) => {
      release = resolve;
    });
    await prev;
    try {
      const sampled = sampleClockSafely(this.#clock);
      if (Result.isErr(sampled)) {
        return sampled;
      }
      const setRes = this.#setClock(sampled.ok.toString());
      if (Result.isErr(setRes)) {
        return setRes;
      }
      return await action();
    } finally {
      release();
    }
  }
}

export class IdGenerator {
  readonly #next: () => EventId;

  private constructor(next: () => EventId) {
    this.#next = next;
  }

  static create(next: () => EventId): IdGenerator {
    return new IdGenerator(next);
  }

  static fixed(eventId: EventId): IdGenerator {
    return new IdGenerator(() => eventId);
  }

  next(): EventId {
    return this.#next();
  }
}

// ---- Wire Encoders & Decoders (shared with adapters via ./bridge) ----

export function encodeExpectedVersionWire(expected: ExpectedVersion): unknown {
  if ("any" in expected) return { any: {} };
  if ("noStream" in expected) return { noStream: {} };
  if ("streamExists" in expected) return { streamExists: {} };
  return { exact: expected.exact.toString() };
}

export function decodeExpectedVersionWire(rawVal: unknown): ExpectedVersion {
  const o = rawVal as Record<string, unknown>;
  if ("any" in o) return ExpectedVersion.any();
  if ("noStream" in o) return ExpectedVersion.noStream();
  if ("streamExists" in o) return ExpectedVersion.streamExists();
  return ExpectedVersion.exact(BigInt(o["exact"] as string) as StreamVersion);
}

export function encodePayloadWire(
  payload: Payload,
  blobs: Uint8Array[],
): unknown {
  if ("json" in payload) {
    return { json: payload.json };
  }
  const blobIndex = blobs.length;
  blobs.push(payload.binary.toBytes());
  return {
    binary: {
      blobIndex,
      contentType: payload.binary.contentType,
    },
  };
}

export function decodePayloadWire(
  rawVal: unknown,
  blobs: readonly Uint8Array[],
): Payload {
  const o = rawVal as Record<string, unknown>;
  if ("json" in o) {
    const frozen = cloneAndFreezeJson(o["json"]);
    if (Result.isErr(frozen)) {
      throw new Error(
        `Invalid wire JSON payload: ${frozen.err.invalidJsonValue.reason}`,
      );
    }
    return Object.freeze({ json: frozen.ok }) as Payload;
  }
  const bin = o["binary"] as { blobIndex: number; contentType: string };
  const bytes = blobs[bin.blobIndex];
  if (bytes === undefined) {
    throw new Error(`Missing wire binary blob sidecar at index ${bin.blobIndex}`);
  }
  return Payload.binary(bytes, bin.contentType as ContentType);
}

export function encodeMetadataWire(metadata: EventMetadata): unknown {
  const out: Record<string, unknown> = {
    custom: metadata.entries().map(([k, v]) => [k, v]),
  };
  if (metadata.correlationId !== undefined) {
    out["correlationId"] = metadata.correlationId;
  }
  if (metadata.causationId !== undefined) {
    out["causationId"] = metadata.causationId;
  }
  return out;
}

export function decodeMetadataWire(rawVal: unknown): EventMetadata {
  const o = rawVal as {
    correlationId?: string;
    causationId?: string;
    custom?: readonly (readonly [string, string])[];
  };
  const opts: {
    correlationId?: CorrelationId;
    causationId?: CausationId;
    custom?: readonly (readonly [string, string])[];
  } = {};
  if (o.correlationId !== undefined) {
    opts.correlationId = o.correlationId as CorrelationId;
  }
  if (o.causationId !== undefined) {
    opts.causationId = o.causationId as CausationId;
  }
  if (o.custom !== undefined) {
    opts.custom = o.custom;
  }
  return EventMetadata.create(opts);
}

export function encodeProposedEventWire(
  event: ProposedEvent,
  blobs: Uint8Array[],
): unknown {
  return {
    eventId: event.eventId,
    eventType: event.eventType,
    schemaVersion: event.schemaVersion,
    payload: encodePayloadWire(event.payload, blobs),
    metadata: encodeMetadataWire(event.metadata),
  };
}

export function decodeStoredEventWire(
  rawVal: unknown,
  blobs: readonly Uint8Array[],
): StoredEvent<Payload> {
  const o = rawVal as {
    eventId: string;
    streamId: string;
    streamType?: string;
    streamVersion: string;
    globalPosition: string;
    eventType: string;
    schemaVersion: number;
    recordedAt: string;
    metadata: unknown;
    data: unknown;
  };
  return Object.freeze({
    eventId: o.eventId as EventId,
    streamId: o.streamId as StreamId,
    streamType: o.streamType as StreamType | undefined,
    streamVersion: BigInt(o.streamVersion) as StreamVersion,
    globalPosition: BigInt(o.globalPosition) as GlobalPosition,
    eventType: o.eventType as EventType,
    schemaVersion: o.schemaVersion as SchemaVersion,
    recordedAt: BigInt(o.recordedAt) as Timestamp,
    metadata: decodeMetadataWire(o.metadata),
    data: decodePayloadWire(o.data, blobs),
  });
}

export function decodeAppendResultWire(
  rawVal: unknown,
  blobs: readonly Uint8Array[],
): AppendResult {
  const o = rawVal as {
    streamId: string;
    nextExpectedVersion?: string;
    lastGlobalPosition?: string;
    recordedEvents: readonly unknown[];
  };
  return Object.freeze({
    streamId: o.streamId as StreamId,
    nextExpectedVersion:
      o.nextExpectedVersion !== undefined
        ? (BigInt(o.nextExpectedVersion) as StreamVersion)
        : undefined,
    lastGlobalPosition:
      o.lastGlobalPosition !== undefined
        ? (BigInt(o.lastGlobalPosition) as GlobalPosition)
        : undefined,
    recordedEvents: Object.freeze(
      o.recordedEvents.map((ev) => decodeStoredEventWire(ev, blobs)),
    ),
  });
}

export function encodeReadStreamOptionsWire(
  options?: ReadStreamOptions,
): Record<string, unknown> {
  const out: Record<string, unknown> = {
    direction: options?.direction ?? ReadDirection.forward(),
  };
  if (options?.fromVersion !== undefined) {
    out["fromVersion"] = options.fromVersion.toString();
  }
  if (options?.batchSize !== undefined) {
    out["batchSize"] = options.batchSize;
  }
  return out;
}

export function encodeReadAllOptionsWire(
  options?: ReadAllOptions,
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (options?.afterPosition !== undefined) {
    out["afterPosition"] = options.afterPosition.toString();
  }
  if (options?.streamType !== undefined) {
    out["streamType"] = options.streamType;
  }
  if (options?.batchSize !== undefined) {
    out["batchSize"] = options.batchSize;
  }
  return out;
}

export function encodeSnapshotWire(
  snapshot: Snapshot,
  blobs: Uint8Array[],
): unknown {
  return {
    streamId: snapshot.streamId,
    streamVersion: snapshot.streamVersion.toString(),
    schemaVersion: snapshot.schemaVersion,
    payload: encodePayloadWire(snapshot.payload, blobs),
    recordedAt: snapshot.recordedAt.toString(),
  };
}

export function decodeSnapshotWire(
  rawVal: unknown,
  blobs: readonly Uint8Array[],
): Snapshot {
  const o = rawVal as {
    streamId: string;
    streamVersion: string;
    schemaVersion: number;
    payload: unknown;
    recordedAt: string;
  };
  return Object.freeze({
    streamId: o.streamId as StreamId,
    streamVersion: BigInt(o.streamVersion) as StreamVersion,
    schemaVersion: o.schemaVersion as SchemaVersion,
    payload: decodePayloadWire(o.payload, blobs),
    recordedAt: BigInt(o.recordedAt) as Timestamp,
  });
}

export function decodeCodecErrorWire(rawVal: unknown): CodecError {
  const o = rawVal as Record<string, Record<string, unknown>>;
  if ("unknownEventType" in o && o["unknownEventType"] !== undefined) {
    return Object.freeze({
      unknownEventType: Object.freeze({
        eventType: o["unknownEventType"]["eventType"] as EventType,
      }),
    });
  }
  if ("payloadMismatch" in o && o["payloadMismatch"] !== undefined) {
    const pm = o["payloadMismatch"];
    return Object.freeze({
      payloadMismatch: Object.freeze({
        eventType: pm["eventType"] as EventType,
        expected:
          "json" in (pm["expected"] as Record<string, unknown>)
            ? PayloadKind.json()
            : PayloadKind.binary(),
        actual:
          "json" in (pm["actual"] as Record<string, unknown>)
            ? PayloadKind.json()
            : PayloadKind.binary(),
      }),
    });
  }
  if ("malformedPayload" in o && o["malformedPayload"] !== undefined) {
    const mp = o["malformedPayload"];
    return Object.freeze({
      malformedPayload: Object.freeze({
        eventType: mp["eventType"] as EventType,
        reason: mp["reason"] as string,
      }),
    });
  }
  if ("encodeFailed" in o && o["encodeFailed"] !== undefined) {
    return Object.freeze({
      encodeFailed: Object.freeze({
        reason: o["encodeFailed"]["reason"] as string,
      }),
    });
  }
  if ("upcastFailed" in o && o["upcastFailed"] !== undefined) {
    const uf = o["upcastFailed"];
    return Object.freeze({
      upcastFailed: Object.freeze({
        eventType: uf["eventType"] as EventType,
        reason: uf["reason"] as string,
      }),
    });
  }
  return Object.freeze({
    encodeFailed: Object.freeze({ reason: JSON.stringify(rawVal) }),
  });
}

export function decodeEventStoreErrorWire(rawVal: unknown): EventStoreError {
  const o = rawVal as Record<string, unknown>;
  if ("concurrencyConflict" in o) {
    const cc = o["concurrencyConflict"] as {
      streamId: string;
      expected: unknown;
      actual?: string;
    };
    return Object.freeze({
      concurrencyConflict: Object.freeze({
        streamId: cc.streamId as StreamId,
        expected: decodeExpectedVersionWire(cc.expected),
        actual:
          cc.actual !== undefined
            ? (BigInt(cc.actual) as StreamVersion)
            : undefined,
      }),
    });
  }
  if ("duplicateEventId" in o) {
    const dup = o["duplicateEventId"] as { streamId: string; eventId: string };
    return Object.freeze({
      duplicateEventId: Object.freeze({
        streamId: dup.streamId as StreamId,
        eventId: dup.eventId as EventId,
      }),
    });
  }
  if ("codecError" in o) {
    return Object.freeze({
      codecError: decodeCodecErrorWire(o["codecError"]),
    });
  }
  if ("invalidStream" in o) {
    const inv = o["invalidStream"] as { streamId: string; reason: string };
    return Object.freeze({
      invalidStream: Object.freeze({
        streamId: inv.streamId as StreamId,
        reason: inv.reason,
      }),
    });
  }
  if ("storageError" in o) {
    const se = o["storageError"] as { reason: string };
    return Object.freeze({
      storageError: Object.freeze({ reason: se.reason }),
    });
  }
  return Object.freeze({
    storageError: Object.freeze({ reason: JSON.stringify(rawVal) }),
  });
}

export function encodeEventStoreErrorWire(err: EventStoreError): unknown {
  if ("concurrencyConflict" in err) {
    const cc: Record<string, unknown> = {
      streamId: err.concurrencyConflict.streamId,
      expected: encodeExpectedVersionWire(err.concurrencyConflict.expected),
    };
    if (err.concurrencyConflict.actual !== undefined) {
      cc["actual"] = err.concurrencyConflict.actual.toString();
    }
    return { concurrencyConflict: cc };
  }
  if ("duplicateEventId" in err) {
    return {
      duplicateEventId: {
        streamId: err.duplicateEventId.streamId,
        eventId: err.duplicateEventId.eventId,
      },
    };
  }
  if ("codecError" in err) {
    return { codecError: err.codecError };
  }
  if ("invalidStream" in err) {
    return {
      invalidStream: {
        streamId: err.invalidStream.streamId,
        reason: err.invalidStream.reason,
      },
    };
  }
  return { storageError: { reason: err.storageError.reason } };
}
