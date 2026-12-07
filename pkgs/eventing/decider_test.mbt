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
