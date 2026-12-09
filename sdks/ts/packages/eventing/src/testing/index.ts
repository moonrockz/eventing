import type { Decider } from "../functional.js";
import {
  BinaryPayload,
  BinaryValue,
  Clock,
  createSlotClock,
  EventMetadata,
  IdGenerator,
} from "../models.js";
import {
  EventId,
  isValidInt64,
  Timestamp,
  type TimestampError,
} from "../primitives.js";
import { Result } from "../result.js";

export type FakeClockError =
  | { readonly negativeDelta: { readonly millis: bigint } }
  | {
      readonly overflow: {
        readonly baseMillis: bigint;
        readonly deltaMillis: bigint;
      };
    }
  | { readonly outOfRange: { readonly value: bigint } };

export class FakeClock {
  #current: Timestamp;

  private constructor(initial: Timestamp) {
    this.#current = initial;
  }

  static create(initial: Timestamp = Timestamp.zero()): FakeClock {
    return new FakeClock(initial);
  }

  now(): Timestamp {
    return this.#current;
  }

  advance(deltaMillis: bigint): Result<void, FakeClockError> {
    if (!isValidInt64(deltaMillis)) {
      return Result.err({ outOfRange: { value: deltaMillis } });
    }
    if (deltaMillis < 0n) {
      return Result.err({ negativeDelta: { millis: deltaMillis } });
    }
    const next: Result<Timestamp, TimestampError> = Timestamp.addMillis(
      this.#current,
      deltaMillis,
    );
    if (Result.isErr(next)) {
      if ("overflow" in next.err) {
        return Result.err({ overflow: next.err.overflow });
      }
      return Result.err({ outOfRange: { value: deltaMillis } });
    }
    this.#current = next.ok;
    return Result.ok(undefined);
  }

  clock(): Clock {
    return createSlotClock(() => this.#current);
  }
}

export type SequentialIdGeneratorError =
  | { readonly emptyPrefix: { readonly input: string } }
  | { readonly surroundingWhitespace: { readonly input: string } }
  | { readonly controlCharacter: { readonly input: string } }
  | {
      readonly prefixTooLong: {
        readonly input: string;
        readonly maxLength: number;
        readonly actualLength: number;
      };
    };

export class SequentialIdGenerator {
  readonly #prefix: string;
  #count: bigint = 0n;

  private constructor(prefix: string) {
    this.#prefix = prefix;
  }

  static create(
    prefix: string = "evt-",
  ): Result<SequentialIdGenerator, SequentialIdGeneratorError> {
    if (prefix.length === 0) {
      return Result.err({ emptyPrefix: { input: prefix } });
    }
    if (prefix.trim() !== prefix) {
      return Result.err({ surroundingWhitespace: { input: prefix } });
    }
    for (let i = 0; i < prefix.length; i++) {
      const code = prefix.charCodeAt(i);
      if (code < 0x20 || code === 0x7f) {
        return Result.err({ controlCharacter: { input: prefix } });
      }
    }
    const maxPrefixLen = 200;
    if (prefix.length > maxPrefixLen) {
      return Result.err({
        prefixTooLong: {
          input: prefix,
          maxLength: maxPrefixLen,
          actualLength: prefix.length,
        },
      });
    }
    return Result.ok(new SequentialIdGenerator(prefix));
  }

  static defaultGenerator(): SequentialIdGenerator {
    return new SequentialIdGenerator("evt-");
  }

  get prefix(): string {
    return this.#prefix;
  }

  get generatedCount(): bigint {
    return this.#count;
  }

  next(): EventId {
    this.#count += 1n;
    return `${this.#prefix}${this.#count.toString()}` as EventId;
  }

  idGenerator(): IdGenerator {
    return IdGenerator.create(() => this.next());
  }
}

export type BddAssertionError =
  | {
      readonly eventsMismatch: {
        readonly expected: string;
        readonly actual: string;
      };
    }
  | { readonly unexpectedEvents: { readonly actual: string } }
  | {
      readonly unexpectedRejection: {
        readonly expected: string;
        readonly actual: string;
      };
    }
  | {
      readonly expectedRejection: {
        readonly expected: string;
        readonly actual: string;
      };
    }
  | {
      readonly rejectionMismatch: {
        readonly expected: string;
        readonly actual: string;
      };
    };

export function deepEqual(a: unknown, b: unknown): boolean {
  if (Object.is(a, b)) return true;
  if (a === null || b === null || typeof a !== "object" || typeof b !== "object") {
    return false;
  }
  if (a instanceof BinaryPayload && b instanceof BinaryPayload) {
    return (
      a.contentType === b.contentType && deepEqual(a.toBytes(), b.toBytes())
    );
  }
  if (a instanceof BinaryValue && b instanceof BinaryValue) {
    return deepEqual(a.toBytes(), b.toBytes());
  }
  if (a instanceof EventMetadata && b instanceof EventMetadata) {
    if (a.correlationId !== b.correlationId || a.causationId !== b.causationId) {
      return false;
    }
    return deepEqual(a.entries(), b.entries());
  }
  if (a instanceof Uint8Array && b instanceof Uint8Array) {
    if (a.byteLength !== b.byteLength) return false;
    for (let i = 0; i < a.byteLength; i++) {
      if (a[i] !== b[i]) return false;
    }
    return true;
  }
  if (Array.isArray(a) && Array.isArray(b)) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) {
      if (!deepEqual(a[i], b[i])) return false;
    }
    return true;
  }
  if (a instanceof Map && b instanceof Map) {
    if (a.size !== b.size) return false;
    for (const [k, v] of a.entries()) {
      if (!b.has(k) || !deepEqual(v, b.get(k))) return false;
    }
    return true;
  }
  if (a instanceof Set && b instanceof Set) {
    if (a.size !== b.size) return false;
    for (const v of a.values()) {
      if (!b.has(v)) return false;
    }
    return true;
  }
  if (
    Array.isArray(a) !== Array.isArray(b) ||
    a instanceof Uint8Array !== b instanceof Uint8Array ||
    a instanceof Map !== b instanceof Map ||
    a instanceof Set !== b instanceof Set ||
    a instanceof EventMetadata !== b instanceof EventMetadata ||
    a instanceof BinaryPayload !== b instanceof BinaryPayload ||
    a instanceof BinaryValue !== b instanceof BinaryValue
  ) {
    return false;
  }
  const keysA = Object.keys(a as Record<string, unknown>);
  const keysB = Object.keys(b as Record<string, unknown>);
  if (keysA.length !== keysB.length) return false;
  for (const k of keysA) {
    if (
      !Object.prototype.hasOwnProperty.call(b, k) ||
      !deepEqual(
        (a as Record<string, unknown>)[k],
        (b as Record<string, unknown>)[k],
      )
    ) {
      return false;
    }
  }
  return true;
}

function formatValue(value: unknown): string {
  try {
    return JSON.stringify(value, (_k, v) => {
      if (typeof v === "bigint") return `${v.toString()}n`;
      if (v instanceof Uint8Array) return `Uint8Array(${Array.from(v).join(",")})`;
      if (v instanceof BinaryPayload) {
        return `BinaryPayload(${v.contentType}, ${v.byteLength}B)`;
      }
      if (v instanceof BinaryValue) {
        return `BinaryValue(${v.byteLength}B)`;
      }
      if (v instanceof EventMetadata) {
        return {
          correlationId: v.correlationId,
          causationId: v.causationId,
          custom: v.entries(),
        };
      }
      if (v instanceof Map) return Object.fromEntries(v.entries());
      if (v instanceof Set) return Array.from(v.values());
      return v;
    });
  } catch {
    return String(value);
  }
}

export class WhenResult<S, E, R> {
  readonly #stateBefore: S;
  readonly #stateAfter: S;
  readonly #outcome: Result<readonly E[], R>;
  readonly #terminal: boolean;

  constructor(
    stateBefore: S,
    stateAfter: S,
    outcome: Result<readonly E[], R>,
    terminal: boolean,
  ) {
    this.#stateBefore = stateBefore;
    this.#stateAfter = stateAfter;
    this.#outcome = outcome;
    this.#terminal = terminal;
  }

  get stateBefore(): S {
    return this.#stateBefore;
  }

  get stateAfter(): S {
    return this.#stateAfter;
  }

  get outcome(): Result<readonly E[], R> {
    return this.#outcome;
  }

  get isTerminal(): boolean {
    return this.#terminal;
  }

  get emittedEvents(): readonly E[] | undefined {
    return Result.isOk(this.#outcome) ? this.#outcome.ok : undefined;
  }

  get rejection(): R | undefined {
    return Result.isErr(this.#outcome) ? this.#outcome.err : undefined;
  }

  thenEvents(
    expected: readonly E[],
    equals: (a: E, b: E) => boolean = deepEqual,
  ): Result<void, BddAssertionError> {
    if (Result.isErr(this.#outcome)) {
      return Result.err({
        unexpectedRejection: {
          expected: formatValue(expected),
          actual: formatValue(this.#outcome.err),
        },
      });
    }
    const actual = this.#outcome.ok;
    const match =
      actual.length === expected.length &&
      actual.every((ev, idx) => equals(ev, expected[idx]!));
    if (!match) {
      return Result.err({
        eventsMismatch: {
          expected: formatValue(expected),
          actual: formatValue(actual),
        },
      });
    }
    return Result.ok(undefined);
  }

  thenNoEvents(): Result<void, BddAssertionError> {
    if (Result.isErr(this.#outcome)) {
      return Result.err({
        unexpectedRejection: {
          expected: "[]",
          actual: formatValue(this.#outcome.err),
        },
      });
    }
    if (this.#outcome.ok.length !== 0) {
      return Result.err({
        unexpectedEvents: { actual: formatValue(this.#outcome.ok) },
      });
    }
    return Result.ok(undefined);
  }

  thenRejected(
    expected: R,
    equals: (a: R, b: R) => boolean = deepEqual,
  ): Result<void, BddAssertionError> {
    if (Result.isOk(this.#outcome)) {
      return Result.err({
        expectedRejection: {
          expected: formatValue(expected),
          actual: formatValue(this.#outcome.ok),
        },
      });
    }
    if (!equals(this.#outcome.err, expected)) {
      return Result.err({
        rejectionMismatch: {
          expected: formatValue(expected),
          actual: formatValue(this.#outcome.err),
        },
      });
    }
    return Result.ok(undefined);
  }
}

export class GivenContext<C, S, E, R> {
  readonly #decider: Decider<C, S, E, R>;
  readonly #history: readonly E[];
  readonly #state: S;

  constructor(decider: Decider<C, S, E, R>, history: readonly E[]) {
    this.#decider = decider;
    this.#history = Object.freeze([...history]);
    this.#state = decider.fold(this.#history);
  }

  get history(): readonly E[] {
    return this.#history;
  }

  get state(): S {
    return this.#state;
  }

  when(command: C): WhenResult<S, E, R> {
    const outcome = this.#decider.decide(command, this.#state);
    const stateAfter = Result.isOk(outcome)
      ? this.#decider.foldFrom(this.#state, outcome.ok)
      : this.#state;
    return new WhenResult(
      this.#state,
      stateAfter,
      outcome,
      this.#decider.isTerminal(stateAfter),
    );
  }
}

export function given<C, S, E, R>(
  decider: Decider<C, S, E, R>,
  history: readonly E[] = [],
): GivenContext<C, S, E, R> {
  return new GivenContext(decider, history);
}
