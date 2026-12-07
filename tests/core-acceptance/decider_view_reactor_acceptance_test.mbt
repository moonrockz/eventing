///|
priv enum BankCmd {
  OpenAccount(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  CloseAccount
}

///|
#derive(Eq, Debug)
priv enum BankEvent {
  AccountOpened(Int32)
  MoneyDeposited(Int32)
  MoneyWithdrawn(Int32)
  AccountClosed
}

///|
#derive(Eq, Debug)
priv enum BankState {
  NotOpened
  Open(balance~ : Int32)
  Closed(final_balance~ : Int32)
}

///|
#derive(Eq, Debug)
priv enum BankRejection {
  AccountAlreadyOpen
  AccountNotOpen
  AccountAlreadyClosed
  NonPositiveAmount
  InsufficientFunds
}

///|
priv enum PolicyCmd {
  EnableAlerts
  FreezePolicy
}

///|
#derive(Eq, Debug)
priv enum PolicyEvent {
  AlertsEnabled
  PolicyFrozen
}

///|
#derive(Eq, Debug)
priv struct PolicyState {
  alerts_enabled : Bool
  frozen : Bool
}

///|
#derive(Eq, Debug)
priv enum PolicyRejection {
  PolicyAlreadyFrozen
}

///|
#derive(Eq, Debug)
priv enum FollowUpCmd {
  SendLowBalanceAlert(Int32)
  RecordAuditEntry(String)
}

///|
fn bank_account_decider() -> @eventing.Decider[
  BankCmd,
  BankState,
  BankEvent,
  BankRejection,
] {
  @eventing.Decider(
    initial=NotOpened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (OpenAccount(opening_balance), NotOpened) =>
          if opening_balance < 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([AccountOpened(opening_balance)])
          }
        (OpenAccount(_), Open(_)) => Err(AccountAlreadyOpen)
        (OpenAccount(_), Closed(_)) => Err(AccountAlreadyClosed)
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([MoneyDeposited(amount)])
          }
        (Deposit(_), NotOpened) => Err(AccountNotOpen)
        (Deposit(_), Closed(_)) => Err(AccountAlreadyClosed)
        (Withdraw(amount), Open(balance~)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else if amount > balance {
            Err(InsufficientFunds)
          } else {
            Ok([MoneyWithdrawn(amount)])
          }
        (Withdraw(_), NotOpened) => Err(AccountNotOpen)
        (Withdraw(_), Closed(_)) => Err(AccountAlreadyClosed)
        (CloseAccount, NotOpened) => Err(AccountNotOpen)
        (CloseAccount, Open(_)) => Ok([AccountClosed])
        (CloseAccount, Closed(_)) => Ok([])
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (NotOpened, AccountOpened(opening_balance)) =>
          Open(balance=opening_balance)
        (Open(balance~), MoneyDeposited(amount)) =>
          Open(balance=balance + amount)
        (Open(balance~), MoneyWithdrawn(amount)) =>
          Open(balance=balance - amount)
        (Open(balance~), AccountClosed) => Closed(final_balance=balance)
        (other, _) => other
      }
    },
    is_terminal=state => {
      match state {
        Closed(_) => true
        NotOpened | Open(_) => false
      }
    },
  )
}

///|
fn policy_decider() -> @eventing.Decider[
  PolicyCmd,
  PolicyState,
  PolicyEvent,
  PolicyRejection,
] {
  @eventing.Decider(
    initial=PolicyState::{ alerts_enabled: false, frozen: false, },
    decide=(cmd, state) => {
      match (cmd, state.frozen) {
        (EnableAlerts, false) =>
          if state.alerts_enabled {
            Ok([])
          } else {
            Ok([AlertsEnabled])
          }
        (EnableAlerts, true) => Err(PolicyAlreadyFrozen)
        (FreezePolicy, false) => Ok([PolicyFrozen])
        (FreezePolicy, true) => Ok([])
      }
    },
    evolve=(state, event) => {
      match event {
        AlertsEnabled => PolicyState::{ ..state, alerts_enabled: true, }
        PolicyFrozen => PolicyState::{ ..state, frozen: true, }
      }
    },
    is_terminal=state => state.frozen,
  )
}

///|
fn balance_view() -> @eventing.View[Int32, BankEvent] {
  @eventing.View(initial=0, evolve=(balance, event) => {
    match event {
      AccountOpened(opening) => opening
      MoneyDeposited(amount) => balance + amount
      MoneyWithdrawn(amount) => balance - amount
      AccountClosed => balance
    }
  })
}

///|
fn statement_view() -> @eventing.View[String, BankEvent] {
  @eventing.View(initial="", evolve=(log, event) => {
    let entry = match event {
      AccountOpened(opening) => "open:\{opening}"
      MoneyDeposited(amount) => "dep:\{amount}"
      MoneyWithdrawn(amount) => "wdr:\{amount}"
      AccountClosed => "close"
    }
    if log.is_empty() {
      entry
    } else {
      log + "->" + entry
    }
  })
}

///|
fn low_balance_reactor() -> @eventing.Reactor[BankEvent, FollowUpCmd] {
  @eventing.Reactor(react=event => {
    match event {
      MoneyWithdrawn(amount) =>
        if amount >= 100 {
          [SendLowBalanceAlert(amount)]
        } else {
          []
        }
      AccountOpened(_) | MoneyDeposited(_) | AccountClosed => []
    }
  })
}

///|
fn audit_reactor() -> @eventing.Reactor[BankEvent, FollowUpCmd] {
  @eventing.Reactor(react=event => {
    match event {
      MoneyWithdrawn(amount) => [RecordAuditEntry("withdraw:\{amount}")]
      AccountClosed => [RecordAuditEntry("closed")]
      AccountOpened(_) | MoneyDeposited(_) => []
    }
  })
}

///|
priv struct DeciderViewReactorWorld {
  decider : @eventing.Decider[BankCmd, BankState, BankEvent, BankRejection]
  policy : @eventing.Decider[
    PolicyCmd,
    PolicyState,
    PolicyEvent,
    PolicyRejection,
  ]
  mut history : Array[BankEvent]
  mut second_history : Array[BankEvent]
  mut current_state : BankState
  mut last_outcome : Result[ReadOnlyArray[BankEvent], BankRejection]?
  mut combined_events : Array[@eventing.Either[BankEvent, PolicyEvent]]
  mut combined_state : (BankState, PolicyState)
  mut combined_outcome : Result[
    ReadOnlyArray[@eventing.Either[BankEvent, PolicyEvent]],
    @eventing.Either[BankRejection, PolicyRejection],
  ]?
  mut view_balance : Int32
  mut view_statement : String
  mut combined_view_result : (Int32, String)
  mut reacted_commands : ReadOnlyArray[FollowUpCmd]
}

///|
fn DeciderViewReactorWorld::new() -> DeciderViewReactorWorld {
  let decider = bank_account_decider()
  let policy = policy_decider()
  {
    decider,
    policy,
    history: [],
    second_history: [],
    current_state: decider.initial(),
    last_outcome: None,
    combined_events: [],
    combined_state: (decider.initial(), policy.initial()),
    combined_outcome: None,
    view_balance: 0,
    view_statement: "",
    combined_view_result: (0, ""),
    reacted_commands: [],
  }
}

///|
impl @moonspec.World for DeciderViewReactorWorld with fn configure(self, setup) {
  setup.given0("a fresh bank account decider", () => {
    self.history = []
    self.second_history = []
    self.current_state = self.decider.initial()
    self.last_outcome = None
  })
  setup.given1("an account opened with balance {int}", (opening : Int32) => {
    self.history = [AccountOpened(opening)]
    self.current_state = self.decider.fold(
      ReadOnlyArray::from_array(self.history),
    )
  })
  setup.given1("the account has already been closed with balance {int}", (
    opening : Int32,
  ) => {
    self.history = [AccountOpened(opening), AccountClosed]
    self.current_state = self.decider.fold(
      ReadOnlyArray::from_array(self.history),
    )
  })
  setup.given2("a first event history with opening {int} and deposit {int}", (
    opening : Int32,
    deposit : Int32,
  ) => self.history = [AccountOpened(opening), MoneyDeposited(deposit)])
  setup.given1("a second event history withdrawing {int}", (withdrawal : Int32) => {
    self.second_history = [MoneyWithdrawn(withdrawal)]
  })
  setup.given0("a combined account and alert policy decider", () => {
    let combined = self.decider.combine(self.policy)
    self.combined_events = [Left(AccountOpened(200)), Right(AlertsEnabled)]
    self.combined_state = combined.fold(
      ReadOnlyArray::from_array(self.combined_events),
    )
  })
  setup.when1("the account receives an open command with balance {int}", (
    opening : Int32,
  ) => {
    let before = self.current_state
    self.last_outcome = Some(self.decider.decide(OpenAccount(opening), before))
    @expect.expect(self.current_state).to_equal(before)
  })
  setup.when1("the account receives a deposit command for {int}", (
    amount : Int32,
  ) => {
    let before = self.current_state
    self.last_outcome = Some(self.decider.decide(Deposit(amount), before))
    // Input state must remain untouched by pure decide.
    @expect.expect(self.current_state).to_equal(before)
  })
  setup.when1("the account receives a withdraw command for {int}", (
    amount : Int32,
  ) => {
    self.last_outcome = Some(
      self.decider.decide(Withdraw(amount), self.current_state),
    )
  })
  setup.when0("the account receives a close command", () => {
    self.last_outcome = Some(
      self.decider.decide(CloseAccount, self.current_state),
    )
  })
  setup.when0("an empty history is folded by the decider", () => {
    self.current_state = self.decider.fold([])
  })
  setup.when1("deciding a deposit of {int} from the recorded history", (
    amount : Int32,
  ) => {
    let hist = ReadOnlyArray::from_array(self.history)
    self.last_outcome = Some(self.decider.decide_from(hist, Deposit(amount)))
  })
  setup.when1(
    "a left deposit command for {int} is decided on the combined decider",
    (amount : Int32) => {
      let combined = self.decider.combine(self.policy)
      self.combined_outcome = Some(
        combined.decide(Left(Deposit(amount)), self.combined_state),
      )
    },
  )
  setup.when0("the balance and statement views fold the account history", () => {
    let hist = ReadOnlyArray::from_array(self.history)
    let bv = balance_view()
    let sv = statement_view()
    self.view_balance = bv.fold(hist)
    self.view_statement = sv.fold(hist)
    self.combined_view_result = bv.combine(sv).fold(hist)
  })
  setup.when1("the low balance reactor observes a withdrawal of {int}", (
    amount : Int32,
  ) => {
    self.reacted_commands = low_balance_reactor().react(MoneyWithdrawn(amount))
  })
  setup.when1(
    "the combined low balance and audit reactor observes a withdrawal of {int}",
    (amount : Int32) => {
      let combined = low_balance_reactor().combine(audit_reactor())
      self.reacted_commands = combined.react(MoneyWithdrawn(amount))
    },
  )
  setup.then1(
    "the emitted events contain an opened account with balance {int}",
    (opening : Int32) => {
      @expect.expect(self.last_outcome).to_equal(
        Some(Ok([AccountOpened(opening)])),
      )
    },
  )
  setup.then1("the emitted events contain a deposit of {int}", (amount : Int32) => {
    @expect.expect(self.last_outcome).to_equal(
      Some(Ok([MoneyDeposited(amount)])),
    )
  })
  setup.then0("the command is rejected for insufficient funds", () => {
    @expect.expect(self.last_outcome).to_equal(Some(Err(InsufficientFunds)))
  })
  setup.then0(
    "the open state is not terminal and the closed state is terminal",
    () => {
      let closed_state = self.decider.evolve(self.current_state, AccountClosed)
      @expect.expect_all(s => {
        s.expect(self.decider.is_terminal(self.current_state)).to_be_false()
        s.expect(self.decider.is_terminal(closed_state)).to_be_true()
      })
    },
  )
  setup.then0(
    "the outcome is an accepted empty event list leaving state unchanged",
    () => {
      @expect.expect(self.last_outcome).to_equal(Some(Ok([])))
      @expect.expect(self.decider.fold_from(self.current_state, [])).to_equal(
        self.current_state,
      )
    },
  )
  setup.then0("the folded state equals the decider initial state", () => {
    @expect.expect(self.current_state).to_equal(self.decider.initial())
  })
  setup.then0(
    "folding the concatenated histories equals folding sequentially",
    () => {
      let xs = ReadOnlyArray::from_array(self.history)
      let ys = ReadOnlyArray::from_array(self.second_history)
      let both_arr : Array[BankEvent] = []
      for e in self.history {
        both_arr.push(e)
      }
      for e in self.second_history {
        both_arr.push(e)
      }
      let both = ReadOnlyArray::from_array(both_arr)
      @expect.expect(self.decider.fold(both)).to_equal(
        self.decider.fold_from(self.decider.fold(xs), ys),
      )
    },
  )
  setup.then1(
    "the decide_from result matches deciding deposit {int} against folded state",
    (amount : Int32) => {
      let hist = ReadOnlyArray::from_array(self.history)
      let expected = self.decider.decide(
        Deposit(amount),
        self.decider.fold(hist),
      )
      @expect.expect(self.last_outcome).to_equal(Some(expected))
    },
  )
  setup.then1(
    "identity mapping combinators preserve folded state and deposit {int} decision",
    (amount : Int32) => {
      let hist = ReadOnlyArray::from_array(self.history)
      let mapped = self.decider
        .map_command(c => c)
        .map_event(e => e, e => Some(e))
        .map_rejection(r => r)
      @expect.expect_all(s => {
        s.expect(mapped.fold(hist)).to_equal(self.decider.fold(hist))
        s
        .expect(mapped.decide_from(hist, Deposit(amount)))
        .to_equal(self.decider.decide_from(hist, Deposit(amount)))
      })
    },
  )
  setup.then1(
    "the combined decider emits left deposit {int}, preserves policy state, and requires both slices terminal",
    (amount : Int32) => {
      let combined = self.decider.combine(self.policy)
      let after_left_close = combined.evolve(
        self.combined_state,
        Left(AccountClosed),
      )
      let freeze_outcome = combined.decide(
        Right(FreezePolicy),
        after_left_close,
      )
      let after_both_terminal = combined.evolve(
        after_left_close,
        Right(PolicyFrozen),
      )
      let rejected_after_freeze = combined.decide(
        Right(EnableAlerts),
        after_both_terminal,
      )
      @expect.expect_all(s => {
        s
        .expect(self.combined_outcome)
        .to_equal(Some(Ok([Left(MoneyDeposited(amount))])))
        s
        .expect(after_left_close.1)
        .to_equal(PolicyState::{ alerts_enabled: true, frozen: false, })
        s.expect(freeze_outcome).to_equal(Ok([Right(PolicyFrozen)]))
        s
        .expect(rejected_after_freeze)
        .to_equal(Err(Right(PolicyAlreadyFrozen)))
        s.expect(combined.is_terminal(self.combined_state)).to_be_false()
        s.expect(combined.is_terminal(after_left_close)).to_be_false()
        s.expect(combined.is_terminal(after_both_terminal)).to_be_true()
      })
    },
  )
  setup.then2("the folded view balance is {int} and statement is {string}", (
    expected_balance : Int32,
    expected_statement : String,
  ) => {
    @expect.expect_all(s => {
      s.expect(self.view_balance).to_equal(expected_balance)
      s.expect(self.view_statement).to_equal(expected_statement)
    })
  })
  setup.then0(
    "the combined view product matches folding each view separately",
    () => {
      @expect.expect(self.combined_view_result).to_equal(
        (self.view_balance, self.view_statement),
      )
    },
  )
  setup.then1("the reactor emits a low balance alert for {int}", (
    amount : Int32,
  ) => {
    @expect.expect(self.reacted_commands).to_equal([SendLowBalanceAlert(amount)])
  })
  setup.then0("the reactor emits no commands", () => {
    @expect.expect(self.reacted_commands).to_equal([])
  })
  setup.then1(
    "the combined reactor emits low balance alert followed by audit entry for {int}",
    (amount : Int32) => {
      @expect.expect(self.reacted_commands).to_equal([
        SendLowBalanceAlert(amount),
        RecordAuditEntry("withdraw:\{amount}"),
      ])
    },
  )
}

///|
let decider_view_reactor_feature : String =
  #|Feature: Pure Decider, View, and Reactor primitives
  #|
  #|  Scenario: Decider accepts a command and emits events
  #|    Given a fresh bank account decider
  #|    When the account receives an open command with balance 100
  #|    Then the emitted events contain an opened account with balance 100
  #|    Given an account opened with balance 100
  #|    When the account receives a deposit command for 50
  #|    Then the emitted events contain a deposit of 50
  #|
  #|  Scenario: Decider rejects an invalid command with a domain rejection
  #|    Given an account opened with balance 100
  #|    When the account receives a withdraw command for 250
  #|    Then the command is rejected for insufficient funds
  #|
  #|  Scenario: Decider reports terminal state
  #|    Given an account opened with balance 100
  #|    Then the open state is not terminal and the closed state is terminal
  #|
  #|  Scenario: Idempotent command produces empty event list
  #|    Given the account has already been closed with balance 100
  #|    When the account receives a close command
  #|    Then the outcome is an accepted empty event list leaving state unchanged
  #|
  #|  Scenario: Folding an empty event history returns initial state
  #|    Given a fresh bank account decider
  #|    When an empty history is folded by the decider
  #|    Then the folded state equals the decider initial state
  #|
  #|  Scenario: Folding concatenated histories is associative
  #|    Given a first event history with opening 100 and deposit 50
  #|    And a second event history withdrawing 30
  #|    Then folding the concatenated histories equals folding sequentially
  #|
  #|  Scenario: Deciding from history evaluates against folded state
  #|    Given a first event history with opening 100 and deposit 50
  #|    When deciding a deposit of 25 from the recorded history
  #|    Then the decide_from result matches deciding deposit 25 against folded state
  #|
  #|  Scenario: Mapping with identity preserves Decider behavior
  #|    Given a first event history with opening 100 and deposit 50
  #|    Then identity mapping combinators preserve folded state and deposit 25 decision
  #|
  #|  Scenario: Combining two Deciders routes commands and evolves product state
  #|    Given a combined account and alert policy decider
  #|    When a left deposit command for 75 is decided on the combined decider
  #|    Then the combined decider emits left deposit 75, preserves policy state, and requires both slices terminal
  #|
  #|  Scenario: View folds events deterministically
  #|    Given a first event history with opening 100 and deposit 50
  #|    When the balance and statement views fold the account history
  #|    Then the folded view balance is 150 and statement is "open:100->dep:50"
  #|
  #|  Scenario: Combining two Views folds both read models in one pass
  #|    Given a first event history with opening 100 and deposit 50
  #|    When the balance and statement views fold the account history
  #|    Then the combined view product matches folding each view separately
  #|
  #|  Scenario: Reactor emits zero or more follow-up commands for an event
  #|    Given a fresh bank account decider
  #|    When the low balance reactor observes a withdrawal of 150
  #|    Then the reactor emits a low balance alert for 150
  #|    When the low balance reactor observes a withdrawal of 25
  #|    Then the reactor emits no commands
  #|
  #|  Scenario: Combining two Reactors concatenates emitted commands
  #|    Given a fresh bank account decider
  #|    When the combined low balance and audit reactor observes a withdrawal of 150
  #|    Then the combined reactor emits low balance alert followed by audit entry for 150
  #|

///|
test "acceptance: Decider, View, and Reactor Gherkin specification" {
  let options = @moonspec.RunOptions([
    @moonspec.FeatureSource::Text(
      "decider_view_reactor.feature", decider_view_reactor_feature,
    ),
  ])
  let result = @moonspec.run_sync(() => DeciderViewReactorWorld::new(), options)
  @expect.expect_all(s => {
    s.expect(result.parse_errors.length()).to_equal(0)
    s.expect(result.summary.total_scenarios).to_equal(13)
    s.expect(result.summary.passed).to_equal(13)
    s.expect(result.summary.failed).to_equal(0)
    s.expect(result.summary.undefined).to_equal(0)
    s.expect(result.summary.skipped).to_equal(0)
  })
  @moonspec.run_or_fail_sync(() => DeciderViewReactorWorld::new(), options)
}
