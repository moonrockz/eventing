import {
  type EventId,
  Result,
  type StreamId,
  type StreamVersion,
} from "@moonrockz/eventing";
import type { BridgeReply, OpaqueHandle } from "@moonrockz/eventing/bridge";
import { gitBridge } from "./bridge/index.js";

const UNIT_OBJ: Record<string, never> = Object.freeze({});

declare const branchBrand: unique symbol;
declare const attemptsBrand: unique symbol;
declare const batchIdBrand: unique symbol;
declare const cursorBrand: unique symbol;

export type Branch = string & { readonly [branchBrand]: "Branch" };
export type Attempts = number & { readonly [attemptsBrand]: "Attempts" };
export type BatchId = string & { readonly [batchIdBrand]: "BatchId" };
export type Cursor = string & { readonly [cursorBrand]: "Cursor" };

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
  | { readonly callbackError: { readonly reason: string } }
  | { readonly invalidHandle: { readonly reason: string } }
  | { readonly wireError: { readonly raw: unknown } };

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

function parseEnvelope(reply: BridgeReply): Result<unknown, GitJournalError> {
  const parsed = JSON.parse(reply.json) as WireEnvelope;
  if ("ok" in parsed) {
    return Result.ok(parsed.ok);
  }
  return Result.err(decodeWireError(parsed.err));
}

function decodeWireError(raw: unknown): GitJournalError {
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
      "callbackError" in obj ||
      "invalidHandle" in obj
    ) {
      return obj as GitJournalError;
    }
  }
  return { wireError: { raw } };
}

function decodePrefixWire(raw: unknown): Prefix {
  const obj = raw as { version: string | null; digest: string };
  const version =
    obj.version === null ? null : (BigInt(obj.version) as StreamVersion);
  return Object.freeze({ version, digest: obj.digest });
}

function encodePrefixWire(prefix: Prefix): {
  version: string | null;
  digest: string;
} {
  return {
    version: prefix.version === null ? null : prefix.version.toString(),
    digest: prefix.digest,
  };
}

function encodeBatchWire(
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

function decodeBatchWire(raw: unknown, blobs: readonly Uint8Array[]): Batch {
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

function decodeEntryWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): JournalEntry {
  const obj = raw as { batch: unknown; tail: unknown };
  return Object.freeze({
    batch: decodeBatchWire(obj.batch, blobs),
    tail: decodePrefixWire(obj.tail),
  });
}

function decodeReceiptWire(
  raw: unknown,
  blobs: readonly Uint8Array[],
): Receipt {
  const obj = raw as Record<string, unknown>;
  if ("queued" in obj) {
    return Object.freeze({ queued: decodeBatchWire(obj["queued"], blobs) });
  }
  return Object.freeze({ published: decodeEntryWire(obj["published"], blobs) });
}

function decodeConflictWire(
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

function decodeOutcomeWire(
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

function decodeRevisionWire(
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

function wrapReplayCallback(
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

export const Branch = {
  parse(value: string): Result<Branch, GitJournalError> {
    const reply = gitBridge.parseBranch(JSON.stringify({ value }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Branch);
  },
} as const;

export const Attempts = {
  parse(count: number): Result<Attempts, GitJournalError> {
    if (!Number.isInteger(count)) {
      return Result.err({ invalidAttempts: { count } });
    }
    const reply = gitBridge.parseAttempts(JSON.stringify({ count }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Attempts);
  },
  default(): Attempts {
    return 3 as Attempts;
  },
} as const;

export const BatchId = {
  parse(value: string): Result<BatchId, GitJournalError> {
    const reply = gitBridge.parseBatchId(JSON.stringify({ value }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BatchId);
  },
} as const;

export const Prefix = {
  empty(): Prefix {
    const reply = gitBridge.prefixEmpty();
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) {
      throw new Error("Failed to load empty Prefix");
    }
    return decodePrefixWire(env.ok);
  },
} as const;

export const Cursor = {
  start(): Cursor {
    const reply = gitBridge.cursorStart();
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) {
      throw new Error("Failed to load start Cursor");
    }
    return env.ok as Cursor;
  },
  decode(encoded: string): Result<Cursor, GitJournalError> {
    const reply = gitBridge.parseCursor(JSON.stringify({ encoded }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Cursor);
  },
} as const;

export const Batch = {
  create(params: {
    readonly id: BatchId;
    readonly stream: StreamId;
    readonly base: Prefix;
    readonly events: readonly JournalEvent[];
  }): Result<Batch, GitJournalError> {
    const blobs: Uint8Array[] = [];
    const wire = encodeBatchWire(params, blobs);
    const reply = gitBridge.parseBatch(JSON.stringify(wire), blobs);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeBatchWire(env.ok, reply.blobs));
  },
} as const;

export class InMemoryGitRemote {
  readonly #handle: OpaqueHandle;

  private constructor(handle: OpaqueHandle) {
    this.#handle = handle;
    Object.freeze(this);
  }

  static create(): InMemoryGitRemote {
    const reply = gitBridge.remoteInMemory();
    if (!reply.handle) {
      throw new Error("Failed to allocate InMemoryGitRemote handle");
    }
    return new InMemoryGitRemote(reply.handle);
  }

  /** @internal */
  _handle(): OpaqueHandle {
    return this.#handle;
  }
}

export class GitPublication {
  readonly #handle: OpaqueHandle;
  readonly additions: readonly Batch[];
  readonly conflicts: readonly Conflict[];

  /** @internal */
  constructor(
    handle: OpaqueHandle,
    additions: readonly Batch[],
    conflicts: readonly Conflict[],
  ) {
    this.#handle = handle;
    this.additions = additions;
    this.conflicts = conflicts;
    Object.freeze(this);
  }

  async push(): Promise<Result<Push, GitJournalError>> {
    const reply = await gitBridge.publicationPush(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Push);
  }
}

export class GitJournal {
  readonly #handle: OpaqueHandle;

  private constructor(handle: OpaqueHandle) {
    this.#handle = handle;
    Object.freeze(this);
  }

  static open(params: {
    readonly directory: string;
    readonly branch: Branch;
  }): Result<GitJournal, GitJournalError> {
    const reply = gitBridge.journalOpen(
      JSON.stringify({ directory: params.directory, branch: params.branch }),
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing git_journal handle" },
      });
    }
    return Result.ok(new GitJournal(reply.handle));
  }

  static inMemory(params: {
    readonly remote: InMemoryGitRemote;
    readonly branch: Branch;
  }): Result<GitJournal, GitJournalError> {
    const reply = gitBridge.journalInMemory(
      params.remote._handle(),
      JSON.stringify({ branch: params.branch }),
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing git_journal handle" },
      });
    }
    return Result.ok(new GitJournal(reply.handle));
  }

  async append(batch: Batch): Promise<Result<Receipt, GitJournalError>> {
    const blobs: Uint8Array[] = [];
    const wire = encodeBatchWire(batch, blobs);
    const reply = await gitBridge.journalAppend(
      this.#handle,
      JSON.stringify(wire),
      blobs,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeReceiptWire(env.ok, reply.blobs));
  }

  async published(): Promise<Result<Revision, GitJournalError>> {
    const reply = await gitBridge.journalPublished(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeRevisionWire(env.ok, reply.blobs));
  }

  async pending(): Promise<Result<readonly Batch[], GitJournalError>> {
    const reply = await gitBridge.journalPending(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    const arr = (env.ok as unknown[]).map((b) =>
      decodeBatchWire(b, reply.blobs),
    );
    return Result.ok(Object.freeze(arr));
  }

  async preview(
    stream: StreamId,
  ): Promise<Result<readonly JournalEntry[], GitJournalError>> {
    const reply = await gitBridge.journalPreview(
      this.#handle,
      JSON.stringify({ stream }),
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    const arr = (env.ok as unknown[]).map((e) =>
      decodeEntryWire(e, reply.blobs),
    );
    return Result.ok(Object.freeze(arr));
  }

  async scan(options?: {
    readonly after?: Cursor;
  }): Promise<Result<ScanResult, GitJournalError>> {
    const reply = await gitBridge.journalScan(
      this.#handle,
      JSON.stringify({ after: options?.after ?? null }),
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    const body = env.ok as { entries: unknown[]; cursor: string };
    return Result.ok(
      Object.freeze({
        entries: Object.freeze(
          body.entries.map((e) => decodeEntryWire(e, reply.blobs)),
        ),
        cursor: body.cursor as Cursor,
      }),
    );
  }

  async prepare(options?: {
    readonly replay?: ReplayCallback;
  }): Promise<Result<GitPublication, GitJournalError>> {
    const wrapped = wrapReplayCallback(options?.replay);
    const reply = await gitBridge.journalPrepare(
      this.#handle,
      wrapped,
      wrapped !== undefined,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing git_publication handle" },
      });
    }
    const body = env.ok as { additions: unknown[]; conflicts: unknown[] };
    return Result.ok(
      new GitPublication(
        reply.handle,
        Object.freeze(
          body.additions.map((b) => decodeBatchWire(b, reply.blobs)),
        ),
        Object.freeze(
          body.conflicts.map((c) => decodeConflictWire(c, reply.blobs)),
        ),
      ),
    );
  }

  async sync(options?: {
    readonly attempts?: Attempts;
    readonly replay?: ReplayCallback;
  }): Promise<Result<SyncResult, GitJournalError>> {
    const wrapped = wrapReplayCallback(options?.replay);
    const reply = await gitBridge.journalSync(
      this.#handle,
      JSON.stringify({ attempts: options?.attempts ?? null }),
      wrapped,
      wrapped !== undefined,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    const body = env.ok as {
      revision: unknown;
      pending: unknown[];
      outcome: unknown;
    };
    return Result.ok(
      Object.freeze({
        revision: decodeRevisionWire(body.revision, reply.blobs),
        pending: Object.freeze(
          body.pending.map((b) => decodeBatchWire(b, reply.blobs)),
        ),
        outcome: decodeOutcomeWire(body.outcome, reply.blobs),
      }),
    );
  }
}
