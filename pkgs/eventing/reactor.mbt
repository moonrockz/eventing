///|
/// Pure functional `Reactor` that derives zero or more follow-up commands from an observed event
/// without performing I/O or mutating streams.
pub struct Reactor[E, C] {
  priv react : (E) -> ReadOnlyArray[C]
}

///|
/// Construct an immutable `Reactor[E, C]`.
pub fn[E, C] Reactor::Reactor(
  react~ : (E) -> ReadOnlyArray[C],
) -> Reactor[E, C] {
  Reactor::{ react, }
}

///|
/// Construct a `Reactor` that emits no commands for any event.
pub fn[E, C] Reactor::empty() -> Reactor[E, C] {
  Reactor::{ react: _ => [], }
}

///|
/// Evaluate an observed event and return all follow-up commands as an immutable `ReadOnlyArray[C]`.
pub fn[E, C] Reactor::react(
  self : Reactor[E, C],
  event : E,
) -> ReadOnlyArray[C] {
  (self.react)(event)
}

///|
/// Compose two `Reactor` values so each observed event emits all commands from `self` followed by
/// all commands from `other`.
pub fn[E, C] Reactor::combine(
  self : Reactor[E, C],
  other : Reactor[E, C],
) -> Reactor[E, C] {
  Reactor::{
    react: event => {
      let left = (self.react)(event)
      let right = (other.react)(event)
      if left.is_empty() {
        right
      } else if right.is_empty() {
        left
      } else {
        let left_len = left.length()
        ReadOnlyArray::makei(left_len + right.length(), i => {
          if i < left_len {
            left[i]
          } else {
            right[i - left_len]
          }
        })
      }
    },
  }
}

///|
/// Adapt the input event type of this `Reactor` using a partial projection function `from_outer`.
///
/// When `from_outer` returns `None`, the adapted reactor emits an empty command sequence.
pub fn[E, C, E2] Reactor::map_event(
  self : Reactor[E, C],
  from_outer : (E2) -> E?,
) -> Reactor[E2, C] {
  Reactor::{
    react: outer_event => {
      match from_outer(outer_event) {
        Some(event) => (self.react)(event)
        None => []
      }
    },
  }
}

///|
/// Transform each emitted command of this `Reactor` covariantly using `f`.
pub fn[E, C, C2] Reactor::map_command(
  self : Reactor[E, C],
  f : (C) -> C2,
) -> Reactor[E, C2] {
  Reactor::{
    react: event => {
      let commands = (self.react)(event)
      ReadOnlyArray::makei(commands.length(), i => f(commands[i]))
    },
  }
}
