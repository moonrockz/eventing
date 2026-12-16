import { Result, type StreamId } from "@moonrockz/eventing";
import type { OpaqueHandle } from "@moonrockz/eventing/bridge";
import {
  type Attempts as AttemptsType,
  type Batch as BatchType,
  type BatchId as BatchIdType,
  type Block,
  type Branch as BranchType,
  type Conflict,
  type Cursor as CursorType,
  decodeBatchWire,
  decodeConflictWire,
  decodeEntryWire,
  decodeOutcomeWire,
  decodePrefixWire,
  decodeReceiptWire,
  decodeRevisionWire,
  encodeBatchWire,
  encodeGitHubConfigWire,
  type GitHubApiBase as GitHubApiBaseType,
  type GitHubConfig,
  type GitHubOwner as GitHubOwnerType,
  type GitHubRepo as GitHubRepoType,
  GitHubToken as GitHubTokenClass,
  type GitJournalError,
  type JournalEntry,
  JournalEvent,
  type Outcome,
  parseEnvelope,
  type Prefix as PrefixType,
  type Push,
  type Receipt,
  type ReplayCallback,
  ReplayDecision,
  type Revision,
  type ScanResult,
  type StreamTail,
  type SyncResult,
  wrapReplayCallback,
} from "../shared.js";
import { gitHubBridge } from "./bridge/index.js";

export type {
  Block,
  Conflict,
  GitHubConfig,
  GitJournalError,
  JournalEntry,
  Outcome,
  Push,
  Receipt,
  ReplayCallback,
  Revision,
  ScanResult,
  StreamTail,
  SyncResult,
};
export type Attempts = AttemptsType;
export type Batch = BatchType;
export type BatchId = BatchIdType;
export type Branch = BranchType;
export type Cursor = CursorType;
export type GitHubApiBase = GitHubApiBaseType;
export type GitHubOwner = GitHubOwnerType;
export type GitHubRepo = GitHubRepoType;
export type Prefix = PrefixType;
export { JournalEvent, ReplayDecision };

export const GitHubOwner = {
  parse(value: string): Result<GitHubOwnerType, GitJournalError> {
    const env = parseEnvelope(gitHubBridge.parseOwner(JSON.stringify({ value })));
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubOwnerType);
  },
} as const;

export const GitHubRepo = {
  parse(value: string): Result<GitHubRepoType, GitJournalError> {
    const env = parseEnvelope(gitHubBridge.parseRepo(JSON.stringify({ value })));
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubRepoType);
  },
} as const;

export type GitHubToken = GitHubTokenClass;

export const GitHubToken = {
  parse(value: string): Result<GitHubTokenClass, GitJournalError> {
    const env = parseEnvelope(gitHubBridge.parseToken(JSON.stringify({ value })));
    if (!Result.isOk(env)) return env;
    return Result.ok(new GitHubTokenClass(value));
  },
} as const;

export const GitHubApiBase = {
  parse(value: string): Result<GitHubApiBaseType, GitJournalError> {
    const env = parseEnvelope(
      gitHubBridge.parseApiBase(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubApiBaseType);
  },
  default(): GitHubApiBaseType {
    return "https://api.github.com" as GitHubApiBaseType;
  },
} as const;

export const Branch = {
  parse(value: string): Result<BranchType, GitJournalError> {
    const env = parseEnvelope(
      gitHubBridge.parseBranch(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BranchType);
  },
} as const;

export const Attempts = {
  parse(count: number): Result<AttemptsType, GitJournalError> {
    if (!Number.isInteger(count)) {
      return Result.err({ invalidAttempts: { count } });
    }
    const env = parseEnvelope(
      gitHubBridge.parseAttempts(JSON.stringify({ count })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as AttemptsType);
  },
  default(): AttemptsType {
    return 3 as AttemptsType;
  },
} as const;

export const BatchId = {
  parse(value: string): Result<BatchIdType, GitJournalError> {
    const env = parseEnvelope(
      gitHubBridge.parseBatchId(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BatchIdType);
  },
} as const;

export const Prefix = {
  empty(): PrefixType {
    const env = parseEnvelope(gitHubBridge.prefixEmpty());
    if (!Result.isOk(env)) {
      throw new Error("Failed to load empty Prefix");
    }
    return decodePrefixWire(env.ok);
  },
} as const;

export const Cursor = {
  start(): CursorType {
    const env = parseEnvelope(gitHubBridge.cursorStart());
    if (!Result.isOk(env)) {
      throw new Error("Failed to load start Cursor");
    }
    return env.ok as CursorType;
  },
  decode(encoded: string): Result<CursorType, GitJournalError> {
    const env = parseEnvelope(
      gitHubBridge.parseCursor(JSON.stringify({ encoded })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as CursorType);
  },
} as const;

export const Batch = {
  create(params: {
    readonly id: BatchIdType;
    readonly stream: StreamId;
    readonly base: PrefixType;
    readonly events: readonly JournalEvent[];
  }): Result<BatchType, GitJournalError> {
    const blobs: Uint8Array[] = [];
    const wire = encodeBatchWire(params, blobs);
    const reply = gitHubBridge.parseBatch(JSON.stringify(wire), blobs);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeBatchWire(env.ok, reply.blobs));
  },
} as const;

export class GitHubPublication {
  readonly #handle: OpaqueHandle;
  readonly additions: readonly BatchType[];
  readonly conflicts: readonly Conflict[];

  /** @internal */
  constructor(
    handle: OpaqueHandle,
    additions: readonly BatchType[],
    conflicts: readonly Conflict[],
  ) {
    this.#handle = handle;
    this.additions = additions;
    this.conflicts = conflicts;
    Object.freeze(this);
  }

  async push(): Promise<Result<Push, GitJournalError>> {
    const reply = await gitHubBridge.publicationPush(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Push);
  }
}

export class GitHubJournal {
  readonly #handle: OpaqueHandle;

  private constructor(handle: OpaqueHandle) {
    this.#handle = handle;
    Object.freeze(this);
  }

  static open(params: {
    readonly branch: BranchType;
    readonly github: GitHubConfig;
  }): Result<GitHubJournal, GitJournalError> {
    const reply = gitHubBridge.journalOpen(
      JSON.stringify({
        branch: params.branch,
        github: encodeGitHubConfigWire(params.github),
      }),
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing github_journal handle" },
      });
    }
    return Result.ok(new GitHubJournal(reply.handle));
  }

  async append(batch: BatchType): Promise<Result<Receipt, GitJournalError>> {
    const blobs: Uint8Array[] = [];
    const wire = encodeBatchWire(batch, blobs);
    const reply = await gitHubBridge.journalAppend(
      this.#handle,
      JSON.stringify(wire),
      blobs,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeReceiptWire(env.ok, reply.blobs));
  }

  async published(): Promise<Result<Revision, GitJournalError>> {
    const reply = await gitHubBridge.journalPublished(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeRevisionWire(env.ok, reply.blobs));
  }

  async pending(): Promise<Result<readonly BatchType[], GitJournalError>> {
    const reply = await gitHubBridge.journalPending(this.#handle);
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
    const reply = await gitHubBridge.journalPreview(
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
    readonly after?: CursorType;
  }): Promise<Result<ScanResult, GitJournalError>> {
    const reply = await gitHubBridge.journalScan(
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
        cursor: body.cursor as CursorType,
      }),
    );
  }

  async prepare(options?: {
    readonly replay?: ReplayCallback;
  }): Promise<Result<GitHubPublication, GitJournalError>> {
    const wrapped = wrapReplayCallback(options?.replay);
    const reply = await gitHubBridge.journalPrepare(
      this.#handle,
      wrapped,
      wrapped !== undefined,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing github_publication handle" },
      });
    }
    const body = env.ok as { additions: unknown[]; conflicts: unknown[] };
    return Result.ok(
      new GitHubPublication(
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
    readonly attempts?: AttemptsType;
    readonly replay?: ReplayCallback;
  }): Promise<Result<SyncResult, GitJournalError>> {
    const wrapped = wrapReplayCallback(options?.replay);
    const reply = await gitHubBridge.journalSync(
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
