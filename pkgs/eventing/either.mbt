///|
/// Disjoint union holding either a `Left` value or a `Right` value.
///
/// Used by `Decider::combine` to tag commands, events, and rejections from two composed deciders.
#derive(Eq, Debug)
pub(all) enum Either[L, R] {
  /// A value from the left branch.
  Left(L)
  /// A value from the right branch.
  Right(R)
}

///|
/// Report whether this `Either` holds a `Left` value.
pub fn[L, R] Either::is_left(self : Either[L, R]) -> Bool {
  match self {
    Left(_) => true
    Right(_) => false
  }
}

///|
/// Report whether this `Either` holds a `Right` value.
pub fn[L, R] Either::is_right(self : Either[L, R]) -> Bool {
  match self {
    Left(_) => false
    Right(_) => true
  }
}

///|
/// Return `Some(value)` when this `Either` is `Left`, or `None` when it is `Right`.
pub fn[L, R] Either::left(self : Either[L, R]) -> L? {
  match self {
    Left(value) => Some(value)
    Right(_) => None
  }
}

///|
/// Return `Some(value)` when this `Either` is `Right`, or `None` when it is `Left`.
pub fn[L, R] Either::right(self : Either[L, R]) -> R? {
  match self {
    Left(_) => None
    Right(value) => Some(value)
  }
}

///|
/// Transform the `Left` value using `f`, leaving `Right` unchanged.
pub fn[L, R, L2] Either::map_left(
  self : Either[L, R],
  f : (L) -> L2,
) -> Either[L2, R] {
  match self {
    Left(value) => Left(f(value))
    Right(value) => Right(value)
  }
}

///|
/// Transform the `Right` value using `f`, leaving `Left` unchanged.
pub fn[L, R, R2] Either::map_right(
  self : Either[L, R],
  f : (R) -> R2,
) -> Either[L, R2] {
  match self {
    Left(value) => Left(value)
    Right(value) => Right(f(value))
  }
}

///|
/// Transform both branches of this `Either` using `on_left` and `on_right`.
pub fn[L, R, L2, R2] Either::bimap(
  self : Either[L, R],
  on_left : (L) -> L2,
  on_right : (R) -> R2,
) -> Either[L2, R2] {
  match self {
    Left(value) => Left(on_left(value))
    Right(value) => Right(on_right(value))
  }
}

///|
/// Reduce this `Either` to a single value by applying `on_left` or `on_right`.
pub fn[L, R, T] Either::fold(
  self : Either[L, R],
  on_left : (L) -> T,
  on_right : (R) -> T,
) -> T {
  match self {
    Left(value) => on_left(value)
    Right(value) => on_right(value)
  }
}

///|
/// Swap `Left` and `Right` branches.
pub fn[L, R] Either::swap(self : Either[L, R]) -> Either[R, L] {
  match self {
    Left(value) => Right(value)
    Right(value) => Left(value)
  }
}
