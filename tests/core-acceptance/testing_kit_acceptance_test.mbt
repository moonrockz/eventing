///|
priv enum TkCmd {
  Deposit(Int32)
  Withdraw(Int32)
  Close
}

///|
#derive(Eq, Debug)
priv enum TkEvent {
  Opened(Int32)
  Deposited(Int32)
  Withdrawn(Int32)
  Closed
}

///|
#derive(Eq, Debug)
priv enum TkState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
priv enum TkRejection {
  NotOpen
  NonPositive
  InsufficientFunds(balance~ : Int32, requested~ : Int32)
}

///|
fn tk_decider() -> @eventing.Decider[TkCmd, TkState, TkEvent, TkRejection] {
  @eventing.Decider(
    initial=TkState::Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositive)
          } else {
            Ok([Deposited(amount)])
          }
        (Deposit(_), _) => Err(NotOpen)
        (Withdraw(amount), Open(balance)) =>
          if amount <= 0 {
            Err(NonPositive)
          } else if amount > balance {
            Err(InsufficientFunds(balance~, requested=amount))
          } else {
            Ok([Withdrawn(amount)])
          }
        (Withdraw(_), _) => Err(NotOpen)
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed(_)) => Ok([])
        (Close, Unopened) => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(amount)) => Open(amount)
        (Open(balance), Deposited(amount)) => Open(balance + amount)
        (Open(balance), Withdrawn(amount)) => Open(balance - amount)
        (Open(balance), Closed) => Closed(balance)
        (current, _) => current
      }
    },
    is_terminal=state => state is Closed(_),
  )
}

///|
priv struct TestingKitWorld {
  mut history : ReadOnlyArray[TkEvent]
  mut last_when : @testing.WhenResult[TkState, TkEvent, TkRejection]?
  mut fake_clock : @testing.FakeClock?
  clock_reads : Array[Int64]
  mut seq_gen : @testing.SequentialIdGenerator?
  generated_ids : Array[String]
}

///|
fn TestingKitWorld::create() -> TestingKitWorld {
  TestingKitWorld::{
    history: [],
    last_when: None,
    fake_clock: None,
    clock_reads: [],
    seq_gen: None,
    generated_ids: [],
  }
}

///|
impl @moonspec.World for TestingKitWorld with fn configure(self, setup) {
  setup.given1("a bank account specification history opened with {int}", fn(
    amount : Int32,
  ) {
    self.history = [Opened(amount)]
  })
  setup.given1(
    "a bank account specification history opened with {int} and closed",
    fn(amount : Int32) { self.history = [Opened(amount), Closed] },
  )
  setup.given0("an empty bank account specification history", () => {
    self.history = []
  })
  setup.given1("a FakeClock initialized at {int} milliseconds", fn(
    ms : Int32,
  ) raise {
    self.fake_clock = Some(
      @testing.FakeClock(initial=@eventing.Timestamp(ms.to_int64())),
    )
  })
  setup.given1("a SequentialIdGenerator with prefix {string}", fn(
    prefix : String,
  ) raise {
    self.seq_gen = Some(@testing.SequentialIdGenerator(prefix~))
  })
  setup.when1("I issue a Deposit of {int} through the BDD specification kit", fn(
    amount : Int32,
  ) {
    self.last_when = Some(
      @testing.given(tk_decider(), self.history).when(Deposit(amount)),
    )
  })
  setup.when1("I issue a Withdraw of {int} through the BDD specification kit", fn(
    amount : Int32,
  ) {
    self.last_when = Some(
      @testing.given(tk_decider(), self.history).when(Withdraw(amount)),
    )
  })
  setup.when0("I issue Close through the BDD specification kit", () => {
    self.last_when = Some(
      @testing.given(tk_decider(), self.history).when(Close),
    )
  })
  setup.when1(
    "I read the clock twice, advance by {int} milliseconds, and read again",
    fn(delta : Int32) raise {
      let fc = self.fake_clock.unwrap()
      let clk = fc.clock()
      self.clock_reads.push(clk.now().epoch_millis())
      self.clock_reads.push(clk.now().epoch_millis())
      fc.advance(delta.to_int64())
      self.clock_reads.push(clk.now().epoch_millis())
    },
  )
  setup.when1("I generate {int} identifiers through IdGenerator", fn(
    count : Int32,
  ) {
    let ids = self.seq_gen.unwrap().id_generator()
    for _ in 0..<count {
      self.generated_ids.push(ids.next().as_string())
    }
  })
  setup.then1("then_events passes for a deposit of {int}", fn(
    amount : Int32,
  ) raise {
    let res = self.last_when.unwrap()
    res.then_events([Deposited(amount)])
    @expect.expect(res.outcome()).to_equal(Ok([Deposited(amount)]))
  })
  setup.then2(
    "the inspectable state transitions from open {int} to open {int}",
    fn(before : Int32, after : Int32) raise {
      let res = self.last_when.unwrap()
      @expect.expect_all(s => {
        s.expect(res.state_before()).to_equal(Open(before))
        s.expect(res.state_after()).to_equal(Open(after))
        s.expect(res.is_terminal()).to_be_false()
      })
    },
  )
  setup.then0("then_no_events passes and marks the state terminal", () => {
    let res = self.last_when.unwrap()
    res.then_no_events()
    @expect.expect_all(s => {
      s.expect(res.emitted_events()).to_equal(Some([]))
      s.expect(res.is_terminal()).to_be_true()
    })
  })
  setup.then0("then_no_events fails with UnexpectedRejection", () => {
    let res = self.last_when.unwrap()
    let mut saw_unexpected_rej = false
    try res.then_no_events() catch {
      @testing.BddAssertionError::UnexpectedRejection(expected="[]", ..) =>
        saw_unexpected_rej = true
      err => fail("unexpected error: \{Repr(err)}")
    } noraise {
      _ => fail("expected UnexpectedRejection")
    }
    @expect.expect(saw_unexpected_rej).to_be_true()
  })
  setup.then2(
    "then_rejected passes for insufficient funds with balance {int} and requested {int}",
    fn(balance : Int32, requested : Int32) raise {
      let res = self.last_when.unwrap()
      res.then_rejected(InsufficientFunds(balance~, requested~))
      @expect.expect(res.rejection()).to_equal(
        Some(InsufficientFunds(balance~, requested~)),
      )
    },
  )
  setup.then0(
    "then_rejected fails with RejectionMismatch for a different rejection",
    () => {
      let res = self.last_when.unwrap()
      let mut saw_mismatch = false
      try res.then_rejected(NotOpen) catch {
        @testing.BddAssertionError::RejectionMismatch(..) => saw_mismatch = true
        err => fail("unexpected error: \{Repr(err)}")
      } noraise {
        _ => fail("expected RejectionMismatch")
      }
      @expect.expect(saw_mismatch).to_be_true()
    },
  )
  setup.then2(
    "the first two reads equal {int} and the third read equals {int}",
    fn(first_two : Int32, third : Int32) raise {
      @expect.expect(ReadOnlyArray::from_array(self.clock_reads)).to_equal([
        first_two.to_int64(),
        first_two.to_int64(),
        third.to_int64(),
      ])
    },
  )
  setup.then3(
    "the generated identifiers are {string}, {string}, and {string}",
    fn(first : String, second : String, third : String) raise {
      @expect.expect(ReadOnlyArray::from_array(self.generated_ids)).to_equal([
        first, second, third,
      ])
    },
  )
}

///|
let testing_kit_feature : String =
  #|Feature: Pure BDD Given-When-Then Decider specification kit and deterministic test doubles
  #|
  #|  Scenario: then_events succeeds when emitted events match expected sequence
  #|    Given a bank account specification history opened with 100
  #|    When I issue a Deposit of 50 through the BDD specification kit
  #|    Then then_events passes for a deposit of 50
  #|    And the inspectable state transitions from open 100 to open 150
  #|
  #|  Scenario: then_no_events distinguishes accepted no-op from rejection and non-empty emits
  #|    Given a bank account specification history opened with 100 and closed
  #|    When I issue Close through the BDD specification kit
  #|    Then then_no_events passes and marks the state terminal
  #|
  #|  Scenario: then_no_events fails on rejection and non-empty emits with diagnostic errors
  #|    Given an empty bank account specification history
  #|    When I issue Close through the BDD specification kit
  #|    Then then_no_events fails with UnexpectedRejection
  #|
  #|  Scenario: then_rejected verifies exact typed domain rejection
  #|    Given a bank account specification history opened with 100
  #|    When I issue a Withdraw of 250 through the BDD specification kit
  #|    Then then_rejected passes for insufficient funds with balance 100 and requested 250
  #|    And then_rejected fails with RejectionMismatch for a different rejection
  #|
  #|  Scenario: FakeClock advances only when explicitly stepped
  #|    Given a FakeClock initialized at 1000 milliseconds
  #|    When I read the clock twice, advance by 1000 milliseconds, and read again
  #|    Then the first two reads equal 1000 and the third read equals 2000
  #|
  #|  Scenario: SequentialIdGenerator emits deterministic prefixed EventIds
  #|    Given a SequentialIdGenerator with prefix "bank"
  #|    When I generate 3 identifiers through IdGenerator
  #|    Then the generated identifiers are "bank-1", "bank-2", and "bank-3"
  #|

///|
test "acceptance: BDD Given-When-Then specification kit and deterministic test doubles" {
  let options = @moonspec.RunOptions::new([
    @moonspec.FeatureSource::Text(
      "features/testing_kit.feature", testing_kit_feature,
    ),
  ])
  options.no_color(true)
  options.add_formatter(
    @format.PrettyFormatter::new(no_color=true),
    @moonspec.OutputDest::Stdout,
  )
  @moonspec.run_or_fail_sync(TestingKitWorld::create, options)
}
