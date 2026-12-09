import * as raw from "./bridge/raw.js";
import { Result } from "./result.js";

export const INT32_MIN = -2147483648;
export const INT32_MAX = 2147483647;
export const INT64_MIN = -9223372036854775808n;
export const INT64_MAX = 9223372036854775807n;

declare const streamIdBrand: unique symbol;
declare const streamTypeBrand: unique symbol;
declare const eventIdBrand: unique symbol;
declare const eventTypeBrand: unique symbol;
declare const contentTypeBrand: unique symbol;
declare const correlationIdBrand: unique symbol;
declare const causationIdBrand: unique symbol;
declare const projectionNameBrand: unique symbol;
declare const streamVersionBrand: unique symbol;
declare const globalPositionBrand: unique symbol;
declare const snapshotVersionBrand: unique symbol;
declare const schemaVersionBrand: unique symbol;
declare const batchSizeBrand: unique symbol;
declare const retryPolicyBrand: unique symbol;
declare const timestampBrand: unique symbol;

export type StreamId = string & { readonly [streamIdBrand]: "StreamId" };
export type StreamType = string & { readonly [streamTypeBrand]: "StreamType" };
export type EventId = string & { readonly [eventIdBrand]: "EventId" };
export type EventType = string & { readonly [eventTypeBrand]: "EventType" };
export type ContentType = string & {
  readonly [contentTypeBrand]: "ContentType";
};
export type CorrelationId = string & {
  readonly [correlationIdBrand]: "CorrelationId";
};
export type CausationId = string & {
  readonly [causationIdBrand]: "CausationId";
};
export type ProjectionName = string & {
  readonly [projectionNameBrand]: "ProjectionName";
};
export type StreamVersion = bigint & {
  readonly [streamVersionBrand]: "StreamVersion";
};
export type GlobalPosition = bigint & {
  readonly [globalPositionBrand]: "GlobalPosition";
};
export type SnapshotVersion = bigint & {
  readonly [snapshotVersionBrand]: "SnapshotVersion";
};
export type SchemaVersion = number & {
  readonly [schemaVersionBrand]: "SchemaVersion";
};
export type BatchSize = number & { readonly [batchSizeBrand]: "BatchSize" };
export type RetryPolicy = number & {
  readonly [retryPolicyBrand]: "RetryPolicy";
};
export type Timestamp = bigint & { readonly [timestampBrand]: "Timestamp" };

export type StringIdError =
  | { readonly empty: { readonly input: string } }
  | { readonly surroundingWhitespace: { readonly input: string } }
  | { readonly controlCharacter: { readonly input: string } }
  | {
      readonly tooLong: {
        readonly input: string;
        readonly maxLength: number;
        readonly actualLength: number;
      };
    };

export type StreamIdError = StringIdError;
export type StreamTypeError = StringIdError;
export type EventIdError = StringIdError;
export type EventTypeError = StringIdError;
export type CorrelationIdError = StringIdError;
export type CausationIdError = StringIdError;
export type ProjectionNameError = StringIdError;

export type ContentTypeError =
  | StringIdError
  | { readonly invalidFormat: { readonly input: string } };

export type StreamVersionError =
  | { readonly nonPositive: { readonly value: bigint } }
  | { readonly outOfRange: { readonly value: bigint } };

export type GlobalPositionError =
  | { readonly nonPositive: { readonly value: bigint } }
  | { readonly outOfRange: { readonly value: bigint } };

export type SnapshotVersionError =
  | { readonly nonPositive: { readonly value: bigint } }
  | { readonly outOfRange: { readonly value: bigint } };

export type SchemaVersionError =
  | { readonly nonPositive: { readonly value: number } }
  | { readonly invalidInteger: { readonly value: number } };

export type BatchSizeError =
  | { readonly nonPositive: { readonly value: number } }
  | { readonly invalidInteger: { readonly value: number } };

export type RetryPolicyError =
  | { readonly nonPositiveMaxAttempts: { readonly maxAttempts: number } }
  | { readonly invalidInteger: { readonly value: number } };

export type TimestampError =
  | { readonly negative: { readonly epochMillis: bigint } }
  | {
      readonly overflow: {
        readonly baseMillis: bigint;
        readonly deltaMillis: bigint;
      };
    }
  | { readonly outOfRange: { readonly value: bigint } };

export type OverflowError = {
  readonly maxValueExceeded: { readonly typeName: string };
};

export function version(): string {
  return raw.version();
}

export function isValidInt32(value: number): boolean {
  return (
    typeof value === "number" &&
    Number.isInteger(value) &&
    value >= INT32_MIN &&
    value <= INT32_MAX
  );
}

export function isValidInt64(value: bigint): boolean {
  return (
    typeof value === "bigint" && value >= INT64_MIN && value <= INT64_MAX
  );
}

function parseStringPrimitive<T extends string, E>(
  kind: string,
  input: string,
): Result<T, E> {
  const reply = raw.parse_primitive(kind, JSON.stringify(input));
  const parsed = JSON.parse(reply.json) as
    | { ok: string }
    | { err: E };
  if ("ok" in parsed) {
    return Result.ok(parsed.ok as T);
  }
  return Result.err(parsed.err);
}

function parseInt64Positive<T extends bigint>(
  kind: string,
  value: bigint,
): Result<
  T,
  | { readonly nonPositive: { readonly value: bigint } }
  | { readonly outOfRange: { readonly value: bigint } }
> {
  if (!isValidInt64(value)) {
    return Result.err({ outOfRange: { value } });
  }
  const reply = raw.parse_primitive(kind, JSON.stringify(value.toString()));
  const parsed = JSON.parse(reply.json) as
    | { ok: string }
    | { err: { nonPositive?: { value: string } } };
  if ("ok" in parsed) {
    return Result.ok(BigInt(parsed.ok) as T);
  }
  return Result.err({
    nonPositive: { value: BigInt(parsed.err.nonPositive?.value ?? value.toString()) },
  });
}

function parseInt32Positive<T extends number>(
  kind: string,
  value: number,
): Result<
  T,
  | { readonly nonPositive: { readonly value: number } }
  | { readonly invalidInteger: { readonly value: number } }
> {
  if (!isValidInt32(value)) {
    return Result.err({ invalidInteger: { value } });
  }
  const reply = raw.parse_primitive(kind, JSON.stringify(value));
  const parsed = JSON.parse(reply.json) as
    | { ok: number }
    | { err: { nonPositive?: { value: number } } };
  if ("ok" in parsed) {
    return Result.ok(parsed.ok as T);
  }
  return Result.err({
    nonPositive: { value: parsed.err.nonPositive?.value ?? value },
  });
}

export const StreamId = {
  parse(input: string): Result<StreamId, StreamIdError> {
    return parseStringPrimitive<StreamId, StreamIdError>("streamId", input);
  },
  asString(id: StreamId): string {
    return id;
  },
} as const;

export const StreamType = {
  parse(input: string): Result<StreamType, StreamTypeError> {
    return parseStringPrimitive<StreamType, StreamTypeError>(
      "streamType",
      input,
    );
  },
  asString(value: StreamType): string {
    return value;
  },
} as const;

export const EventId = {
  parse(input: string): Result<EventId, EventIdError> {
    return parseStringPrimitive<EventId, EventIdError>("eventId", input);
  },
  asString(id: EventId): string {
    return id;
  },
} as const;

export const EventType = {
  parse(input: string): Result<EventType, EventTypeError> {
    return parseStringPrimitive<EventType, EventTypeError>("eventType", input);
  },
  asString(value: EventType): string {
    return value;
  },
} as const;

export const ContentType = {
  parse(input: string): Result<ContentType, ContentTypeError> {
    return parseStringPrimitive<ContentType, ContentTypeError>(
      "contentType",
      input,
    );
  },
  asString(value: ContentType): string {
    return value;
  },
} as const;

export const CorrelationId = {
  parse(input: string): Result<CorrelationId, CorrelationIdError> {
    return parseStringPrimitive<CorrelationId, CorrelationIdError>(
      "correlationId",
      input,
    );
  },
  asString(value: CorrelationId): string {
    return value;
  },
} as const;

export const CausationId = {
  parse(input: string): Result<CausationId, CausationIdError> {
    return parseStringPrimitive<CausationId, CausationIdError>(
      "causationId",
      input,
    );
  },
  asString(value: CausationId): string {
    return value;
  },
} as const;

export const ProjectionName = {
  parse(input: string): Result<ProjectionName, ProjectionNameError> {
    return parseStringPrimitive<ProjectionName, ProjectionNameError>(
      "projectionName",
      input,
    );
  },
  asString(value: ProjectionName): string {
    return value;
  },
} as const;

export const StreamVersion = {
  parse(value: bigint): Result<StreamVersion, StreamVersionError> {
    return parseInt64Positive<StreamVersion>("streamVersion", value);
  },
  first(): StreamVersion {
    return 1n as StreamVersion;
  },
  next(value: StreamVersion): Result<StreamVersion, OverflowError> {
    if (value >= INT64_MAX) {
      return Result.err({ maxValueExceeded: { typeName: "StreamVersion" } });
    }
    return Result.ok((value + 1n) as StreamVersion);
  },
  toBigInt(value: StreamVersion): bigint {
    return value;
  },
} as const;

export const GlobalPosition = {
  parse(value: bigint): Result<GlobalPosition, GlobalPositionError> {
    return parseInt64Positive<GlobalPosition>("globalPosition", value);
  },
  first(): GlobalPosition {
    return 1n as GlobalPosition;
  },
  next(value: GlobalPosition): Result<GlobalPosition, OverflowError> {
    if (value >= INT64_MAX) {
      return Result.err({ maxValueExceeded: { typeName: "GlobalPosition" } });
    }
    return Result.ok((value + 1n) as GlobalPosition);
  },
  toBigInt(value: GlobalPosition): bigint {
    return value;
  },
} as const;

export const SnapshotVersion = {
  parse(value: bigint): Result<SnapshotVersion, SnapshotVersionError> {
    return parseInt64Positive<SnapshotVersion>("snapshotVersion", value);
  },
  first(): SnapshotVersion {
    return 1n as SnapshotVersion;
  },
  next(value: SnapshotVersion): Result<SnapshotVersion, OverflowError> {
    if (value >= INT64_MAX) {
      return Result.err({
        maxValueExceeded: { typeName: "SnapshotVersion" },
      });
    }
    return Result.ok((value + 1n) as SnapshotVersion);
  },
  toBigInt(value: SnapshotVersion): bigint {
    return value;
  },
} as const;

export const SchemaVersion = {
  parse(value: number): Result<SchemaVersion, SchemaVersionError> {
    return parseInt32Positive<SchemaVersion>("schemaVersion", value);
  },
  first(): SchemaVersion {
    return 1 as SchemaVersion;
  },
  next(value: SchemaVersion): Result<SchemaVersion, OverflowError> {
    if (value >= INT32_MAX) {
      return Result.err({ maxValueExceeded: { typeName: "SchemaVersion" } });
    }
    return Result.ok((value + 1) as SchemaVersion);
  },
  toNumber(value: SchemaVersion): number {
    return value;
  },
} as const;

export const BatchSize = {
  parse(value: number): Result<BatchSize, BatchSizeError> {
    return parseInt32Positive<BatchSize>("batchSize", value);
  },
  first(): BatchSize {
    return 1 as BatchSize;
  },
  next(value: BatchSize): Result<BatchSize, OverflowError> {
    if (value >= INT32_MAX) {
      return Result.err({ maxValueExceeded: { typeName: "BatchSize" } });
    }
    return Result.ok((value + 1) as BatchSize);
  },
  toNumber(value: BatchSize): number {
    return value;
  },
} as const;

export const RetryPolicy = {
  parse(maxAttempts: number): Result<RetryPolicy, RetryPolicyError> {
    if (!isValidInt32(maxAttempts)) {
      return Result.err({ invalidInteger: { value: maxAttempts } });
    }
    const reply = raw.parse_primitive("retryPolicy", JSON.stringify(maxAttempts));
    const parsed = JSON.parse(reply.json) as
      | { ok: number }
      | { err: { nonPositiveMaxAttempts?: { maxAttempts: number } } };
    if ("ok" in parsed) {
      return Result.ok(parsed.ok as RetryPolicy);
    }
    return Result.err({
      nonPositiveMaxAttempts: {
        maxAttempts: parsed.err.nonPositiveMaxAttempts?.maxAttempts ?? maxAttempts,
      },
    });
  },
  noRetry(): RetryPolicy {
    return 1 as RetryPolicy;
  },
  defaultPolicy(): RetryPolicy {
    return 3 as RetryPolicy;
  },
  maxAttempts(policy: RetryPolicy): number {
    return policy;
  },
} as const;

export const Timestamp = {
  parse(epochMillis: bigint): Result<Timestamp, TimestampError> {
    if (!isValidInt64(epochMillis)) {
      return Result.err({ outOfRange: { value: epochMillis } });
    }
    const reply = raw.parse_primitive(
      "timestamp",
      JSON.stringify(epochMillis.toString()),
    );
    const parsed = JSON.parse(reply.json) as
      | { ok: string }
      | { err: { negative?: { epochMillis: string } } };
    if ("ok" in parsed) {
      return Result.ok(BigInt(parsed.ok) as Timestamp);
    }
    return Result.err({
      negative: {
        epochMillis: BigInt(
          parsed.err.negative?.epochMillis ?? epochMillis.toString(),
        ),
      },
    });
  },
  zero(): Timestamp {
    return 0n as Timestamp;
  },
  epochMillis(ts: Timestamp): bigint {
    return ts;
  },
  addMillis(
    base: Timestamp,
    deltaMillis: bigint,
  ): Result<Timestamp, TimestampError> {
    if (!isValidInt64(deltaMillis)) {
      return Result.err({ outOfRange: { value: deltaMillis } });
    }
    const reply = raw.timestamp_add_millis(
      base.toString(),
      deltaMillis.toString(),
    );
    const parsed = JSON.parse(reply.json) as
      | { ok: string }
      | {
          err: {
            negative?: { epochMillis: string };
            overflow?: { baseMillis: string; deltaMillis: string };
          };
        };
    if ("ok" in parsed) {
      return Result.ok(BigInt(parsed.ok) as Timestamp);
    }
    if (parsed.err.negative !== undefined) {
      return Result.err({
        negative: { epochMillis: BigInt(parsed.err.negative.epochMillis) },
      });
    }
    if (parsed.err.overflow !== undefined) {
      return Result.err({
        overflow: {
          baseMillis: BigInt(parsed.err.overflow.baseMillis),
          deltaMillis: BigInt(parsed.err.overflow.deltaMillis),
        },
      });
    }
    return Result.err({ outOfRange: { value: deltaMillis } });
  },
} as const;
