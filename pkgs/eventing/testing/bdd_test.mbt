///|
priv enum BddBankCmd {
  OpenAccount(Int32)
  Deposit(Int32)
  Withdraw(Int32)
  CloseAccount
}

///|
#derive(Eq, Debug)
priv enum BddBankEvent {
  AccountOpened(Int32)
  MoneyDeposited(Int32)
  MoneyWithdrawn(Int32)
  AccountClosed
}

///|
#derive(Eq, Debug)
priv enum BddBankState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
priv enum BddBankRejection {
  AlreadyOpen
  NotOpen
  NonPositiveAmount
  InsufficientFunds(balance~ : Int32, requested~ : Int32)
}

///|
fn bdd_bank_decider() -> @eventing.Decider[
  BddBankCmd,
  BddBankState,
  BddBankEvent,
  BddBankRejection,
] {
  @eventing.Decider(
    initial=BddBankState::Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (OpenAccount(amount), Unopened) =>
          if amount < 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([AccountOpened(amount)])
          }
        (OpenAccount(_), _) => Err(AlreadyOpen)
        (Deposit(amount), Open(_)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else {
            Ok([MoneyDeposited(amount)])
          }
        (Deposit(_), _) => Err(NotOpen)
        (Withdraw(amount), Open(balance)) =>
          if amount <= 0 {
            Err(NonPositiveAmount)
          } else if amount > balance {
            Err(InsufficientFunds(balance~, requested=amount))
          } else {
            Ok([MoneyWithdrawn(amount)])
          }
        (Withdraw(_), _) => Err(NotOpen)
        (CloseAccount, Open(_)) => Ok([AccountClosed])
        (CloseAccount, Closed(_)) => Ok([])
        (CloseAccount, Unopened) => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, AccountOpened(amount)) => Open(amount)
        (Open(balance), MoneyDeposited(amount)) => Open(balance + amount)
        (Open(balance), MoneyWithdrawn(amount)) => Open(balance - amount)
        (Open(balance), AccountClosed) => Closed(balance)
        (current, _) => current
      }
    },
    is_terminal=state => state is Closed(_),
  )
}

///|
test "BDD given-when-then_events passes on matching events and exposes before/after states" {
  let decider = bdd_bank_decider()
  let opened = @testing.given(decider, []).when(OpenAccount(100))
  opened.then_events([AccountOpened(100)])
  assert_eq(opened.state_before(), Unopened)
  assert_eq(opened.state_after(), Open(100))

  let ctx = @testing.given(decider, [AccountOpened(100)])
  assert_eq(ctx.history(), [AccountOpened(100)])
  assert_eq(ctx.state(), Open(100))

  let deposit_res = ctx.when(Deposit(50))
  deposit_res.then_events([MoneyDeposited(50)])
  assert_eq(deposit_res.state_before(), Open(100))
  assert_eq(deposit_res.state_after(), Open(150))
  assert_eq(deposit_res.outcome(), Ok([MoneyDeposited(50)]))
  assert_eq(deposit_res.emitted_events(), Some([MoneyDeposited(50)]))
  assert_eq(deposit_res.rejection(), None)
  assert_false(deposit_res.is_terminal())

  // Reusing the same immutable GivenContext is unaffected by earlier .when calls.
  let close_res = ctx.when(CloseAccount)
  close_res.then_events([AccountClosed])
  assert_eq(close_res.state_before(), Open(100))
  assert_eq(close_res.state_after(), Closed(100))
  assert_true(close_res.is_terminal())
}

///|
test "BDD then_no_events passes for accepted Ok([]) and fails on events or rejections" {
  let decider = bdd_bank_decider()
  let noop = @testing.given(decider, [AccountOpened(100), AccountClosed]).when(
    CloseAccount,
  )
  noop.then_no_events()
  noop.then_events([])
  assert_eq(noop.state_before(), Closed(100))
  assert_eq(noop.state_after(), Closed(100))
  assert_eq(noop.emitted_events(), Some([]))
  assert_eq(noop.rejection(), None)
  assert_true(noop.is_terminal())

  // Non-empty Ok(events) fails with UnexpectedEvents.
  let emitted = @testing.given(decider, [AccountOpened(100)]).when(Deposit(25))
  try emitted.then_no_events() catch {
    @testing.BddAssertionError::UnexpectedEvents(actual~) =>
      assert_true(actual.contains("MoneyDeposited(25)"))
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected UnexpectedEvents")
  }

  // Rejection fails with UnexpectedRejection (not confused with no-op).
  let rejected = @testing.given(decider, []).when(CloseAccount)
  try rejected.then_no_events() catch {
    @testing.BddAssertionError::UnexpectedRejection(expected="[]", actual~) =>
      assert_true(actual.contains("NotOpen"))
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected UnexpectedRejection")
  }
}

///|
test "BDD then_rejected verifies exact typed rejection and fails with diagnostics otherwise" {
  let decider = bdd_bank_decider()
  let overdraft = @testing.given(decider, [AccountOpened(100)]).when(
    Withdraw(150),
  )
  overdraft.then_rejected(InsufficientFunds(balance=100, requested=150))
  assert_eq(overdraft.state_before(), Open(100))
  assert_eq(overdraft.state_after(), Open(100))
  assert_eq(overdraft.emitted_events(), None)
  assert_eq(
    overdraft.rejection(),
    Some(InsufficientFunds(balance=100, requested=150)),
  )

  // Different rejection fails with RejectionMismatch showing both expected and actual.
  try overdraft.then_rejected(NonPositiveAmount) catch {
    @testing.BddAssertionError::RejectionMismatch(expected~, actual~) => {
      assert_true(expected.contains("NonPositiveAmount"))
      assert_true(actual.contains("InsufficientFunds"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected RejectionMismatch")
  }

  // Accepted command fails with ExpectedRejection showing both expected and actual.
  let ok_res = @testing.given(decider, [AccountOpened(100)]).when(Deposit(10))
  try ok_res.then_rejected(NotOpen) catch {
    @testing.BddAssertionError::ExpectedRejection(expected~, actual~) => {
      assert_true(expected.contains("NotOpen"))
      assert_true(actual.contains("MoneyDeposited(10)"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected ExpectedRejection")
  }
}

///|
test "BDD then_events fails with EventsMismatch or UnexpectedRejection with diagnostics" {
  let decider = bdd_bank_decider()
  let res = @testing.given(decider, [AccountOpened(100)]).when(Deposit(50))
  try res.then_events([MoneyDeposited(75)]) catch {
    @testing.BddAssertionError::EventsMismatch(expected~, actual~) => {
      assert_true(expected.contains("MoneyDeposited(75)"))
      assert_true(actual.contains("MoneyDeposited(50)"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected EventsMismatch")
  }

  let rejected = @testing.given(decider, []).when(Deposit(50))
  try rejected.then_events([MoneyDeposited(50)]) catch {
    @testing.BddAssertionError::UnexpectedRejection(expected~, actual~) => {
      assert_true(expected.contains("MoneyDeposited(50)"))
      assert_true(actual.contains("NotOpen"))
    }
    err => fail("unexpected error: \{Repr(err)}")
  } noraise {
    _ => fail("expected UnexpectedRejection")
  }
}
