import {
  type EventId,
  Result,
  type StreamId,
  type StreamVersion,
} from "@moonrockz/eventing";
import type { BridgeReply } from "@moonrockz/eventing/bridge";

export const UNIT_OBJ: Record<string, never> = Object.freeze({});

declare const branchBrand: unique symbol;
declare const attemptsBrand: unique symbol;
declare const batchIdBrand: unique symbol;
declare const cursorBrand: unique symbol;
declare const ownerBrand: unique symbol;
declare const repoBrand: unique symbol;
declare const apiBaseBrand: unique symbol;
declare const queueDirBrand: unique symbol;
declare const browserDbNameBrand: unique symbol;
declare const browserChannelNameBrand: unique symbol;

export type Branch = string & { readonly [branchBrand]: "Branch" };
export type Attempts = number & { readonly [attemptsBrand]: "Attempts" };
export type BatchId = string & { readonly [batchIdBrand]: "BatchId" };
export type Cursor = string & { readonly [cursorBrand]: "Cursor" };
export type GitHubOwner = string & { readonly [ownerBrand]: "GitHubOwner" };
export type GitHubRepo = string & { readonly [repoBrand]: "GitHubRepo" };
export type GitHubApiBase = string & {
  readonly [apiBaseBrand]: "GitHubApiBase";
};
export type QueueDir = string & { readonly [queueDirBrand]: "QueueDir" };
export type BrowserDbName = string & {
  readonly [browserDbNameBrand]: "BrowserDbName";
};
export type BrowserChannelName = string & {
  readonly [browserChannelNameBrand]: "BrowserChannelName";
};

export class GitHubToken {
  readonly #secret: string;

  /** @internal */
  constructor(secret: string) {
    this.#secret = secret;
    Object.freeze(this);
  }

  /** @internal */
  _secret(): string {
    return this.#secret;
  }

  toString(): string {
    return "GitHubToken(<redacted>)";
  }

  toJSON(): string {
    return "GitHubToken(<redacted>)";
  }
}

export interface GitHubConfig {
  readonly owner: GitHubOwner;
  readonly repo: GitHubRepo;
  readonly token: GitHubToken;
  readonly apiBase?: GitHubApiBase;
  readonly userAgent?: string;
}

export type GitJournalError =
  | { readonly invalidBranch: { readonly value: string } }
  | { readonly invalidAttempts: { readonly count: number } }
  | {
      readonly commandFailed: {
        readonly command: string;
        readonly code: number;
      };
    }
  | { readonly invalidObject: { readonly kind: string } }
  | { readonly localContention: Record<string, never> }
  | { readonly historyReplaced: Record<string, never> }
  | { readonly emptyBatch: Record<string, never> }
  | { readonly limitExceeded: { readonly kind: string } }
  | { readonly invalidRecord: { readonly kind: string } }
  | { readonly identityConflict: { readonly id: string } }
  | { readonly changedPrefix: { readonly streamId: string } }
  | { readonly diverged: Record<string, never> }
  | { readonly invalidOwner: { readonly value: string } }
  | { readonly invalidRepo: { readonly value: string } }
  | { readonly invalidToken: Record<string, never> }
  | { readonly invalidApiBase: { readonly value: string } }
  | { readonly invalidUserAgent: { readonly value: string } }
  | { readonly invalidDatabaseName: { readonly value: string } }
  | { readonly invalidChannelName: { readonly value: string } }
  | { readonly unavailable: { readonly reason: string } }
  | {
      readonly unsupportedSchemaVersion: {
        readonly found: number;
        readonly maxSupported: number;
      };
    }
  | { readonly closed: { readonly reason: string } }
  | { readonly storageError: { readonly reason: string } }
  | { readonly callbackError: { readonly reason: string } }
  | { readonly invalidHandle: { readonly reason: string } }
  | { readonly wireError: { readonly raw: unknown } };

export interface QueueNotification {
  readonly database: BrowserDbName;
  readonly branch: Branch;
  readonly localRef: string;
  readonly published: string | null;
  readonly version: bigint;
}

export interface Prefix {
  readonly version: StreamVersion | null;
  readonly digest: string;
}

export class JournalEvent {
  readonly id: EventId;
  readonly #payload: Uint8Array;

  private constructor(id: EventId, payload: Uint8Array) {
    this.id = id;
    this.#payload = Uint8Array.from(payload);
    Object.freeze(this);
  }

  static create(params: {
    readonly id: EventId;
    readonly payload: Uint8Array;
  }): JournalEvent {
    return new JournalEvent(params.id, params.payload);
  }

  toBytes(): Uint8Array {
    return Uint8Array.from(this.#payload);
  }
}

export interface Batch {
  readonly id: BatchId;
  readonly stream: StreamId;
  readonly base: Prefix;
  readonly events: readonly JournalEvent[];
}

export interface JournalEntry {
  readonly batch: Batch;
  readonly tail: Prefix;
}

export type Receipt =
  | { readonly queued: Batch }
  | { readonly published: JournalEntry };

export type Push =
  | { readonly noChange: Record<string, never> }
  | { readonly sent: Record<string, never> }
  | { readonly unconfirmed: Record<string, never> };

export type Block =
  | { readonly incompatible: Record<string, never> }
  | { readonly capacity: Record<string, never> }
  | { readonly identity: { readonly id: string } }
  | { readonly dependency: { readonly batchId: BatchId } };

export interface Conflict {
  readonly proposal: Batch;
  readonly observed: Prefix;
  readonly reason: Block;
}

export type Outcome =
  | { readonly confirmed: Record<string, never> }
  | { readonly deferred: Record<string, never> }
  | { readonly conflicted: { readonly conflicts: readonly Conflict[] } };

export interface StreamTail {
  readonly stream: StreamId;
  readonly tail: Prefix;
}

export interface Revision {
  readonly commitId: string | null;
  readonly streams: readonly StreamTail[];
  readonly entries: readonly JournalEntry[];
  readonly cursor: Cursor;
}

export interface ScanResult {
  readonly entries: readonly JournalEntry[];
  readonly cursor: Cursor;
}

export interface SyncResult {
  readonly revision: Revision;
  readonly pending: readonly Batch[];
  readonly outcome: Outcome;
}

export type ReplayDecision =
  | { readonly acceptReplay: Record<string, never> }
  | { readonly rejectReplay: Record<string, never> };

export const ReplayDecision = {
  acceptReplay(): ReplayDecision {
    return Object.freeze({ acceptReplay: UNIT_OBJ });
  },
  rejectReplay(): ReplayDecision {
    return Object.freeze({ rejectReplay: UNIT_OBJ });
  },
} as const;

export type ReplayCallback = (
  batch: Batch,
  observed: readonly JournalEntry[],
) => ReplayDecision;

interface WireEnvelope {
  readonly ok?: unknown;
  readonly err?: unknown;
}

export function parseEnvelope(
  reply: BridgeReply,
): Result<unknown, GitJournalError> {
  const parsed = JSON.parse(reply.json) as WireEnvelope;
  if ("ok" in parsed) {
    return Result.ok(parsed.ok);
  }
  return Result.err(decodeWireError(parsed.err));
}

export function decodeWireError(raw: unknown): GitJournalError {
  if (raw !== null && typeof raw === "object") {
    const obj = raw as Record<string, unknown>;
    if (
      "invalidBranch" in obj ||
      "invalidAttempts" in obj ||
      "commandFailed" in obj ||
      "invalidObject" in obj ||
      "localContention" in obj ||
      "historyReplaced" in obj ||
      "emptyBatch" in obj ||
      "limitExceeded" in obj ||
      "invalidRecord" in obj ||
      "identityConflict" in obj ||
      "changedPrefix" in obj ||
      "diverged" in obj ||
      "invalidOwner" in obj ||
      "invalidRepo" in obj ||
      "invalidToken" in obj ||
      "invalidApiBase" in obj ||
      "invalidUserAgent" in obj ||
      "invalidDatabaseName" in obj ||
      "invalidChannelName" in obj ||
      "unavailable" in obj ||
      "unsupportedSchemaVersion" in obj ||
      "closed" in obj ||
      "storageError" in obj ||
      "callbackError" in obj ||
      "invalidHandle" in obj
    ) {
      return obj as GitJournalError;
    }
  }
  return { wireError: { raw } };
}

export function decodeQueueNotificationWire(raw: unknown): QueueNotification {
  const obj = raw as {
    database: string;
    branch: string;
    localRef: string;
    published: string | null;
    version: string;
  };
  return Object.freeze({
    database: obj.database as BrowserDbName,
    branch: obj.branch as Branch,
    localRef: obj.localRef,
    published: obj.published,
    version: BigInt(obj.version),
  });
}

export function encodeGitHubConfigWire(config: GitHubConfig): {
  owner: string;
  repo: string;
  token: string;
  apiBase?: string;
  userAgent?: string;
} {
  return {
    owner: config.owner as string,
    repo: config.repo as string,
    token: config.token._secret(),
    ...(config.apiBase !== undefined
      ? { apiBase: config.apiBase as string }
      : {}),
    ...(config.userAgent !== undefined ? { userAgent: config.userAgent } : {}),
  };
}

export function decodePrefixWire(raw: unknown): Prefix {
  const obj = raw as { version: string | null; digest: string };
  const version =
    obj.version === null ? null : (BigInt(obj.version) as StreamVersion);
  return Object.freeze({ version, digest: obj.digest });
}

export function encodePrefixWire(prefix: Prefix): {
  version: string | null;
  digest: string;
} {
  return {
    version: prefix.version === null ? null : prefix.version.toString(),
    digest: prefix.digest,
  };
}

export function encodeBatchWire(
  batch: Batch,
  blobs: Uint8Array[],
): {
  id: string;
  stream: string;
  base: { version: string | null; digest: string };
  events: { id: string; blobIndex: number }[];
} {
  const events = batch.events.map((ev) => {
    const blobIndex = blobs.length;
    blobs.push(ev.toBytes());
    return { id: ev.id as string, blobIndex };
  });
  return {
    id: batch.id as string,
    stream: batch.stream as string,
    base: encodePrefixWire(batch.base),
    events,
  };
}

export function decodeBatchWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Batch {
  const obj = raw as {
    id: string;
    stream: string;
    base: unknown;
    events: { id: string; blobIndex: number }[];
  };
  const events = Object.freeze(
    obj.events.map((ev) => {
      const payload = blobs[ev.blobIndex];
      if (!payload) {
        throw new Error(`Missing blob at index ${ev.blobIndex}`);
      }
      return JournalEvent.create({ id: ev.id as EventId, payload });
    }),
  );
  return Object.freeze({
    id: obj.id as BatchId,
    stream: obj.stream as StreamId,
    base: decodePrefixWire(obj.base),
    events,
  });
}

export function decodeEntryWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): JournalEntry {
  const obj = raw as { batch: unknown; tail: unknown };
  return Object.freeze({
    batch: decodeBatchWire(obj.batch, blobs),
    tail: decodePrefixWire(obj.tail),
  });
}

export function decodeReceiptWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Receipt {
  const obj = raw as Record<string, unknown>;
  if ("queued" in obj) {
    return Object.freeze({ queued: decodeBatchWire(obj["queued"], blobs) });
  }
  return Object.freeze({ published: decodeEntryWire(obj["published"], blobs) });
}

export function decodeConflictWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Conflict {
  const obj = raw as { proposal: unknown; observed: unknown; reason: Block };
  const reason = obj.reason as Record<string, unknown>;
  for (const val of Object.values(reason)) {
    if (val !== null && typeof val === "object") {
      Object.freeze(val);
    }
  }
  return Object.freeze({
    proposal: decodeBatchWire(obj.proposal, blobs),
    observed: decodePrefixWire(obj.observed),
    reason: Object.freeze(obj.reason),
  });
}

export function decodeOutcomeWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Outcome {
  const obj = raw as Record<string, unknown>;
  if ("confirmed" in obj) {
    return Object.freeze({ confirmed: UNIT_OBJ });
  }
  if ("deferred" in obj) {
    return Object.freeze({ deferred: UNIT_OBJ });
  }
  const inner = obj["conflicted"] as { conflicts: unknown[] };
  return Object.freeze({
    conflicted: Object.freeze({
      conflicts: Object.freeze(
        inner.conflicts.map((c) => decodeConflictWire(c, blobs)),
      ),
    }),
  });
}

export function decodeRevisionWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Revision {
  const obj = raw as {
    commitId: string | null;
    streams: { stream: string; tail: unknown }[];
    entries: unknown[];
    cursor: string;
  };
  return Object.freeze({
    commitId: obj.commitId,
    streams: Object.freeze(
      obj.streams.map((s) =>
        Object.freeze({
          stream: s.stream as StreamId,
          tail: decodePrefixWire(s.tail),
        }),
      ),
    ),
    entries: Object.freeze(
      obj.entries.map((e) => decodeEntryWire(e, blobs)),
    ),
    cursor: obj.cursor as Cursor,
  });
}

export function wrapReplayCallback(
  replay: ReplayCallback | undefined,
): ((batchReply: BridgeReply, seenReply: BridgeReply) => string) | undefined {
  if (!replay) return undefined;
  return (batchReply: BridgeReply, seenReply: BridgeReply): string => {
    const batchEnv = parseEnvelope(batchReply);
    const seenEnv = parseEnvelope(seenReply);
    if (!Result.isOk(batchEnv) || !Result.isOk(seenEnv)) {
      throw new Error("invalid replay callback payload");
    }
    const batch = decodeBatchWire(batchEnv.ok, batchReply.blobs);
    const seenArr = (seenEnv.ok as unknown[]).map((e) =>
      decodeEntryWire(e, seenReply.blobs),
    );
    const decision = replay(batch, Object.freeze(seenArr));
    if (
      decision !== null &&
      (typeof decision === "object" || typeof decision === "function") &&
      typeof (decision as unknown as { then?: unknown }).then === "function"
    ) {
      return decision as unknown as string;
    }
    return JSON.stringify(decision);
  };
}
