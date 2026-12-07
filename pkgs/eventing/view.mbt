///|
/// Pure functional read-side `View` that folds domain events into state without commands or I/O.
pub struct View[S, E] {
  priv initial : S
  priv evolve : (S, E) -> S
}

///|
/// Construct an immutable `View[S, E]`.
pub fn[S, E] View::View(initial~ : S, evolve~ : (S, E) -> S) -> View[S, E] {
  View::{ initial, evolve, }
}

///|
/// Return the initial state of this `View`.
pub fn[S, E] View::initial(self : View[S, E]) -> S {
  self.initial
}

///|
/// Apply one event to a state to produce the next state.
pub fn[S, E] View::evolve(self : View[S, E], state : S, event : E) -> S {
  (self.evolve)(state, event)
}

///|
/// Fold an ordered sequence of events left-to-right starting from `state`.
pub fn[S, E] View::fold_from(
  self : View[S, E],
  state : S,
  events : ReadOnlyArray[E],
) -> S {
  events.fold(init=state, self.evolve)
}

///|
/// Fold an ordered sequence of events left-to-right starting from `initial`.
pub fn[S, E] View::fold(self : View[S, E], events : ReadOnlyArray[E]) -> S {
  self.fold_from(self.initial, events)
}

///|
/// Adapt the input event type of this `View` using a partial projection function `from_outer`.
///
/// When `from_outer` returns `None`, the state stays unchanged.
pub fn[S, E, E2] View::map_event(
  self : View[S, E],
  from_outer : (E2) -> E?,
) -> View[S, E2] {
  View::{
    initial: self.initial,
    evolve: (state, outer_event) => {
      match from_outer(outer_event) {
        Some(event) => (self.evolve)(state, event)
        None => state
      }
    },
  }
}

///|
/// Compose two `View` values that consume the same event type into one product `View`.
///
/// Folding the combined view over a sequence of events updates both read models in a single pass.
pub fn[S1, S2, E] View::combine(
  self : View[S1, E],
  other : View[S2, E],
) -> View[(S1, S2), E] {
  View::{
    initial: (self.initial, other.initial),
    evolve: (state, event) => {
      let (left_state, right_state) = state
      ((self.evolve)(left_state, event), (other.evolve)(right_state, event))
    },
  }
}
