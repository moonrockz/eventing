# moonrockz/eventing/testing

Zero-dependency pure BDD Given-When-Then `Decider` specification helpers and deterministic test
doubles (`FakeClock`, `SequentialIdGenerator`, `run_async_now`) for `moonrockz/eventing`.

## Pure BDD Given-When-Then specifications

```mbt check
///|
enum AccountCmd {
  Open(Int32)
  Deposit(Int32)
  Close
}

///|
#derive(Eq, Debug)
enum AccountEvent {
  Opened(Int32)
  Deposited(Int32)
  Closed
}

///|
#derive(Eq, Debug)
enum AccountState {
  Unopened
  Open(Int32)
  Closed(Int32)
}

///|
#derive(Eq, Debug)
enum AccountRejection {
  NotOpen
  NonPositive
}

///|
test "given-when-then verifies emitted events, no-ops, and rejections" {
  let decider : @eventing.Decider[
    AccountCmd,
    AccountState,
    AccountEvent,
    AccountRejection,
  ] = @eventing.Decider(
    initial=Unopened,
    decide=(cmd, state) => {
      match (cmd, state) {
        (Open(n), Unopened) =>
          if n < 0 {
            Err(NonPositive)
          } else {
            Ok([Opened(n)])
          }
        (Deposit(n), Open(_)) =>
          if n <= 0 {
            Err(NonPositive)
          } else {
            Ok([Deposited(n)])
          }
        (Close, Open(_)) => Ok([Closed])
        (Close, Closed(_)) => Ok([])
        _ => Err(NotOpen)
      }
    },
    evolve=(state, event) => {
      match (state, event) {
        (Unopened, Opened(n)) => Open(n)
        (Open(b), Deposited(n)) => Open(b + n)
        (Open(b), Closed) => Closed(b)
        (s, _) => s
      }
    },
  )
  @testing.given(decider, []).when(Open(100)).then_events([Opened(100)])

  let deposit = @testing.given(decider, [Opened(100)]).when(Deposit(50))
  deposit.then_events([Deposited(50)])
  assert_eq(deposit.state_before(), Open(100))
  assert_eq(deposit.state_after(), Open(150))

  @testing.given(decider, [Opened(100), Closed]).when(Close).then_no_events()

  @testing.given(decider, []).when(Deposit(10)).then_rejected(NotOpen)
}
```

## Deterministic clock and sequential IDs

```mbt check
///|
test "FakeClock and SequentialIdGenerator are deterministic" {
  let fake = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let clock = fake.clock()
  assert_eq(clock.now(), @eventing.Timestamp(1_000L))
  fake.advance(250L)
  assert_eq(clock.now(), @eventing.Timestamp(1_250L))

  let seq = @testing.SequentialIdGenerator(prefix="acct")
  let ids = seq.id_generator()
  assert_eq(ids.next(), @eventing.EventId("acct-1"))
  assert_eq(ids.next(), @eventing.EventId("acct-2"))
}
```
