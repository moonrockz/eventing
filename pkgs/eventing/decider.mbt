///|
/// Pure functional Decider modeling command decisions and state evolution without I/O.
///
/// Returning `Ok([])` from `decide` represents an accepted idempotent no-op.
pub struct Decider[C, S, E, R] {
  priv initial : S
  priv decide : (C, S) -> Result[ReadOnlyArray[E], R]
  priv evolve : (S, E) -> S
  priv is_terminal : (S) -> Bool
}

///|
/// Construct an immutable `Decider[C, S, E, R]`.
///
/// `is_terminal` defaults to `false` for all states when omitted.
pub fn[C, S, E, R] Decider::Decider(
  initial~ : S,
  decide~ : (C, S) -> Result[ReadOnlyArray[E], R],
  evolve~ : (S, E) -> S,
  is_terminal~ : (S) -> Bool = _ => false,
) -> Decider[C, S, E, R] {
  Decider::{ initial, decide, evolve, is_terminal, }
}

///|
/// Return the initial state of this `Decider`.
pub fn[C, S, E, R] Decider::initial(self : Decider[C, S, E, R]) -> S {
  self.initial
}

///|
/// Evaluate a command against a given state, returning emitted events or a domain rejection.
pub fn[C, S, E, R] Decider::decide(
  self : Decider[C, S, E, R],
  command : C,
  state : S,
) -> Result[ReadOnlyArray[E], R] {
  (self.decide)(command, state)
}

///|
/// Apply one event to a state to produce the next state.
pub fn[C, S, E, R] Decider::evolve(
  self : Decider[C, S, E, R],
  state : S,
  event : E,
) -> S {
  (self.evolve)(state, event)
}

///|
/// Report whether the given state is terminal.
pub fn[C, S, E, R] Decider::is_terminal(
  self : Decider[C, S, E, R],
  state : S,
) -> Bool {
  (self.is_terminal)(state)
}

///|
/// Fold an ordered sequence of events left-to-right starting from `state`.
pub fn[C, S, E, R] Decider::fold_from(
  self : Decider[C, S, E, R],
  state : S,
  events : ReadOnlyArray[E],
) -> S {
  events.fold(init=state, self.evolve)
}

///|
/// Fold an ordered sequence of events left-to-right starting from `initial`.
pub fn[C, S, E, R] Decider::fold(
  self : Decider[C, S, E, R],
  events : ReadOnlyArray[E],
) -> S {
  self.fold_from(self.initial, events)
}

///|
/// Fold `events` from `initial` and evaluate `command` against the resulting state.
pub fn[C, S, E, R] Decider::decide_from(
  self : Decider[C, S, E, R],
  events : ReadOnlyArray[E],
  command : C,
) -> Result[ReadOnlyArray[E], R] {
  self.decide(command, self.fold(events))
}

///|
/// Transform the input command type of this `Decider` contravariantly using `f`.
pub fn[C, S, E, R, C2] Decider::map_command(
  self : Decider[C, S, E, R],
  f : (C2) -> C,
) -> Decider[C2, S, E, R] {
  Decider::{
    initial: self.initial,
    decide: (command, state) => (self.decide)(f(command), state),
    evolve: self.evolve,
    is_terminal: self.is_terminal,
  }
}

///|
/// Adapt the event type of this `Decider` using prism-style projection functions.
///
/// `to_outer` lifts emitted events into `E2`. `from_outer` extracts events relevant to this
/// `Decider` from `E2`; when `from_outer` returns `None`, `evolve` leaves the state unchanged.
pub fn[C, S, E, R, E2] Decider::map_event(
  self : Decider[C, S, E, R],
  to_outer : (E) -> E2,
  from_outer : (E2) -> E?,
) -> Decider[C, S, E2, R] {
  Decider::{
    initial: self.initial,
    decide: (command, state) => {
      match (self.decide)(command, state) {
        Ok(events) =>
          Ok(ReadOnlyArray::makei(events.length(), i => to_outer(events[i])))
        Err(rejection) => Err(rejection)
      }
    },
    evolve: (state, outer_event) => {
      match from_outer(outer_event) {
        Some(event) => (self.evolve)(state, event)
        None => state
      }
    },
    is_terminal: self.is_terminal,
  }
}

///|
/// Transform the domain rejection type of this `Decider` covariantly using `f`.
pub fn[C, S, E, R, R2] Decider::map_rejection(
  self : Decider[C, S, E, R],
  f : (R) -> R2,
) -> Decider[C, S, E, R2] {
  Decider::{
    initial: self.initial,
    decide: (command, state) => {
      match (self.decide)(command, state) {
        Ok(events) => Ok(events)
        Err(rejection) => Err(f(rejection))
      }
    },
    evolve: self.evolve,
    is_terminal: self.is_terminal,
  }
}

///|
/// Compose two independent `Decider` values into one product `Decider`.
///
/// Commands tagged with `Left` decide against the left state slice and emit `Left`-tagged events or
/// rejections without altering the right state slice, and symmetrically for `Right`. The combined
/// `is_terminal` predicate returns `true` only when both state slices are terminal.
pub fn[C, S, E, R, C2, S2, E2, R2] Decider::combine(
  self : Decider[C, S, E, R],
  other : Decider[C2, S2, E2, R2],
) -> Decider[Either[C, C2], (S, S2), Either[E, E2], Either[R, R2]] {
  Decider::{
    initial: (self.initial, other.initial),
    decide: (command, state) => {
      let (left_state, right_state) = state
      match command {
        Left(left_cmd) =>
          match (self.decide)(left_cmd, left_state) {
            Ok(events) =>
              Ok(ReadOnlyArray::makei(events.length(), i => Left(events[i])))
            Err(rejection) => Err(Left(rejection))
          }
        Right(right_cmd) =>
          match (other.decide)(right_cmd, right_state) {
            Ok(events) =>
              Ok(ReadOnlyArray::makei(events.length(), i => Right(events[i])))
            Err(rejection) => Err(Right(rejection))
          }
      }
    },
    evolve: (state, event) => {
      let (left_state, right_state) = state
      match event {
        Left(left_event) => ((self.evolve)(left_state, left_event), right_state)
        Right(right_event) =>
          (left_state, (other.evolve)(right_state, right_event))
      }
    },
    is_terminal: state => {
      let (left_state, right_state) = state
      (self.is_terminal)(left_state) && (other.is_terminal)(right_state)
    },
  }
}
