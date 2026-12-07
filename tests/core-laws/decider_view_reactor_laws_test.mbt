///|
/// Non-commutative command for testing `Decider` algebraic laws.
#derive(Debug)
priv enum LawAccountCmd {
  Open(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  Close
}

///|
/// Non-commutative event for testing `Decider`, `View`, and `Reactor` algebraic laws.
#derive(Eq, Debug)
priv enum LawAccountEvent {
  Opened(Int32)
  Deposited(Int32)
  Withdrawn(Int32)
  Closed
}

///|
/// Discriminated union state for the law-test account decider.
#derive(Eq, Debug)
priv enum LawAccountState {
  Unopened
  Open(balance~ : Int32, ops~ : Int32)
  Closed(final_balance~ : Int32, ops~ : Int32)
}

///|
#derive(Eq, Debug)
priv enum LawAccountRejection {
  AlreadyOpened
  NotOpen
  AlreadyClosed
  NonPositiveAmount
  InsufficientFunds
}

///|
#derive(Debug)
priv enum LawTagCmd {
  AddTag(Int32)
  Seal
}

///|
#derive(Eq, Debug)
priv enum LawTagEvent {
  TagAdded(Int32)
  Sealed
}

///|
#derive(Eq, Debug)
priv struct LawTagState {
  checksum : Int32
  locked : Bool
}

///|
#derive(Eq, Debug)
priv enum LawTagRejection {
  TagAlreadySealed
}

///|
#derive(Eq, Debug)
priv enum OuterEvent {
  Account(LawAccountEvent)
  Noise(Int32)
}

///|
#derive(Eq, Debug)
priv enum DeepOuterEvent {
  Wrapped(OuterEvent)
  Heartbeat
}

///|
fn law_account_decider() -> @eventing.Decider[
  LawAccountCmd,
  LawAccountState,
  LawAccountEvent,
  LawAccountRejection,
] {
  @eventing.Decider(
    initial=Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(amount), Unopened) =>
          if amount < 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([Opened(amount)])
          }
        (Open(_), Open(_)) => Err(AlreadyOpened)
        (Open(_), Closed(_)) => Err(AlreadyClosed)
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([Deposited(amount)])
          }
        (Deposit(_), Unopened) => Err(NotOpen)
        (Deposit(_), Closed(_)) => Err(AlreadyClosed)
        (Withdraw(amount), Open(balance~, ..)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else if amount > balance {
            Err(InsufficientFunds)
          } else {
            Ok([Withdrawn(amount)])
          }
        (Withdraw(_), Unopened) => Err(NotOpen)
        (Withdraw(_), Closed(_)) => Err(AlreadyClosed)
        (Close, Unopened) => Err(NotOpen)
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed(_)) => Ok([])
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(amount)) => Open(balance=amount, ops=1)
        (Open(balance~, ops~), Deposited(amount)) =>
          Open(balance=balance + amount, ops=ops + 1)
        (Open(balance~, ops~), Withdrawn(amount)) =>
          Open(balance=balance - amount, ops=ops + 1)
        (Open(balance~, ops~), Closed) =>
          Closed(final_balance=balance, ops=ops + 1)
        (other, _) => other
      }
    },
    is_terminal=state => {
      match state {
        Closed(_) => true
        Unopened | Open(_) => false
      }
    },
  )
}

///|
fn law_tag_decider() -> @eventing.Decider[
  LawTagCmd,
  LawTagState,
  LawTagEvent,
  LawTagRejection,
] {
  @eventing.Decider(
    initial=LawTagState::{ checksum: 1, locked: false, },
    decide=(cmd, state) => {
      match (cmd, state.locked) {
        (AddTag(code), false) => Ok([TagAdded(code)])
        (AddTag(_), true) => Err(TagAlreadySealed)
        (Seal, false) => Ok([Sealed])
        (Seal, true) => Ok([])
      }
    },
    evolve=(state, event) => {
      match event {
        TagAdded(code) =>
          // Non-commutative step so event order matters.
          LawTagState::{
            ..state,
            checksum: (state.checksum * 31 + code) % 100_000,
          }
        Sealed => LawTagState::{ ..state, locked: true, }
      }
    },
    is_terminal=state => state.locked,
  )
}

///|
/// Order-sensitive balance view (tracks balance and encoded event order).
fn law_balance_view() -> @eventing.View[Int32, LawAccountEvent] {
  @eventing.View(initial=0, evolve=(balance, event) => {
    match event {
      Opened(amount) => amount
      Deposited(amount) => balance + amount
      Withdrawn(amount) => balance - amount
      Closed => balance
    }
  })
}

///|
/// Non-commutative order-hash view to detect any fold ordering error.
fn law_order_hash_view() -> @eventing.View[Int32, LawAccountEvent] {
  @eventing.View(initial=7, evolve=(hash, event) => {
    let code = match event {
      Opened(n) => 1 + n % 97
      Deposited(n) => 2 + n % 97
      Withdrawn(n) => 3 + n % 97
      Closed => 4
    }
    (hash * 37 + code) % 100_003
  })
}

///|
fn gen_account_event(rng : @quickcheck.RandomState) -> LawAccountEvent {
  let tag = rng.next_positive_int() % 4
  let amt = rng.next_positive_int() % 500 + 1
  if tag == 0 {
    Opened(amt)
  } else if tag == 1 {
    Deposited(amt)
  } else if tag == 2 {
    Withdrawn(amt)
  } else {
    Closed
  }
}

///|
fn gen_account_cmd(rng : @quickcheck.RandomState) -> LawAccountCmd {
  let tag = rng.next_positive_int() % 4
  let raw = rng.next_positive_int() % 600 - 100
  if tag == 0 {
    Open(raw)
  } else if tag == 1 {
    Deposit(raw)
  } else if tag == 2 {
    Withdraw(raw)
  } else {
    Close
  }
}

///|
fn gen_tag_event(rng : @quickcheck.RandomState) -> LawTagEvent {
  if rng.next_positive_int() % 4 == 0 {
    Sealed
  } else {
    TagAdded(rng.next_positive_int() % 100 + 1)
  }
}

///|
fn gen_tag_cmd(rng : @quickcheck.RandomState) -> LawTagCmd {
  if rng.next_positive_int() % 3 == 0 {
    Seal
  } else {
    AddTag(rng.next_positive_int() % 100 + 1)
  }
}

///|
fn gen_outer_event(rng : @quickcheck.RandomState) -> OuterEvent {
  if rng.next_positive_int() % 3 == 0 {
    Noise(rng.next_positive_int() % 50)
  } else {
    Account(gen_account_event(rng))
  }
}

///|
fn gen_deep_outer_event(rng : @quickcheck.RandomState) -> DeepOuterEvent {
  if rng.next_positive_int() % 4 == 0 {
    Heartbeat
  } else {
    Wrapped(gen_outer_event(rng))
  }
}

///|
fn[T] concat_readonly(
  xs : ReadOnlyArray[T],
  ys : ReadOnlyArray[T],
) -> ReadOnlyArray[T] {
  let left_len = xs.length()
  ReadOnlyArray::makei(left_len + ys.length(), i => {
    if i < left_len {
      xs[i]
    } else {
      ys[i - left_len]
    }
  })
}

///|
fn[T] shrink_array(items : Array[T]) -> Array[Array[T]] {
  let out : Array[Array[T]] = []
  let len = items.length()
  if len > 0 {
    out.push([])
    if len > 1 {
      let half = len / 2
      let prefix : Array[T] = []
      for i in 0..<half {
        prefix.push(items[i])
      }
      out.push(prefix)
      let drop_last : Array[T] = []
      for i in 0..<(len - 1) {
        drop_last.push(items[i])
      }
      out.push(drop_last)
    }
  }
  out
}

///|
#derive(Debug)
priv struct EventPairInput {
  xs : Array[LawAccountEvent]
  ys : Array[LawAccountEvent]
  cmd : LawAccountCmd
}

///|
impl @quickcheck.Arbitrary for EventPairInput with fn arbitrary(size, rng) {
  let cap = clamp_len(size, 1, 16)
  let x_len = rng.next_positive_int() % cap
  let y_len = rng.next_positive_int() % cap
  let xs : Array[LawAccountEvent] = []
  let ys : Array[LawAccountEvent] = []
  for _ in 0..<x_len {
    xs.push(gen_account_event(rng))
  }
  for _ in 0..<y_len {
    ys.push(gen_account_event(rng))
  }
  { xs, ys, cmd: gen_account_cmd(rng), }
}

///|
impl @quickcheck.Shrink for EventPairInput with fn shrink(self) {
  let out : Array[EventPairInput] = []
  for xs in shrink_array(self.xs) {
    out.push({ xs, ys: self.ys, cmd: self.cmd, })
  }
  for ys in shrink_array(self.ys) {
    out.push({ xs: self.xs, ys, cmd: self.cmd, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct DeepEventInput {
  events : Array[DeepOuterEvent]
  cmd : LawAccountCmd
}

///|
impl @quickcheck.Arbitrary for DeepEventInput with fn arbitrary(size, rng) {
  let cap = clamp_len(size, 1, 18)
  let len = rng.next_positive_int() % cap
  let events : Array[DeepOuterEvent] = []
  for _ in 0..<len {
    events.push(gen_deep_outer_event(rng))
  }
  { events, cmd: gen_account_cmd(rng), }
}

///|
impl @quickcheck.Shrink for DeepEventInput with fn shrink(self) {
  let out : Array[DeepEventInput] = []
  for events in shrink_array(self.events) {
    out.push({ events, cmd: self.cmd, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct CombinedDeciderInput {
  events : Array[@eventing.Either[LawAccountEvent, LawTagEvent]]
  cmd : @eventing.Either[LawAccountCmd, LawTagCmd]
}

///|
impl @quickcheck.Arbitrary for CombinedDeciderInput with fn arbitrary(size, rng) {
  let cap = clamp_len(size, 1, 20)
  let len = rng.next_positive_int() % cap
  let events : Array[@eventing.Either[LawAccountEvent, LawTagEvent]] = []
  for _ in 0..<len {
    if rng.next_positive_int() % 2 == 0 {
      events.push(Left(gen_account_event(rng)))
    } else {
      events.push(Right(gen_tag_event(rng)))
    }
  }
  let cmd : @eventing.Either[LawAccountCmd, LawTagCmd] = if rng.next_positive_int() %
    2 ==
    0 {
    Left(gen_account_cmd(rng))
  } else {
    Right(gen_tag_cmd(rng))
  }
  { events, cmd, }
}

///|
impl @quickcheck.Shrink for CombinedDeciderInput with fn shrink(self) {
  let out : Array[CombinedDeciderInput] = []
  for events in shrink_array(self.events) {
    out.push({ events, cmd: self.cmd, })
  }
  out.iter()
}

///|
#derive(Debug)
priv struct EitherInput {
  value : @eventing.Either[Int32, Int32]
}

///|
impl @quickcheck.Arbitrary for EitherInput with fn arbitrary(size, rng) {
  let cap = clamp_len(size, 1, 1000)
  let n = rng.next_positive_int() % cap - cap / 2
  let value : @eventing.Either[Int32, Int32] = if rng.next_positive_int() % 2 ==
    0 {
    Left(n)
  } else {
    Right(n)
  }
  { value, }
}

///|
impl @quickcheck.Shrink for EitherInput with fn shrink(self) {
  let out : Array[EitherInput] = []
  match self.value {
    Left(n) => if n != 0 { out.push({ value: Left(n / 2), }) }
    Right(n) => if n != 0 { out.push({ value: Right(n / 2), }) }
  }
  out.iter()
}

///|
test "law: Decider fold empty identity, associativity, decide_from equivalence, and no-op invariance" {
  let decider = law_account_decider()
  @expect.for_all(
    (input : EventPairInput) => {
      let xs = ReadOnlyArray::from_array(input.xs)
      let ys = ReadOnlyArray::from_array(input.ys)
      let empty : ReadOnlyArray[LawAccountEvent] = []
      let both = concat_readonly(xs, ys)
      let folded_xs = decider.fold(xs)
      let folded_both = decider.fold(both)
      let decision = decider.decide_from(both, input.cmd)
      @expect.expect_all(s => {
        s.expect(decider.fold(empty)).to_equal(decider.initial())
        s.expect(decider.fold_from(folded_xs, empty)).to_equal(folded_xs)
        s.expect(folded_both).to_equal(decider.fold_from(folded_xs, ys))
        s.expect(decision).to_equal(decider.decide(input.cmd, folded_both))
        match decision {
          Ok(emitted) =>
            if emitted.is_empty() {
              s
              .expect(decider.fold_from(folded_both, emitted))
              .to_equal(folded_both)
            }
          Err(_) => ()
        }
      })
    },
    count=100,
    max_size=16,
    seed=20260420UL,
  )
}

///|
test "law: Decider map_command, map_event, and map_rejection satisfy functor identity and composition" {
  let decider = law_account_decider()
  let id_cmd = decider.map_command(c => c)
  let id_event = decider.map_event(e => e, e => Some(e))
  let id_rej = decider.map_rejection(r => r)
  let f_cmd = (n : Int32) => Deposit(n)
  let g_cmd = (n : Int32) => n + 1
  let composed_cmd_chain = decider.map_command(f_cmd).map_command(g_cmd)
  let composed_cmd_direct = decider.map_command(n => f_cmd(g_cmd(n)))
  let lift_outer = (e : LawAccountEvent) => Account(e)
  let project_outer = (outer : OuterEvent) => {
    match outer {
      Account(e) => Some(e)
      Noise(_) => None
    }
  }
  let lift_deep = (outer : OuterEvent) => Wrapped(outer)
  let project_deep = (deep : DeepOuterEvent) => {
    match deep {
      Wrapped(outer) => Some(outer)
      Heartbeat => None
    }
  }
  let composed_event_chain = decider
    .map_event(lift_outer, project_outer)
    .map_event(lift_deep, project_deep)
  let composed_event_direct = decider.map_event(e => lift_deep(lift_outer(e)), deep => {
    project_deep(deep).bind(project_outer)
  })
  let f_rej = (r : LawAccountRejection) => {
    match r {
      AlreadyOpened => 1
      NotOpen => 2
      AlreadyClosed => 3
      NonPositiveAmount => 4
      InsufficientFunds => 5
    }
  }
  let g_rej = (code : Int32) => code * 10
  let composed_rej_chain = decider.map_rejection(f_rej).map_rejection(g_rej)
  let composed_rej_direct = decider.map_rejection(r => g_rej(f_rej(r)))
  @expect.for_all(
    (input : DeepEventInput) => {
      let deep_events = ReadOnlyArray::from_array(input.events)
      let plain_events : Array[LawAccountEvent] = []
      for deep in input.events {
        match project_deep(deep).bind(project_outer) {
          Some(e) => plain_events.push(e)
          None => ()
        }
      }
      let plain = ReadOnlyArray::from_array(plain_events)
      let base_state = decider.fold(plain)
      let base_decision = decider.decide_from(plain, input.cmd)
      let sample_int = match input.cmd {
        Open(n) | Deposit(n) | Withdraw(n) => n
        Close => 0
      }
      @expect.expect_all(s => {
        // Functor identity laws.
        s.expect(id_cmd.fold(plain)).to_equal(base_state)
        s.expect(id_cmd.decide_from(plain, input.cmd)).to_equal(base_decision)
        s
        .expect(id_cmd.is_terminal(base_state))
        .to_equal(decider.is_terminal(base_state))
        s.expect(id_event.fold(plain)).to_equal(base_state)
        s.expect(id_event.decide_from(plain, input.cmd)).to_equal(base_decision)
        s
        .expect(id_event.is_terminal(base_state))
        .to_equal(decider.is_terminal(base_state))
        s.expect(id_rej.fold(plain)).to_equal(base_state)
        s.expect(id_rej.decide_from(plain, input.cmd)).to_equal(base_decision)
        s
        .expect(id_rej.is_terminal(base_state))
        .to_equal(decider.is_terminal(base_state))
        // Contravariant map_command composition.
        s
        .expect(composed_cmd_chain.decide_from(plain, sample_int))
        .to_equal(composed_cmd_direct.decide_from(plain, sample_int))
        // Prism map_event composition and unrelated-event invariance.
        let chain_state = composed_event_chain.fold(deep_events)
        let direct_state = composed_event_direct.fold(deep_events)
        s.expect(chain_state).to_equal(direct_state)
        s.expect(chain_state).to_equal(base_state)
        s
        .expect(composed_event_chain.decide_from(deep_events, input.cmd))
        .to_equal(composed_event_direct.decide_from(deep_events, input.cmd))
        s
        .expect(composed_event_chain.evolve(base_state, Heartbeat))
        .to_equal(base_state)
        s
        .expect(composed_event_chain.evolve(base_state, Wrapped(Noise(9))))
        .to_equal(base_state)
        // Covariant map_rejection composition.
        s
        .expect(composed_rej_chain.decide_from(plain, input.cmd))
        .to_equal(composed_rej_direct.decide_from(plain, input.cmd))
      })
    },
    count=100,
    max_size=18,
    seed=20260421UL,
  )
}

///|
test "law: Decider combine satisfies product state, command routing, and terminal conjunction equivalence" {
  let left = law_account_decider()
  let right = law_tag_decider()
  let combined = left.combine(right)
  @expect.for_all(
    (input : CombinedDeciderInput) => {
      let interleaved = ReadOnlyArray::from_array(input.events)
      let left_events_arr : Array[LawAccountEvent] = []
      let right_events_arr : Array[LawTagEvent] = []
      for ev in input.events {
        match ev {
          Left(e) => left_events_arr.push(e)
          Right(e) => right_events_arr.push(e)
        }
      }
      let left_events = ReadOnlyArray::from_array(left_events_arr)
      let right_events = ReadOnlyArray::from_array(right_events_arr)
      let expected_left_state = left.fold(left_events)
      let expected_right_state = right.fold(right_events)
      let product_state = combined.fold(interleaved)
      let expected_decision : Result[
        ReadOnlyArray[@eventing.Either[LawAccountEvent, LawTagEvent]],
        @eventing.Either[LawAccountRejection, LawTagRejection],
      ] = match input.cmd {
        Left(c1) =>
          match left.decide(c1, expected_left_state) {
            Ok(evs) => Ok(ReadOnlyArray::makei(evs.length(), i => Left(evs[i])))
            Err(r1) => Err(Left(r1))
          }
        Right(c2) =>
          match right.decide(c2, expected_right_state) {
            Ok(evs) =>
              Ok(ReadOnlyArray::makei(evs.length(), i => Right(evs[i])))
            Err(r2) => Err(Right(r2))
          }
      }
      @expect.expect_all(s => {
        s
        .expect(product_state)
        .to_equal((expected_left_state, expected_right_state))
        s
        .expect(combined.is_terminal(product_state))
        .to_equal(
          left.is_terminal(expected_left_state) &&
          right.is_terminal(expected_right_state),
        )
        s
        .expect(combined.decide_from(interleaved, input.cmd))
        .to_equal(expected_decision)
      })
    },
    count=100,
    max_size=20,
    seed=20260422UL,
  )
}

///|
test "law: View fold identity, associativity, map_event functor laws, and combine product equivalence" {
  let v_balance = law_balance_view()
  let v_hash = law_order_hash_view()
  let combined = v_balance.combine(v_hash)
  let id_view = v_hash.map_event(e => Some(e))
  let project_outer = (outer : OuterEvent) => {
    match outer {
      Account(e) => Some(e)
      Noise(_) => None
    }
  }
  let project_deep = (deep : DeepOuterEvent) => {
    match deep {
      Wrapped(outer) => Some(outer)
      Heartbeat => None
    }
  }
  let mapped_chain = v_hash.map_event(project_outer).map_event(project_deep)
  let mapped_direct = v_hash.map_event(deep => {
    project_deep(deep).bind(project_outer)
  })
  @expect.for_all(
    (input : EventPairInput) => {
      let xs = ReadOnlyArray::from_array(input.xs)
      let ys = ReadOnlyArray::from_array(input.ys)
      let empty : ReadOnlyArray[LawAccountEvent] = []
      let both = concat_readonly(xs, ys)
      let hash_xs = v_hash.fold(xs)
      let hash_both = v_hash.fold(both)
      @expect.expect_all(s => {
        s.expect(v_hash.fold(empty)).to_equal(v_hash.initial())
        s.expect(v_hash.fold_from(hash_xs, empty)).to_equal(hash_xs)
        s.expect(hash_both).to_equal(v_hash.fold_from(hash_xs, ys))
        s.expect(id_view.fold(both)).to_equal(hash_both)
        s
        .expect(combined.fold(both))
        .to_equal((v_balance.fold(both), hash_both))
      })
    },
    count=100,
    max_size=16,
    seed=20260423UL,
  )
  @expect.for_all(
    (input : DeepEventInput) => {
      let deep_events = ReadOnlyArray::from_array(input.events)
      let plain_arr : Array[LawAccountEvent] = []
      for deep in input.events {
        match project_deep(deep).bind(project_outer) {
          Some(e) => plain_arr.push(e)
          None => ()
        }
      }
      let plain = ReadOnlyArray::from_array(plain_arr)
      @expect.expect_all(s => {
        s
        .expect(mapped_chain.fold(deep_events))
        .to_equal(mapped_direct.fold(deep_events))
        s.expect(mapped_chain.fold(deep_events)).to_equal(v_hash.fold(plain))
      })
    },
    count=100,
    max_size=18,
    seed=20260424UL,
  )
}

///|
test "law: Reactor monoid combine laws and map_event / map_command functor laws" {
  let r1 : @eventing.Reactor[LawAccountEvent, Int32] = @eventing.Reactor(react=event => {
    match event {
      Opened(n) => [n]
      Deposited(n) => if n > 100 { [n, n + 1] } else { [] }
      Withdrawn(_) => []
      Closed => [-1]
    }
  })
  let r2 : @eventing.Reactor[LawAccountEvent, Int32] = @eventing.Reactor(react=event => {
    match event {
      Withdrawn(n) => [n * 2]
      Closed => [-2, -3]
      Opened(_) | Deposited(_) => []
    }
  })
  let r3 : @eventing.Reactor[LawAccountEvent, Int32] = @eventing.Reactor(react=event => {
    match event {
      Opened(n) => [n + 10]
      Deposited(_) => [99]
      Withdrawn(_) | Closed => []
    }
  })
  let empty : @eventing.Reactor[LawAccountEvent, Int32] = @eventing.Reactor::empty()
  let id_event = r1.map_event(e => Some(e))
  let id_cmd = r1.map_command(c => c)
  let f_cmd = (c : Int32) => c + 5
  let g_cmd = (c : Int32) => c * 3
  let cmd_chain = r1.map_command(f_cmd).map_command(g_cmd)
  let cmd_direct = r1.map_command(c => g_cmd(f_cmd(c)))
  let project_outer = (outer : OuterEvent) => {
    match outer {
      Account(e) => Some(e)
      Noise(_) => None
    }
  }
  let project_deep = (deep : DeepOuterEvent) => {
    match deep {
      Wrapped(outer) => Some(outer)
      Heartbeat => None
    }
  }
  let ev_chain = r1.map_event(project_outer).map_event(project_deep)
  let ev_direct = r1.map_event(deep => project_deep(deep).bind(project_outer))
  @expect.for_all(
    (input : DeepEventInput) => {
      for deep in input.events {
        @expect.expect_all(s => {
          s.expect(ev_chain.react(deep)).to_equal(ev_direct.react(deep))
          match project_deep(deep).bind(project_outer) {
            Some(ev) => {
              let c1 = r1.react(ev)
              let c2 = r2.react(ev)
              s.expect(ev_chain.react(deep)).to_equal(c1)
              s.expect(empty.combine(r1).react(ev)).to_equal(c1)
              s.expect(r1.combine(empty).react(ev)).to_equal(c1)
              s
              .expect(r1.combine(r2).react(ev))
              .to_equal(concat_readonly(c1, c2))
              s
              .expect(r1.combine(r2).combine(r3).react(ev))
              .to_equal(r1.combine(r2.combine(r3)).react(ev))
              s.expect(id_event.react(ev)).to_equal(c1)
              s.expect(id_cmd.react(ev)).to_equal(c1)
              s.expect(cmd_chain.react(ev)).to_equal(cmd_direct.react(ev))
            }
            None => s.expect(ev_chain.react(deep)).to_equal([])
          }
        })
      }
    },
    count=80,
    max_size=16,
    seed=20260425UL,
  )
}

///|
test "law: Either functor, swap involution, and branch predicate laws" {
  @expect.for_all(
    (input : EitherInput) => {
      let e = input.value
      let f = (x : Int32) => x + 7
      let g = (y : Int32) => y * 2 - 3
      @expect.expect_all(s => {
        s.expect(e.is_left() != e.is_right()).to_be_true()
        s.expect(e.bimap(x => x, y => y)).to_equal(e)
        s.expect(e.map_left(f).map_right(g)).to_equal(e.bimap(f, g))
        s.expect(e.swap().swap()).to_equal(e)
        s.expect(e.swap().is_left()).to_equal(e.is_right())
      })
    },
    count=100,
    max_size=100,
    seed=20260426UL,
  )
}
