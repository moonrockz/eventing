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
