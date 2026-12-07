# moonrockz/eventing/testing

Zero-dependency test doubles and pure BDD specification helpers for `moonrockz/eventing`.

## Deterministic clock

```mbt check
///|
test "FakeClock advances only when stepped" {
  let fake = @testing.FakeClock(initial=@eventing.Timestamp(1_000L))
  let clock = fake.clock()
  assert_eq(clock.now(), @eventing.Timestamp(1_000L))
  fake.advance(250L)
  assert_eq(clock.now(), @eventing.Timestamp(1_250L))
}
```
