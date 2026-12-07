///|
priv enum LedgerEvent {
  Credited(Int32)
  Debited(Int32)
  FeeApplied(Int32)
}

///|
priv enum EnvelopeEvent {
  Ledger(LedgerEvent)
  SystemPing
}

///|
fn balance_view() -> @eventing.View[Int32, LedgerEvent] {
  @eventing.View(initial=0, evolve=(balance, event) => {
    match event {
      Credited(amount) => balance + amount
      Debited(amount) => balance - amount
      FeeApplied(fee) => balance - fee
    }
  })
}

///|
fn trace_view() -> @eventing.View[String, LedgerEvent] {
  @eventing.View(initial="", evolve=(acc, event) => {
    let token = match event {
      Credited(amount) => "+\{amount}"
      Debited(amount) => "-\{amount}"
      FeeApplied(fee) => "f\{fee}"
    }
    if acc.is_empty() {
      token
    } else {
      acc + "," + token
    }
  })
}

///|
test "View folds empty and ordered histories deterministically" {
  let balance = balance_view()
  let trace = trace_view()
  assert_eq(balance.fold([]), 0)
  assert_eq(balance.fold([]), balance.initial())
  assert_eq(balance.evolve(10, Debited(3)), 7)
  let events : ReadOnlyArray[LedgerEvent] = [
    Credited(100),
    Debited(25),
    FeeApplied(5),
    Credited(10),
  ]
  assert_eq(balance.fold(events), 80)
  // Order-sensitive view verifies strict left-to-right application.
  assert_eq(trace.fold(events), "+100,-25,f5,+10")
  let prefix : ReadOnlyArray[LedgerEvent] = [Credited(100), Debited(25)]
  let suffix : ReadOnlyArray[LedgerEvent] = [FeeApplied(5), Credited(10)]
  assert_eq(trace.fold(events), trace.fold_from(trace.fold(prefix), suffix))
}

///|
test "View map_event filters unrelated events and combine folds both views in one pass" {
  let combined = balance_view().combine(trace_view())
  assert_eq(combined.initial(), (0, ""))
  let events : ReadOnlyArray[LedgerEvent] = [
    Credited(50),
    Debited(20),
    FeeApplied(2),
  ]
  assert_eq(
    combined.fold(events),
    (balance_view().fold(events), trace_view().fold(events)),
  )
  let projected = combined.map_event(outer => {
    match outer {
      Ledger(event) => Some(event)
      SystemPing => None
    }
  })
  let envelope_events : ReadOnlyArray[EnvelopeEvent] = [
    SystemPing,
    Ledger(Credited(50)),
    SystemPing,
    Ledger(Debited(20)),
    Ledger(FeeApplied(2)),
    SystemPing,
  ]
  assert_eq(projected.fold(envelope_events), (28, "+50,-20,f2"))
}
