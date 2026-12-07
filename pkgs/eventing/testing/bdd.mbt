///|
/// Diagnostic failure raised by pure BDD `WhenResult` assertions when a `Decider` outcome does not
/// match the expected emitted events, accepted no-op, or domain rejection.
#derive(Eq, Debug)
pub suberror BddAssertionError {
  /// The `Decider` emitted events that did not equal the expected sequence.
  EventsMismatch(expected~ : String, actual~ : String)
  /// Expected an accepted no-op (`Ok([])`), but the `Decider` emitted non-empty events.
  UnexpectedEvents(actual~ : String)
  /// Expected accepted events, but the `Decider` returned a domain rejection.
  UnexpectedRejection(expected~ : String, actual~ : String)
  /// Expected a domain rejection, but the `Decider` accepted the command.
  ExpectedRejection(expected~ : String, actual~ : String)
  /// The `Decider` returned a different domain rejection than expected.
  RejectionMismatch(expected~ : String, actual~ : String)
}

///|
/// Immutable BDD specification context holding a `Decider[C, S, E, R]` and prior `history` folded
/// into `state`.
pub struct GivenContext[C, S, E, R] {
  priv decider : @eventing.Decider[C, S, E, R]
  priv history : ReadOnlyArray[E]
  priv state : S
}

///|
/// Immutable result of evaluating a command against a `GivenContext`, exposing both inspectable
/// accessors (usable with `moonrockz/expect`) and zero-dependency `then_*` assertions.
pub struct WhenResult[S, E, R] {
  priv state_before : S
  priv state_after : S
  priv outcome : Result[ReadOnlyArray[E], R]
  priv is_terminal_after : Bool
}

///|
/// Start a pure Given-When-Then specification for `decider` by folding `history` from
/// `decider.initial()`.
pub fn[C, S, E, R] given(
  decider : @eventing.Decider[C, S, E, R],
  history : ReadOnlyArray[E],
) -> GivenContext[C, S, E, R] {
  let state = decider.fold(history)
  GivenContext::{ decider, history, state, }
}

///|
/// Return the immutable event history supplied to `given`.
pub fn[C, S, E, R] GivenContext::history(
  self : GivenContext[C, S, E, R],
) -> ReadOnlyArray[E] {
  self.history
}

///|
/// Return the folded state produced from `history` before executing a command.
pub fn[C, S, E, R] GivenContext::state(self : GivenContext[C, S, E, R]) -> S {
  self.state
}

///|
/// Evaluate `command` against the folded state of this `GivenContext` and return an immutable
/// `WhenResult` without mutating this context.
pub fn[C, S, E, R] GivenContext::when(
  self : GivenContext[C, S, E, R],
  command : C,
) -> WhenResult[S, E, R] {
  let outcome = self.decider.decide(command, self.state)
  let state_after = match outcome {
    Ok(emitted) => self.decider.fold_from(self.state, emitted)
    Err(_) => self.state
  }
  let is_terminal_after = self.decider.is_terminal(state_after)
  WhenResult::{
    state_before: self.state,
    state_after,
    outcome,
    is_terminal_after,
  }
}

///|
/// Return the raw decision outcome (`Ok(emitted_events)` or `Err(rejection)`).
pub fn[S, E, R] WhenResult::outcome(
  self : WhenResult[S, E, R],
) -> Result[ReadOnlyArray[E], R] {
  self.outcome
}

///|
/// Return the state folded from the `given` history before the command ran.
pub fn[S, E, R] WhenResult::state_before(self : WhenResult[S, E, R]) -> S {
  self.state_before
}

///|
/// Return the state after applying emitted events (or `state_before` on no-op or rejection).
pub fn[S, E, R] WhenResult::state_after(self : WhenResult[S, E, R]) -> S {
  self.state_after
}

///|
/// Return whether `decider.is_terminal(state_after)` holds after the command.
pub fn[S, E, R] WhenResult::is_terminal(self : WhenResult[S, E, R]) -> Bool {
  self.is_terminal_after
}

///|
/// Return `Some(events)` when the command was accepted (including `Some([])` for no-op), or `None`
/// when rejected.
pub fn[S, E, R] WhenResult::emitted_events(
  self : WhenResult[S, E, R],
) -> ReadOnlyArray[E]? {
  match self.outcome {
    Ok(events) => Some(events)
    Err(_) => None
  }
}

///|
/// Return `Some(rejection)` when the command was rejected, or `None` when accepted.
pub fn[S, E, R] WhenResult::rejection(self : WhenResult[S, E, R]) -> R? {
  match self.outcome {
    Err(rejection) => Some(rejection)
    Ok(_) => None
  }
}

///|
/// Assert that the command was accepted and emitted events equal to `expected`.
///
/// Raises `BddAssertionError::EventsMismatch` when different events were emitted, or
/// `BddAssertionError::UnexpectedRejection` when the command was rejected.
pub fn[S, E : Eq + Debug, R : Debug] WhenResult::then_events(
  self : WhenResult[S, E, R],
  expected : ReadOnlyArray[E],
) -> Unit raise BddAssertionError {
  match self.outcome {
    Ok(actual) =>
      if actual != expected {
        raise BddAssertionError::EventsMismatch(
          expected="\{Repr(expected)}",
          actual="\{Repr(actual)}",
        )
      }
    Err(actual) =>
      raise BddAssertionError::UnexpectedRejection(
        expected="\{Repr(expected)}",
        actual="\{Repr(actual)}",
      )
  }
}

///|
/// Assert that the command succeeded as an accepted idempotent no-op (`Ok([])`).
///
/// Raises `BddAssertionError::UnexpectedEvents` when non-empty events were emitted, or
/// `BddAssertionError::UnexpectedRejection` when the command was rejected.
pub fn[S, E : Debug, R : Debug] WhenResult::then_no_events(
  self : WhenResult[S, E, R],
) -> Unit raise BddAssertionError {
  match self.outcome {
    Ok(actual) =>
      if !actual.is_empty() {
        raise BddAssertionError::UnexpectedEvents(actual="\{Repr(actual)}")
      }
    Err(actual) =>
      raise BddAssertionError::UnexpectedRejection(
        expected="[]",
        actual="\{Repr(actual)}",
      )
  }
}

///|
/// Assert that the command was rejected with a domain rejection equal to `expected`.
///
/// Raises `BddAssertionError::RejectionMismatch` when rejected with a different value, or
/// `BddAssertionError::ExpectedRejection` when the command was accepted.
pub fn[S, E : Debug, R : Eq + Debug] WhenResult::then_rejected(
  self : WhenResult[S, E, R],
  expected : R,
) -> Unit raise BddAssertionError {
  match self.outcome {
    Err(actual) =>
      if actual != expected {
        raise BddAssertionError::RejectionMismatch(
          expected="\{Repr(expected)}",
          actual="\{Repr(actual)}",
        )
      }
    Ok(actual) =>
      raise BddAssertionError::ExpectedRejection(
        expected="\{Repr(expected)}",
        actual="\{Repr(actual)}",
      )
  }
}
