///|
priv enum CounterCmd {
  Increment(Int32)
  Finish
}

///|
#derive(Eq, Debug)
priv enum CounterEvent {
  Incremented(Int32)
  Finished
}

///|
#derive(Eq, Debug)
priv struct CounterState {
  total : Int32
  finished : Bool
}

///|
#derive(Eq, Debug)
priv enum CounterRejection {
  NonPositiveDelta
  AlreadyFinished
}

///|
priv enum FlagCmd {
  Activate
  Deactivate
}

///|
#derive(Eq, Debug)
priv enum FlagEvent {
  Activated
  Deactivated
}

///|
#derive(Eq, Debug)
priv enum FlagState {
  Inactive
  Active
}

///|
#derive(Eq, Debug)
priv enum FlagRejection {
  AlreadyActive
}

///|
priv enum WrappedCmd {
  Bump(Int32)
  Stop
}

///|
#derive(Eq, Debug)
priv enum SharedEvent {
  Counter(CounterEvent)
  Unrelated(String)
}

///|
#derive(Eq, Debug)
priv enum WrappedRejection {
  CounterFailed(CounterRejection)
}

///|
fn counter_decider() -> @eventing.Decider[
  CounterCmd,
  CounterState,
  CounterEvent,
  CounterRejection,
] {
  @eventing.Decider(
    initial=CounterState::{ total: 0, finished: false, },
    decide=(cmd, state) => {
      match (cmd, state.finished) {
        (Increment(delta), false) =>
          if delta <= 0 {
            Err(NonPositiveDelta)
          } else {
            Ok([Incremented(delta)])
          }
        (Increment(_), true) => Err(AlreadyFinished)
        (Finish, false) => Ok([Finished])
        (Finish, true) => Ok([])
      }
    },
    evolve=(state, event) => {
      match event {
        Incremented(delta) =>
          CounterState::{ ..state, total: state.total + delta, }
        Finished => CounterState::{ ..state, finished: true, }
      }
    },
    is_terminal=state => state.finished,
  )
}

///|
fn flag_decider() -> @eventing.Decider[
  FlagCmd,
  FlagState,
  FlagEvent,
  FlagRejection,
] {
  @eventing.Decider(
    initial=Inactive,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Activate, Inactive) => Ok([Activated])
        (Activate, Active) => Err(AlreadyActive)
        (Deactivate, Active) => Ok([Deactivated])
        (Deactivate, Inactive) => Ok([])
      }
    },
    evolve=(_state, event) => {
      match event {
        Activated => Active
        Deactivated => Inactive
      }
    },
    is_terminal=state => state == Active,
  )
}

///|
test "Decider folds deterministically, emits events, accepts idempotent no-op, and rejects invalid commands" {
  let decider = counter_decider()
  assert_eq(decider.fold([]), decider.initial())
  let xs : ReadOnlyArray[CounterEvent] = [Incremented(2), Incremented(3)]
  let ys : ReadOnlyArray[CounterEvent] = [Incremented(5)]
  let combined : ReadOnlyArray[CounterEvent] = [
    Incremented(2),
    Incremented(3),
    Incremented(5),
  ]
  assert_eq(decider.fold(combined), decider.fold_from(decider.fold(xs), ys))
  assert_eq(decider.evolve(decider.initial(), Incremented(4)).total, 4)
  assert_eq(decider.decide_from(xs, Increment(0)), Err(NonPositiveDelta))
  assert_eq(decider.decide_from(xs, Increment(7)), Ok([Incremented(7)]))
  assert_false(decider.is_terminal(decider.fold(xs)))
  let done_history : ReadOnlyArray[CounterEvent] = [Incremented(2), Finished]
  let done_state = decider.fold(done_history)
  assert_true(decider.is_terminal(done_state))
  assert_eq(decider.decide(Finish, done_state), Ok([]))
  assert_eq(decider.fold_from(done_state, []), done_state)
  assert_eq(
    decider.decide_from(done_history, Increment(1)),
    Err(AlreadyFinished),
  )
  let default_terminal_decider : @eventing.Decider[Unit, Int32, Int32, Unit] = @eventing.Decider(
    initial=0,
    decide=(_, _) => Ok([]),
    evolve=(s, e) => s + e,
  )
  assert_false(default_terminal_decider.is_terminal(10))
}

///|
test "Decider map_command, map_event, and map_rejection adapt inputs, events, and rejections" {
  let adapted = counter_decider()
    .map_command(cmd => {
      match cmd {
        Bump(n) => Increment(n)
        Stop => Finish
      }
    })
    .map_event(e => Counter(e), outer => {
      match outer {
        Counter(e) => Some(e)
        Unrelated(_) => None
      }
    })
    .map_rejection(r => CounterFailed(r))
  let history : ReadOnlyArray[SharedEvent] = [
    Unrelated("noise-1"),
    Counter(Incremented(4)),
    Unrelated("noise-2"),
    Counter(Incremented(6)),
  ]
  let state = adapted.fold(history)
  assert_eq(state, CounterState::{ total: 10, finished: false, })
  assert_false(adapted.is_terminal(state))
  assert_eq(
    adapted.decide_from(history, Bump(5)),
    Ok([Counter(Incremented(5))]),
  )
  assert_eq(
    adapted.decide_from(history, Bump(0)),
    Err(CounterFailed(NonPositiveDelta)),
  )
  let closed = adapted.fold_from(state, [Counter(Finished)])
  assert_true(adapted.is_terminal(closed))
  assert_eq(adapted.decide(Stop, closed), Ok([]))
  assert_eq(
    adapted.decide(Bump(1), closed),
    Err(CounterFailed(AlreadyFinished)),
  )
}

///|
test "Decider combine routes commands, isolates state slices, preserves no-ops, and conjoins terminal checks" {
  let product = counter_decider().combine(flag_decider())
  assert_eq(
    product.initial(),
    (CounterState::{ total: 0, finished: false, }, Inactive),
  )
  assert_false(product.is_terminal(product.initial()))
  let history : ReadOnlyArray[@eventing.Either[CounterEvent, FlagEvent]] = [
    Left(Incremented(10)),
    Right(Activated),
    Left(Incremented(5)),
  ]
  let state = product.fold(history)
  assert_eq(state, (CounterState::{ total: 15, finished: false, }, Active))
  // Only right is terminal, so product is not yet terminal.
  assert_false(product.is_terminal(state))
  // Left command decides against left slice only and emits Left-tagged events.
  assert_eq(
    product.decide(Left(Increment(3)), state),
    Ok([Left(Incremented(3))]),
  )
  assert_eq(
    product.decide(Left(Increment(-1)), state),
    Err(Left(NonPositiveDelta)),
  )
  // Right command decides against right slice only and emits Right-tagged events or rejections.
  assert_eq(product.decide(Right(Activate), state), Err(Right(AlreadyActive)))
  assert_eq(product.decide(Right(Deactivate), state), Ok([Right(Deactivated)]))
  // Right no-op preserves empty Ok([]) without affecting left slice.
  assert_eq(product.decide(Right(Deactivate), product.initial()), Ok([]))
  // Left finish makes both slices terminal; subsequent Finish is an idempotent no-op.
  let both_terminal = product.fold_from(state, [Left(Finished)])
  assert_eq(
    both_terminal,
    (CounterState::{ total: 15, finished: true, }, Active),
  )
  assert_true(product.is_terminal(both_terminal))
  assert_eq(product.decide(Left(Finish), both_terminal), Ok([]))
  // Deactivating right makes product non-terminal even while left remains terminal.
  let left_only_terminal = product.fold_from(both_terminal, [Right(Deactivated)])
  assert_false(product.is_terminal(left_only_terminal))
}
