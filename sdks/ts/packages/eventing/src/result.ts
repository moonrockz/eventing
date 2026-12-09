export type Result<T, E> = { readonly ok: T } | { readonly err: E };

export const Result = {
  ok<T, E = never>(value: T): Result<T, E> {
    return Object.freeze({ ok: value });
  },

  err<E, T = never>(error: E): Result<T, E> {
    return Object.freeze({ err: error });
  },

  isOk<T, E>(result: Result<T, E>): result is { readonly ok: T } {
    return "ok" in result;
  },

  isErr<T, E>(result: Result<T, E>): result is { readonly err: E } {
    return "err" in result;
  },

  map<T, U, E>(result: Result<T, E>, fn: (value: T) => U): Result<U, E> {
    return "ok" in result ? Result.ok(fn(result.ok)) : result;
  },

  flatMap<T, U, E>(
    result: Result<T, E>,
    fn: (value: T) => Result<U, E>,
  ): Result<U, E> {
    return "ok" in result ? fn(result.ok) : result;
  },

  mapErr<T, E, E2>(result: Result<T, E>, fn: (error: E) => E2): Result<T, E2> {
    return "err" in result ? Result.err(fn(result.err)) : result;
  },

  unwrapOr<T, E>(result: Result<T, E>, fallback: T): T {
    return "ok" in result ? result.ok : fallback;
  },
} as const;

export type Either<L, R> = { readonly left: L } | { readonly right: R };

export const Either = {
  left<L, R = never>(value: L): Either<L, R> {
    return Object.freeze({ left: value });
  },

  right<R, L = never>(value: R): Either<L, R> {
    return Object.freeze({ right: value });
  },

  isLeft<L, R>(either: Either<L, R>): either is { readonly left: L } {
    return "left" in either;
  },

  isRight<L, R>(either: Either<L, R>): either is { readonly right: R } {
    return "right" in either;
  },

  leftValue<L, R>(either: Either<L, R>): L | undefined {
    return "left" in either ? either.left : undefined;
  },

  rightValue<L, R>(either: Either<L, R>): R | undefined {
    return "right" in either ? either.right : undefined;
  },

  mapLeft<L, R, L2>(either: Either<L, R>, fn: (l: L) => L2): Either<L2, R> {
    return "left" in either ? Either.left(fn(either.left)) : either;
  },

  mapRight<L, R, R2>(either: Either<L, R>, fn: (r: R) => R2): Either<L, R2> {
    return "right" in either ? Either.right(fn(either.right)) : either;
  },

  bimap<L, R, L2, R2>(
    either: Either<L, R>,
    onLeft: (l: L) => L2,
    onRight: (r: R) => R2,
  ): Either<L2, R2> {
    return "left" in either
      ? Either.left(onLeft(either.left))
      : Either.right(onRight(either.right));
  },

  fold<L, R, T>(
    either: Either<L, R>,
    onLeft: (l: L) => T,
    onRight: (r: R) => T,
  ): T {
    return "left" in either ? onLeft(either.left) : onRight(either.right);
  },

  swap<L, R>(either: Either<L, R>): Either<R, L> {
    return "left" in either
      ? Either.right(either.left)
      : Either.left(either.right);
  },
} as const;
