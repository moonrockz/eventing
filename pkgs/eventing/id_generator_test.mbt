///|
test "IdGenerator reads strictly from its supplied EventId generator function" {
  let fixed_id = @eventing.EventId("evt-fixed")
  let fixed_gen = @eventing.IdGenerator::fixed(fixed_id)
  assert_eq(fixed_gen.next(), fixed_id)
  assert_eq(fixed_gen.next(), fixed_id)
  let make_deterministic_pair = () => {
    let mut seq = 0
    let gen = @eventing.IdGenerator(() => {
      seq += 1
      @eventing.EventId("evt-\{seq}") catch {
        _ => fixed_id
      }
    })
    let mut millis = 1_000L
    let clock = @eventing.Clock(() => {
      let ts = @eventing.Timestamp(millis) catch {
        _ => @eventing.Timestamp::zero()
      }
      millis += 250L
      ts
    })
    (clock, gen)
  }
  let (clock_a, gen_a) = make_deterministic_pair()
  let (clock_b, gen_b) = make_deterministic_pair()
  let run_a = [
    (clock_a.now(), gen_a.next()),
    (clock_a.now(), gen_a.next()),
    (clock_a.now(), gen_a.next()),
  ]
  let run_b = [
    (clock_b.now(), gen_b.next()),
    (clock_b.now(), gen_b.next()),
    (clock_b.now(), gen_b.next()),
  ]
  assert_eq(run_a, run_b)
  assert_eq(run_a[0], (@eventing.Timestamp(1_000L), @eventing.EventId("evt-1")))
  assert_eq(run_a[1], (@eventing.Timestamp(1_250L), @eventing.EventId("evt-2")))
  assert_eq(run_a[2], (@eventing.Timestamp(1_500L), @eventing.EventId("evt-3")))
}
