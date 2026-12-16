import { Result, type StreamId } from "@moonrockz/eventing";
import type { OpaqueHandle } from "@moonrockz/eventing/bridge";
import {
  type Attempts as AttemptsType,
  type Batch as BatchType,
  type BatchId as BatchIdType,
  type Block,
  type Branch as BranchType,
  type BrowserChannelName as BrowserChannelNameType,
  type BrowserDbName as BrowserDbNameType,
  type Conflict,
  type Cursor as CursorType,
  decodeBatchWire,
  decodeConflictWire,
  decodeEntryWire,
  decodeOutcomeWire,
  decodePrefixWire,
  decodeQueueNotificationWire,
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
  type QueueNotification,
  type Receipt,
  type ReplayCallback,
  ReplayDecision,
  type Revision,
  type ScanResult,
  type StreamTail,
  type SyncResult,
  wrapReplayCallback,
} from "../shared.js";
import { gitBrowserBridge } from "./bridge/index.js";
import type { RawBrowserIdbEnvInput } from "./bridge/raw.js";

export type {
  Block,
  Conflict,
  GitHubConfig,
  GitJournalError,
  JournalEntry,
  Outcome,
  Push,
  QueueNotification,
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
export type BrowserDbName = BrowserDbNameType;
export type BrowserChannelName = BrowserChannelNameType;
export type Cursor = CursorType;
export type GitHubApiBase = GitHubApiBaseType;
export type GitHubOwner = GitHubOwnerType;
export type GitHubRepo = GitHubRepoType;
export type Prefix = PrefixType;
export { JournalEvent, ReplayDecision };

export interface BrowserJournalConfig {
  readonly database: BrowserDbNameType;
  readonly github: GitHubConfig;
  readonly broadcastChannel?: BrowserChannelNameType;
}

export const BrowserDbName = {
  parse(value: string): Result<BrowserDbNameType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseDbName(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BrowserDbNameType);
  },
} as const;

export const BrowserChannelName = {
  parse(value: string): Result<BrowserChannelNameType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseChannelName(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BrowserChannelNameType);
  },
} as const;

export class BrowserIdbEnv {
  readonly #handle: OpaqueHandle;

  private constructor(handle: OpaqueHandle) {
    this.#handle = handle;
    Object.freeze(this);
  }

  /** @internal */
  _handle(): OpaqueHandle {
    return this.#handle;
  }

  static global(): BrowserIdbEnv {
    const reply = gitBrowserBridge.envGlobal();
    if (!reply.handle) {
      throw new Error("Failed to construct global BrowserIdbEnv");
    }
    return new BrowserIdbEnv(reply.handle);
  }

  static unavailable(): BrowserIdbEnv {
    const reply = gitBrowserBridge.envUnavailable();
    if (!reply.handle) {
      throw new Error("Failed to construct unavailable BrowserIdbEnv");
    }
    return new BrowserIdbEnv(reply.handle);
  }

  static custom(raw: RawBrowserIdbEnvInput): BrowserIdbEnv {
    const reply = gitBrowserBridge.envCustom(raw);
    if (!reply.handle) {
      throw new Error("Failed to construct custom BrowserIdbEnv");
    }
    return new BrowserIdbEnv(reply.handle);
  }
}

export const GitHubOwner = {
  parse(value: string): Result<GitHubOwnerType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseOwner(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubOwnerType);
  },
} as const;

export const GitHubRepo = {
  parse(value: string): Result<GitHubRepoType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseRepo(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as GitHubRepoType);
  },
} as const;

export type GitHubToken = GitHubTokenClass;

export const GitHubToken = {
  parse(value: string): Result<GitHubTokenClass, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseToken(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(new GitHubTokenClass(value));
  },
} as const;

export const GitHubApiBase = {
  parse(value: string): Result<GitHubApiBaseType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseApiBase(JSON.stringify({ value })),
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
      gitBrowserBridge.parseBranch(JSON.stringify({ value })),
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
      gitBrowserBridge.parseAttempts(JSON.stringify({ count })),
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
      gitBrowserBridge.parseBatchId(JSON.stringify({ value })),
    );
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as BatchIdType);
  },
} as const;

export const Prefix = {
  empty(): PrefixType {
    const env = parseEnvelope(gitBrowserBridge.prefixEmpty());
    if (!Result.isOk(env)) {
      throw new Error("Failed to load empty Prefix");
    }
    return decodePrefixWire(env.ok);
  },
} as const;

export const Cursor = {
  start(): CursorType {
    const env = parseEnvelope(gitBrowserBridge.cursorStart());
    if (!Result.isOk(env)) {
      throw new Error("Failed to load start Cursor");
    }
    return env.ok as CursorType;
  },
  decode(encoded: string): Result<CursorType, GitJournalError> {
    const env = parseEnvelope(
      gitBrowserBridge.parseCursor(JSON.stringify({ encoded })),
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
    const reply = gitBrowserBridge.parseBatch(JSON.stringify(wire), blobs);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeBatchWire(env.ok, reply.blobs));
  },
} as const;

export class BrowserPublication {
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
    const reply = await gitBrowserBridge.publicationPush(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(env.ok as Push);
  }
}

export class BrowserGitJournal {
  readonly #handle: OpaqueHandle;

  private constructor(handle: OpaqueHandle) {
    this.#handle = handle;
    Object.freeze(this);
  }

  static async open(params: {
    readonly branch: BranchType;
    readonly database: BrowserDbNameType;
    readonly github: GitHubConfig;
    readonly broadcastChannel?: BrowserChannelNameType;
    readonly env?: BrowserIdbEnv;
  }): Promise<Result<BrowserGitJournal, GitJournalError>> {
    const payload: Record<string, unknown> = {
      branch: params.branch,
      database: params.database,
      github: encodeGitHubConfigWire(params.github),
    };
    if (params.broadcastChannel !== undefined) {
      payload["broadcastChannel"] = params.broadcastChannel;
    }
    const reply = await gitBrowserBridge.journalOpen(
      JSON.stringify(payload),
      params.env?._handle(),
      params.env !== undefined,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing browser_git_journal handle" },
      });
    }
    return Result.ok(new BrowserGitJournal(reply.handle));
  }

  async append(batch: BatchType): Promise<Result<Receipt, GitJournalError>> {
    const blobs: Uint8Array[] = [];
    const wire = encodeBatchWire(batch, blobs);
    const reply = await gitBrowserBridge.journalAppend(
      this.#handle,
      JSON.stringify(wire),
      blobs,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeReceiptWire(env.ok, reply.blobs));
  }

  async published(): Promise<Result<Revision, GitJournalError>> {
    const reply = await gitBrowserBridge.journalPublished(this.#handle);
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    return Result.ok(decodeRevisionWire(env.ok, reply.blobs));
  }

  async pending(): Promise<Result<readonly BatchType[], GitJournalError>> {
    const reply = await gitBrowserBridge.journalPending(this.#handle);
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
    const reply = await gitBrowserBridge.journalPreview(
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
    const reply = await gitBrowserBridge.journalScan(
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
  }): Promise<Result<BrowserPublication, GitJournalError>> {
    const wrapped = wrapReplayCallback(options?.replay);
    const reply = await gitBrowserBridge.journalPrepare(
      this.#handle,
      wrapped,
      wrapped !== undefined,
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing browser_git_publication handle" },
      });
    }
    const body = env.ok as { additions: unknown[]; conflicts: unknown[] };
    return Result.ok(
      new BrowserPublication(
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
    const reply = await gitBrowserBridge.journalSync(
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

  subscribe(
    onChange: (notification: QueueNotification) => void,
  ): Result<() => void, GitJournalError> {
    const reply = gitBrowserBridge.journalSubscribe(
      this.#handle,
      (notifReply) => {
        const env = parseEnvelope(notifReply);
        if (Result.isOk(env)) {
          onChange(decodeQueueNotificationWire(env.ok));
        }
      },
    );
    const env = parseEnvelope(reply);
    if (!Result.isOk(env)) return env;
    if (!reply.handle) {
      return Result.err({
        invalidHandle: { reason: "missing browser_git_unsub handle" },
      });
    }
    const unsubHandle = reply.handle;
    return Result.ok(() => {
      gitBrowserBridge.unsubscribe(unsubHandle);
    });
  }

  close(): void {
    gitBrowserBridge.journalClose(this.#handle);
  }

  isClosed(): boolean {
    const env = parseEnvelope(gitBrowserBridge.journalIsClosed(this.#handle));
    return Result.isOk(env) ? Boolean(env.ok) : true;
  }
}
