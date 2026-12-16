import { Result, type StreamId } from "@moonrockz/eventing";
import type { OpaqueHandle } from "@moonrockz/eventing/bridge";
import { gitBridge } from "./bridge/index.js";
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
  type QueueDir as QueueDirType,
  type Receipt,
  type ReplayCallback,
  ReplayDecision,
  type Revision,
  type ScanResult,
  type StreamTail,
  type SyncResult,
  wrapReplayCallback,
} from "./shared.js";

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
export type QueueDir = QueueDirType;
export { JournalEvent, ReplayDecision };

export const Branch = {
  parse(value: string): Result<BranchType, GitJournalError> {
    const reply = gitBridge.parseBranch(JSON.stringify({ value }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BranchType);
  },
} as const;

export const Attempts = {
  parse(count: number): Result<AttemptsType, GitJournalError> {
    if (!Number.isInteger(count)) {
      return Result.err({ invalidAttempts: { count } });
    }
    const reply = gitBridge.parseAttempts(JSON.stringify({ count }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as AttemptsType);
  },
  default(): AttemptsType {
    return 3 as AttemptsType;
  },
} as const;

export const BatchId = {
  parse(value: string): Result<BatchIdType, GitJournalError> {
    const reply = gitBridge.parseBatchId(JSON.stringify({ value }));
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BatchIdType);
  },
} as const;

export const GitHubOwner = {
  parse(value: string): Result<GitHubOwnerType, GitJournalError> {
    const env = parseEnvelope(
      gitBridge.parseGitHubOwner(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubOwnerType);
  },
} as const;

export const GitHubRepo = {
  parse(value: string): Result<GitHubRepoType, GitJournalError> {
    const env = parseEnvelope(
      gitBridge.parseGitHubRepo(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubRepoType);
  },
} as const;

export type GitHubToken = GitHubTokenClass;

export const GitHubToken = {
  parse(value: string): Result<GitHubTokenClass, GitJournalError> {
    const env = parseEnvelope(
      gitBridge.parseGitHubToken(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(new GitHubTokenClass(value));
  },
} as const;

export const GitHubApiBase = {
  parse(value: string): Result<GitHubApiBaseType, GitJournalError> {
    const env = parseEnvelope(
      gitBridge.parseGitHubApiBase(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubApiBaseType);
  },
  default(): GitHubApiBaseType {
    return "https://api.github.com" as GitHubApiBaseType;
  },
} as const;

export const QueueDir = {
  parse(value: string): Result<QueueDirType, GitJournalError> {
    const env = parseEnvelope(
      gitBridge.parseQueueDir(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as QueueDirType);
  },
} as const;

export const Prefix = {
  empty(): PrefixType {
    const reply = gitBridge.prefixEmpty();
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) {
      throw new Error("Failed to load empty Prefix");
    }
    return decodePrefixWire(env.ok);
  },
} as const;

export const Cursor = {
  start(): CursorType {
    const reply = gitBridge.cursorStart();
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) {
      throw new Error("Failed to load start Cursor");
    }
    return env.ok as CursorType;
  },
  decode(encoded: string): Result<CursorType, GitJournalError> {
    const reply = gitBridge.parseCursor(JSON.stringify({ encoded }));
    const env = parseEnvelope(reply);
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
    readonly branch: BranchType;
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

  static github(params: {
    readonly branch: BranchType;
    readonly github: GitHubConfig;
    readonly queueDir?: QueueDirType;
  }): Result<GitJournal, GitJournalError> {
    const reply = gitBridge.journalGitHub(
      JSON.stringify({
        branch: params.branch,
        github: encodeGitHubConfigWire(params.github),
        ...(params.queueDir !== undefined
          ? { queueDir: params.queueDir }
          : {}),
      }),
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
    readonly branch: BranchType;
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

  async append(batch: BatchType): Promise<Result<Receipt, GitJournalError>> {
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

  async pending(): Promise<Result<readonly BatchType[], GitJournalError>> {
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
    readonly after?: CursorType;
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
        cursor: body.cursor as CursorType,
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
    readonly attempts?: AttemptsType;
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
