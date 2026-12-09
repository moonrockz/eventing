import {
  type AppendResult,
  type Clock,
  type CodecError,
  EventMetadata,
  type EventStoreError,
  ExpectedVersion,
  type IdGenerator,
  type Payload,
  ProposedEvent,
  type ReadAllOptions,
  ReadDirection,
  type ReadStreamOptions,
  sampleClockSafely,
  Snapshot,
  SnapshotPolicy,
  StoredEvent,
} from "./models.js";
import {
  type BatchSize,
  type EventId,
  type EventType,
  type GlobalPosition,
  type ProjectionName,
  RetryPolicy,
  SchemaVersion,
  type StreamId,
  type StreamType,
  StreamVersion,
  type Timestamp,
} from "./primitives.js";
import { Either, Result } from "./result.js";

export interface EventStore {
  append(
    streamId: StreamId,
    expectedVersion: ExpectedVersion,
    events: readonly ProposedEvent[],
    options?: { readonly streamType?: StreamType },
  ): Promise<Result<AppendResult, EventStoreError>>;

  readStream(
    streamId: StreamId,
    options?: ReadStreamOptions,
  ): Promise<Result<readonly StoredEvent<Payload>[], EventStoreError>>;

  readAll(
    options?: ReadAllOptions,
  ): Promise<Result<readonly StoredEvent<Payload>[], EventStoreError>>;

  streamVersion(
    streamId: StreamId,
  ): Promise<Result<StreamVersion | undefined, EventStoreError>>;
}

export interface CheckpointStore {
  load(
    projectionName: ProjectionName,
  ): Promise<Result<GlobalPosition | undefined, EventStoreError>>;

  save(
    projectionName: ProjectionName,
    position: GlobalPosition,
  ): Promise<Result<void, EventStoreError>>;
}

export interface SnapshotStore {
  load(
    streamId: StreamId,
  ): Promise<Result<Snapshot | undefined, EventStoreError>>;

  save(snapshot: Snapshot): Promise<Result<void, EventStoreError>>;
}

export class Decider<C, S, E, R> {
  readonly #initial: S;
  readonly #decide: (command: C, state: S) => Result<readonly E[], R>;
  readonly #evolve: (state: S, event: E) => S;
  readonly #isTerminal: (state: S) => boolean;

  private constructor(
    initial: S,
    decide: (command: C, state: S) => Result<readonly E[], R>,
    evolve: (state: S, event: E) => S,
    isTerminal: (state: S) => boolean,
  ) {
    this.#initial = initial;
    this.#decide = decide;
    this.#evolve = evolve;
    this.#isTerminal = isTerminal;
  }

  static create<C, S, E, R>(spec: {
    readonly initial: S;
    readonly decide: (command: C, state: S) => Result<readonly E[], R>;
    readonly evolve: (state: S, event: E) => S;
    readonly isTerminal?: (state: S) => boolean;
  }): Decider<C, S, E, R> {
    return new Decider(
      spec.initial,
      spec.decide,
      spec.evolve,
      spec.isTerminal ?? (() => false),
    );
  }

  get initial(): S {
    return this.#initial;
  }

  decide(command: C, state: S): Result<readonly E[], R> {
    return this.#decide(command, state);
  }

  evolve(state: S, event: E): S {
    return this.#evolve(state, event);
  }

  isTerminal(state: S): boolean {
    return this.#isTerminal(state);
  }

  fold(events: readonly E[]): S {
    return this.foldFrom(this.#initial, events);
  }

  foldFrom(initialState: S, events: readonly E[]): S {
    let state = initialState;
    for (const event of events) {
      state = this.#evolve(state, event);
    }
    return state;
  }

  decideFrom(history: readonly E[], command: C): Result<readonly E[], R> {
    return this.#decide(command, this.fold(history));
  }

  mapCommand<C2>(fn: (command: C2) => C): Decider<C2, S, E, R> {
    return new Decider(
      this.#initial,
      (cmd, state) => this.#decide(fn(cmd), state),
      this.#evolve,
      this.#isTerminal,
    );
  }

  mapEvent<E2>(
    toOuter: (event: E) => E2,
    fromOuter: (event: E2) => E | undefined,
  ): Decider<C, S, E2, R> {
    return new Decider(
      this.#initial,
      (cmd, state) =>
        Result.map(this.#decide(cmd, state), (events) =>
          Object.freeze(events.map(toOuter)),
        ),
      (state, outerEvent) => {
        const inner = fromOuter(outerEvent);
        return inner !== undefined ? this.#evolve(state, inner) : state;
      },
      this.#isTerminal,
    );
  }

  mapRejection<R2>(fn: (rejection: R) => R2): Decider<C, S, E, R2> {
    return new Decider(
      this.#initial,
      (cmd, state) => Result.mapErr(this.#decide(cmd, state), fn),
      this.#evolve,
      this.#isTerminal,
    );
  }

  combine<C2, S2, E2, R2>(
    other: Decider<C2, S2, E2, R2>,
  ): Decider<
    Either<C, C2>,
    readonly [S, S2],
    Either<E, E2>,
    Either<R, R2>
  > {
    return new Decider(
      Object.freeze([this.#initial, other.#initial] as const),
      (cmd, [s1, s2]) => {
        if ("left" in cmd) {
          const res = this.#decide(cmd.left, s1);
          return Result.isOk(res)
            ? Result.ok(Object.freeze(res.ok.map((e) => Either.left<E, E2>(e))))
            : Result.err(Either.left<R, R2>(res.err));
        }
        const res = other.#decide(cmd.right, s2);
        return Result.isOk(res)
          ? Result.ok(Object.freeze(res.ok.map((e) => Either.right<E2, E>(e))))
          : Result.err(Either.right<R2, R>(res.err));
      },
      ([s1, s2], ev) =>
        "left" in ev
          ? Object.freeze([this.#evolve(s1, ev.left), s2] as const)
          : Object.freeze([s1, other.#evolve(s2, ev.right)] as const),
      ([s1, s2]) => this.#isTerminal(s1) && other.#isTerminal(s2),
    );
  }
}

export class View<S, E> {
  readonly #initial: S;
  readonly #evolve: (state: S, event: E) => S;

  private constructor(initial: S, evolve: (state: S, event: E) => S) {
    this.#initial = initial;
    this.#evolve = evolve;
  }

  static create<S, E>(spec: {
    readonly initial: S;
    readonly evolve: (state: S, event: E) => S;
  }): View<S, E> {
    return new View(spec.initial, spec.evolve);
  }

  get initial(): S {
    return this.#initial;
  }

  evolve(state: S, event: E): S {
    return this.#evolve(state, event);
  }

  fold(events: readonly E[]): S {
    return this.foldFrom(this.#initial, events);
  }

  foldFrom(initialState: S, events: readonly E[]): S {
    let state = initialState;
    for (const event of events) {
      state = this.#evolve(state, event);
    }
    return state;
  }

  mapEvent<E2>(fn: (event: E2) => E | undefined): View<S, E2> {
    return new View(this.#initial, (state, outer) => {
      const inner = fn(outer);
      return inner !== undefined ? this.#evolve(state, inner) : state;
    });
  }

  combine<S2>(other: View<S2, E>): View<readonly [S, S2], E> {
    return new View(
      Object.freeze([this.#initial, other.#initial] as const),
      ([s1, s2], event) =>
        Object.freeze([
          this.#evolve(s1, event),
          other.#evolve(s2, event),
        ] as const),
    );
  }
}

export class Reactor<E, C> {
  readonly #react: (event: E) => readonly C[];

  private constructor(react: (event: E) => readonly C[]) {
    this.#react = react;
  }

  static create<E, C>(react: (event: E) => readonly C[]): Reactor<E, C> {
    return new Reactor(react);
  }

  static empty<E, C>(): Reactor<E, C> {
    return new Reactor(() => Object.freeze([]));
  }

  react(event: E): readonly C[] {
    return Object.freeze([...this.#react(event)]);
  }

  mapEvent<E2>(fn: (event: E2) => E | undefined): Reactor<E2, C> {
    return new Reactor((outer) => {
      const inner = fn(outer);
      return inner !== undefined ? this.#react(inner) : Object.freeze([]);
    });
  }

  mapCommand<C2>(fn: (command: C) => C2): Reactor<E, C2> {
    return new Reactor((event) => Object.freeze(this.#react(event).map(fn)));
  }

  combine(other: Reactor<E, C>): Reactor<E, C> {
    return new Reactor((event) =>
      Object.freeze([...this.#react(event), ...other.#react(event)]),
    );
  }
}

export interface EncodedEvent {
  readonly eventType: EventType;
  readonly schemaVersion: SchemaVersion;
  readonly payload: Payload;
}

export const EncodedEvent = {
  create(input: {
    readonly eventType: EventType;
    readonly schemaVersion?: SchemaVersion;
    readonly payload: Payload;
  }): EncodedEvent {
    return Object.freeze({
      eventType: input.eventType,
      schemaVersion: input.schemaVersion ?? SchemaVersion.first(),
      payload: input.payload,
    });
  },
  toProposedEvent(
    encoded: EncodedEvent,
    input: {
      readonly eventId: EventId;
      readonly metadata?: EventMetadata;
    },
  ): ProposedEvent {
    return ProposedEvent.create({
      eventId: input.eventId,
      eventType: encoded.eventType,
      schemaVersion: encoded.schemaVersion,
      payload: encoded.payload,
      metadata: input.metadata ?? EventMetadata.empty(),
    });
  },
} as const;

export class Upcaster {
  readonly #apply: (
    eventType: EventType,
    payload: Payload,
  ) => Result<readonly [EventType, Payload], CodecError>;

  private constructor(
    apply: (
      eventType: EventType,
      payload: Payload,
    ) => Result<readonly [EventType, Payload], CodecError>,
  ) {
    this.#apply = apply;
  }

  static create(
    apply: (
      eventType: EventType,
      payload: Payload,
    ) => Result<readonly [EventType, Payload], CodecError>,
  ): Upcaster {
    return new Upcaster(apply);
  }

  static identity(): Upcaster {
    return new Upcaster((eventType, payload) =>
      Result.ok(Object.freeze([eventType, payload] as const)),
    );
  }

  static forEventType(
    targetType: EventType,
    transform: (
      payload: Payload,
    ) => Result<readonly [EventType, Payload], CodecError>,
  ): Upcaster {
    return new Upcaster((eventType, payload) =>
      eventType === targetType
        ? transform(payload)
        : Result.ok(Object.freeze([eventType, payload] as const)),
    );
  }

  static pipeline(upcasters: readonly Upcaster[]): Upcaster {
    let acc = Upcaster.identity();
    for (const step of upcasters) {
      acc = acc.andThen(step);
    }
    return acc;
  }

  apply(
    eventType: EventType,
    payload: Payload,
  ): Result<readonly [EventType, Payload], CodecError> {
    return this.#apply(eventType, payload);
  }

  andThen(next: Upcaster): Upcaster {
    return new Upcaster((eventType, payload) => {
      const first = this.#apply(eventType, payload);
      if (Result.isErr(first)) {
        return first;
      }
      return next.#apply(first.ok[0], first.ok[1]);
    });
  }
}

export class EventCodec<E> {
  readonly #encode: (event: E) => Result<EncodedEvent, CodecError>;
  readonly #decode: (
    eventType: EventType,
    payload: Payload,
  ) => Result<E, CodecError>;

  private constructor(
    encode: (event: E) => Result<EncodedEvent, CodecError>,
    decode: (eventType: EventType, payload: Payload) => Result<E, CodecError>,
  ) {
    this.#encode = encode;
    this.#decode = decode;
  }

  static create<E>(spec: {
    readonly encode: (event: E) => Result<EncodedEvent, CodecError>;
    readonly decode: (
      eventType: EventType,
      payload: Payload,
    ) => Result<E, CodecError>;
  }): EventCodec<E> {
    return new EventCodec(spec.encode, spec.decode);
  }

  encode(event: E): Result<EncodedEvent, CodecError> {
    return this.#encode(event);
  }

  decode(eventType: EventType, payload: Payload): Result<E, CodecError> {
    return this.#decode(eventType, payload);
  }

  decodeEncoded(encoded: EncodedEvent): Result<E, CodecError> {
    return this.#decode(encoded.eventType, encoded.payload);
  }

  decodeStored(
    stored: StoredEvent<Payload>,
  ): Result<StoredEvent<E>, CodecError> {
    return Result.map(
      this.#decode(stored.eventType, stored.data),
      (decoded) => StoredEvent.mapData(stored, () => decoded),
    );
  }

  withUpcaster(upcaster: Upcaster): EventCodec<E> {
    return new EventCodec(this.#encode, (eventType, payload) => {
      const upcasted = upcaster.apply(eventType, payload);
      if (Result.isErr(upcasted)) {
        return upcasted;
      }
      return this.#decode(upcasted.ok[0], upcasted.ok[1]);
    });
  }
}

export class SnapshotCodec<S> {
  readonly #schemaVersion: SchemaVersion;
  readonly #encode: (state: S) => Result<Payload, CodecError>;
  readonly #decode: (payload: Payload) => Result<S, CodecError>;

  private constructor(
    schemaVersion: SchemaVersion,
    encode: (state: S) => Result<Payload, CodecError>,
    decode: (payload: Payload) => Result<S, CodecError>,
  ) {
    this.#schemaVersion = schemaVersion;
    this.#encode = encode;
    this.#decode = decode;
  }

  static create<S>(spec: {
    readonly schemaVersion?: SchemaVersion;
    readonly encode: (state: S) => Result<Payload, CodecError>;
    readonly decode: (payload: Payload) => Result<S, CodecError>;
  }): SnapshotCodec<S> {
    return new SnapshotCodec(
      spec.schemaVersion ?? SchemaVersion.first(),
      spec.encode,
      spec.decode,
    );
  }

  get schemaVersion(): SchemaVersion {
    return this.#schemaVersion;
  }

  encode(state: S): Result<Payload, CodecError> {
    return this.#encode(state);
  }

  decode(payload: Payload): Result<S, CodecError> {
    return this.#decode(payload);
  }

  encodeSnapshot(input: {
    readonly streamId: StreamId;
    readonly streamVersion: StreamVersion;
    readonly state: S;
    readonly recordedAt: Timestamp;
  }): Result<Snapshot, CodecError> {
    return Result.map(this.#encode(input.state), (payload) =>
      Snapshot.create({
        streamId: input.streamId,
        streamVersion: input.streamVersion,
        schemaVersion: this.#schemaVersion,
        payload,
        recordedAt: input.recordedAt,
      }),
    );
  }

  decodeSnapshot(snapshot: Snapshot): Result<S | undefined, CodecError> {
    if (snapshot.schemaVersion !== this.#schemaVersion) {
      return Result.ok(undefined);
    }
    return this.#decode(snapshot.payload);
  }
}

export interface SnapshotSource<S> {
  readonly store: SnapshotStore;
  readonly codec: SnapshotCodec<S>;
}

export interface SnapshotConfig<S> {
  readonly store: SnapshotStore;
  readonly codec: SnapshotCodec<S>;
  readonly clock?: Clock;
  readonly policy: SnapshotPolicy;
}

export const SnapshotConfig = {
  create<S>(spec: {
    readonly store: SnapshotStore;
    readonly codec: SnapshotCodec<S>;
    readonly clock: Clock;
    readonly policy?: SnapshotPolicy;
  }): SnapshotConfig<S> {
    return Object.freeze({
      store: spec.store,
      codec: spec.codec,
      clock: spec.clock,
      policy: spec.policy ?? SnapshotPolicy.never(),
    });
  },
  readOnly<S>(spec: {
    readonly store: SnapshotStore;
    readonly codec: SnapshotCodec<S>;
  }): SnapshotConfig<S> {
    return Object.freeze({
      store: spec.store,
      codec: spec.codec,
      policy: SnapshotPolicy.never(),
    });
  },
  toSource<S>(config: SnapshotConfig<S>): SnapshotSource<S> {
    return Object.freeze({ store: config.store, codec: config.codec });
  },
} as const;

export type CommandOutcome<S, E, R> =
  | {
      readonly accepted: {
        readonly state: S;
        readonly events: readonly StoredEvent<E>[];
      };
    }
  | { readonly noOp: { readonly state: S } }
  | { readonly rejected: { readonly rejection: R } };

export const CommandOutcome = {
  accepted<S, E, R>(
    state: S,
    events: readonly StoredEvent<E>[],
  ): CommandOutcome<S, E, R> {
    return Object.freeze({
      accepted: Object.freeze({ state, events: Object.freeze([...events]) }),
    });
  },
  noOp<S, E, R>(state: S): CommandOutcome<S, E, R> {
    return Object.freeze({ noOp: Object.freeze({ state }) });
  },
  rejected<S, E, R>(rejection: R): CommandOutcome<S, E, R> {
    return Object.freeze({ rejected: Object.freeze({ rejection }) });
  },
} as const;

async function readStreamPages(
  store: EventStore,
  streamId: StreamId,
  fromVersion: StreamVersion | undefined,
  batchSize: BatchSize | undefined,
): Promise<Result<readonly StoredEvent<Payload>[], EventStoreError>> {
  const all: StoredEvent<Payload>[] = [];
  let cursor = fromVersion;
  while (true) {
    const opts: {
      fromVersion?: StreamVersion;
      direction: ReadDirection;
      batchSize?: BatchSize;
    } = { direction: ReadDirection.forward() };
    if (cursor !== undefined) {
      opts.fromVersion = cursor;
    }
    if (batchSize !== undefined) {
      opts.batchSize = batchSize;
    }
    const pageRes = await store.readStream(streamId, opts);
    if (Result.isErr(pageRes)) {
      return pageRes;
    }
    const page = pageRes.ok;
    for (const ev of page) {
      all.push(ev);
    }
    if (batchSize === undefined || page.length < batchSize) {
      return Result.ok(Object.freeze(all));
    }
    const last = page[page.length - 1];
    if (last === undefined) {
      return Result.ok(Object.freeze(all));
    }
    const nextCursor = StreamVersion.next(last.streamVersion);
    if (Result.isErr(nextCursor)) {
      return Result.ok(Object.freeze(all));
    }
    cursor = nextCursor.ok;
  }
}

export class DeciderRunner<C, S, E, R> {
  readonly #store: EventStore;
  readonly #decider: Decider<C, S, E, R>;
  readonly #codec: EventCodec<E>;
  readonly #idGenerator: IdGenerator;
  readonly #streamType: StreamType | undefined;
  readonly #readBatchSize: BatchSize | undefined;
  readonly #retryPolicy: RetryPolicy;
  readonly #snapshots: SnapshotConfig<S> | undefined;

  private constructor(spec: {
    readonly store: EventStore;
    readonly decider: Decider<C, S, E, R>;
    readonly codec: EventCodec<E>;
    readonly idGenerator: IdGenerator;
    readonly upcaster?: Upcaster;
    readonly streamType?: StreamType;
    readonly readBatchSize?: BatchSize;
    readonly retryPolicy?: RetryPolicy;
    readonly snapshots?: SnapshotConfig<S>;
  }) {
    this.#store = spec.store;
    this.#decider = spec.decider;
    this.#codec =
      spec.upcaster !== undefined
        ? spec.codec.withUpcaster(spec.upcaster)
        : spec.codec;
    this.#idGenerator = spec.idGenerator;
    this.#streamType = spec.streamType;
    this.#readBatchSize = spec.readBatchSize;
    this.#retryPolicy = spec.retryPolicy ?? RetryPolicy.defaultPolicy();
    this.#snapshots = spec.snapshots;
  }

  static create<C, S, E, R>(spec: {
    readonly store: EventStore;
    readonly decider: Decider<C, S, E, R>;
    readonly codec: EventCodec<E>;
    readonly idGenerator: IdGenerator;
    readonly upcaster?: Upcaster;
    readonly streamType?: StreamType;
    readonly readBatchSize?: BatchSize;
    readonly retryPolicy?: RetryPolicy;
    readonly snapshots?: SnapshotConfig<S>;
  }): DeciderRunner<C, S, E, R> {
    return new DeciderRunner(spec);
  }

  get retryPolicy(): RetryPolicy {
    return this.#retryPolicy;
  }

  get streamType(): StreamType | undefined {
    return this.#streamType;
  }

  get readBatchSize(): BatchSize | undefined {
    return this.#readBatchSize;
  }

  async execute(
    streamId: StreamId,
    command: C,
    metadata?: EventMetadata,
  ): Promise<Result<CommandOutcome<S, E, R>, EventStoreError>> {
    const maxAttempts = RetryPolicy.maxAttempts(this.#retryPolicy);
    let lastConflict: EventStoreError | undefined;

    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      let state = this.#decider.initial;
      let currentVersion: StreamVersion | undefined;
      let previousSnapshotVersion: StreamVersion | undefined;
      let fromVersion: StreamVersion | undefined;
      let skipTailRead = false;

      if (this.#snapshots !== undefined) {
        const snapRes = await this.#snapshots.store.load(streamId);
        if (Result.isErr(snapRes)) {
          return snapRes;
        }
        if (snapRes.ok !== undefined) {
          const decoded = this.#snapshots.codec.decodeSnapshot(snapRes.ok);
          if (Result.isErr(decoded)) {
            return Result.err({ codecError: decoded.err });
          }
          if (decoded.ok !== undefined) {
            state = decoded.ok;
            currentVersion = snapRes.ok.streamVersion;
            previousSnapshotVersion = snapRes.ok.streamVersion;
            const nextV = StreamVersion.next(snapRes.ok.streamVersion);
            if (Result.isOk(nextV)) {
              fromVersion = nextV.ok;
            } else {
              skipTailRead = true;
            }
          }
        }
      }

      if (!skipTailRead) {
        const rawEventsRes = await readStreamPages(
          this.#store,
          streamId,
          fromVersion,
          this.#readBatchSize,
        );
        if (Result.isErr(rawEventsRes)) {
          return rawEventsRes;
        }

        for (const stored of rawEventsRes.ok) {
          const decoded = this.#codec.decode(stored.eventType, stored.data);
          if (Result.isErr(decoded)) {
            return Result.err({ codecError: decoded.err });
          }
          state = this.#decider.evolve(state, decoded.ok);
          currentVersion = stored.streamVersion;
        }
      }

      const decision = this.#decider.decide(command, state);
      if (Result.isErr(decision)) {
        return Result.ok(CommandOutcome.rejected(decision.err));
      }

      const emitted = decision.ok;
      if (emitted.length === 0) {
        return Result.ok(CommandOutcome.noOp(state));
      }

      const proposed: ProposedEvent[] = [];
      let nextState = state;
      for (const ev of emitted) {
        const encoded = this.#codec.encode(ev);
        if (Result.isErr(encoded)) {
          return Result.err({ codecError: encoded.err });
        }
        const eventId = this.#idGenerator.next();
        const opts: { eventId: EventId; metadata?: EventMetadata } = {
          eventId,
        };
        if (metadata !== undefined) {
          opts.metadata = metadata;
        }
        proposed.push(EncodedEvent.toProposedEvent(encoded.ok, opts));
        nextState = this.#decider.evolve(nextState, ev);
      }

      const expected =
        currentVersion === undefined
          ? ExpectedVersion.noStream()
          : ExpectedVersion.exact(currentVersion);

      const appendOpts: { streamType?: StreamType } = {};
      if (this.#streamType !== undefined) {
        appendOpts.streamType = this.#streamType;
      }

      const appendRes = await this.#store.append(
        streamId,
        expected,
        proposed,
        appendOpts,
      );
      if (Result.isErr(appendRes)) {
        if ("concurrencyConflict" in appendRes.err) {
          lastConflict = appendRes.err;
          continue;
        }
        return appendRes;
      }

      const recordedDecoded: StoredEvent<E>[] = [];
      for (let i = 0; i < appendRes.ok.recordedEvents.length; i++) {
        const stored = appendRes.ok.recordedEvents[i]!;
        const domainEv = emitted[i];
        if (domainEv !== undefined) {
          recordedDecoded.push(StoredEvent.mapData(stored, () => domainEv));
        } else {
          const dec = this.#codec.decodeStored(stored);
          if (Result.isErr(dec)) {
            return Result.err({ codecError: dec.err });
          }
          recordedDecoded.push(dec.ok);
        }
      }

      const finalVersion = appendRes.ok.nextExpectedVersion;
      if (
        this.#snapshots !== undefined &&
        this.#snapshots.clock !== undefined &&
        finalVersion !== undefined
      ) {
        const policyParams: {
          previousSnapshotVersion?: StreamVersion;
          newVersion: StreamVersion;
        } = { newVersion: finalVersion };
        if (previousSnapshotVersion !== undefined) {
          policyParams.previousSnapshotVersion = previousSnapshotVersion;
        }
        if (SnapshotPolicy.shouldSnapshot(this.#snapshots.policy, policyParams)) {
          const tsRes = sampleClockSafely(this.#snapshots.clock);
          if (Result.isErr(tsRes)) {
            return tsRes;
          }
          const snapEncoded = this.#snapshots.codec.encodeSnapshot({
            streamId,
            streamVersion: finalVersion,
            state: nextState,
            recordedAt: tsRes.ok,
          });
          if (Result.isErr(snapEncoded)) {
            return Result.err({ codecError: snapEncoded.err });
          }
          const saveRes = await this.#snapshots.store.save(snapEncoded.ok);
          if (Result.isErr(saveRes)) {
            return saveRes;
          }
        }
      }

      return Result.ok(CommandOutcome.accepted(nextState, recordedDecoded));
    }

    return Result.err(
      lastConflict ?? {
        storageError: { reason: "optimistic concurrency retry exhausted" },
      },
    );
  }
}

export type ProjectionHandler<E> = (
  events: readonly StoredEvent<E>[],
) => Promise<Result<void, EventStoreError>> | Result<void, EventStoreError>;

export interface CatchUpSummary {
  readonly eventsProcessed: number;
  readonly lastPosition: GlobalPosition | undefined;
}

export class CatchUpRunner<E> {
  readonly #store: EventStore;
  readonly #checkpoints: CheckpointStore;
  readonly #projectionName: ProjectionName;
  readonly #batchSize: BatchSize;
  readonly #codec: EventCodec<E>;
  readonly #handler: ProjectionHandler<E>;
  readonly #streamType: StreamType | undefined;

  private constructor(spec: {
    readonly store: EventStore;
    readonly checkpoints: CheckpointStore;
    readonly projectionName: ProjectionName;
    readonly batchSize: BatchSize;
    readonly codec: EventCodec<E>;
    readonly handler: ProjectionHandler<E>;
    readonly upcaster?: Upcaster;
    readonly streamType?: StreamType;
  }) {
    this.#store = spec.store;
    this.#checkpoints = spec.checkpoints;
    this.#projectionName = spec.projectionName;
    this.#batchSize = spec.batchSize;
    this.#codec =
      spec.upcaster !== undefined
        ? spec.codec.withUpcaster(spec.upcaster)
        : spec.codec;
    this.#handler = spec.handler;
    this.#streamType = spec.streamType;
  }

  static create<E>(spec: {
    readonly store: EventStore;
    readonly checkpoints: CheckpointStore;
    readonly projectionName: ProjectionName;
    readonly batchSize: BatchSize;
    readonly codec: EventCodec<E>;
    readonly handler: ProjectionHandler<E>;
    readonly upcaster?: Upcaster;
    readonly streamType?: StreamType;
  }): CatchUpRunner<E> {
    return new CatchUpRunner(spec);
  }

  get projectionName(): ProjectionName {
    return this.#projectionName;
  }

  get batchSize(): BatchSize {
    return this.#batchSize;
  }

  get streamType(): StreamType | undefined {
    return this.#streamType;
  }

  async catchUpOnce(): Promise<Result<CatchUpSummary, EventStoreError>> {
    const cpRes = await this.#checkpoints.load(this.#projectionName);
    if (Result.isErr(cpRes)) {
      return cpRes;
    }
    const readOpts: {
      afterPosition?: GlobalPosition;
      streamType?: StreamType;
      batchSize: BatchSize;
    } = { batchSize: this.#batchSize };
    if (cpRes.ok !== undefined) {
      readOpts.afterPosition = cpRes.ok;
    }
    if (this.#streamType !== undefined) {
      readOpts.streamType = this.#streamType;
    }
    const batchRes = await this.#store.readAll(readOpts);
    if (Result.isErr(batchRes)) {
      return batchRes;
    }
    const rawBatch = batchRes.ok;
    if (rawBatch.length === 0) {
      return Result.ok(
        Object.freeze({ eventsProcessed: 0, lastPosition: cpRes.ok }),
      );
    }
    const decoded: StoredEvent<E>[] = [];
    for (const stored of rawBatch) {
      const dec = this.#codec.decodeStored(stored);
      if (Result.isErr(dec)) {
        return Result.err({ codecError: dec.err });
      }
      decoded.push(dec.ok);
    }
    const handled = await this.#handler(Object.freeze(decoded));
    if (Result.isErr(handled)) {
      return handled;
    }
    const lastPosition = rawBatch[rawBatch.length - 1]!.globalPosition;
    const saveRes = await this.#checkpoints.save(
      this.#projectionName,
      lastPosition,
    );
    if (Result.isErr(saveRes)) {
      return saveRes;
    }
    return Result.ok(
      Object.freeze({
        eventsProcessed: decoded.length,
        lastPosition,
      }),
    );
  }

  async catchUpAll(): Promise<Result<CatchUpSummary, EventStoreError>> {
    let total = 0;
    let lastPos: GlobalPosition | undefined;
    while (true) {
      const step = await this.catchUpOnce();
      if (Result.isErr(step)) {
        return step;
      }
      total += step.ok.eventsProcessed;
      lastPos = step.ok.lastPosition;
      if (step.ok.eventsProcessed < this.#batchSize) {
        return Result.ok(
          Object.freeze({ eventsProcessed: total, lastPosition: lastPos }),
        );
      }
    }
  }
}

export async function projectStream<S, E>(spec: {
  readonly store: EventStore;
  readonly streamId: StreamId;
  readonly view: View<S, E>;
  readonly codec: EventCodec<E>;
  readonly upcaster?: Upcaster;
  readonly batchSize?: BatchSize;
  readonly snapshots?: SnapshotSource<S>;
}): Promise<Result<S, EventStoreError>> {
  const effectiveCodec =
    spec.upcaster !== undefined
      ? spec.codec.withUpcaster(spec.upcaster)
      : spec.codec;
  let state = spec.view.initial;
  let fromVersion: StreamVersion | undefined;
  let skipTailRead = false;

  if (spec.snapshots !== undefined) {
    const snapRes = await spec.snapshots.store.load(spec.streamId);
    if (Result.isErr(snapRes)) {
      return snapRes;
    }
    if (snapRes.ok !== undefined) {
      const decoded = spec.snapshots.codec.decodeSnapshot(snapRes.ok);
      if (Result.isErr(decoded)) {
        return Result.err({ codecError: decoded.err });
      }
      if (decoded.ok !== undefined) {
        state = decoded.ok;
        const nextV = StreamVersion.next(snapRes.ok.streamVersion);
        if (Result.isOk(nextV)) {
          fromVersion = nextV.ok;
        } else {
          skipTailRead = true;
        }
      }
    }
  }

  if (skipTailRead) {
    return Result.ok(state);
  }

  const eventsRes = await readStreamPages(
    spec.store,
    spec.streamId,
    fromVersion,
    spec.batchSize,
  );
  if (Result.isErr(eventsRes)) {
    return eventsRes;
  }

  for (const stored of eventsRes.ok) {
    const decoded = effectiveCodec.decode(stored.eventType, stored.data);
    if (Result.isErr(decoded)) {
      return Result.err({ codecError: decoded.err });
    }
    state = spec.view.evolve(state, decoded.ok);
  }
  return Result.ok(state);
}
