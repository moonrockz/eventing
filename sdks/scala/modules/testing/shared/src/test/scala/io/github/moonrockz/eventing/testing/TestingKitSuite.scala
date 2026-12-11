package io.github.moonrockz.eventing.testing

import io.github.moonrockz.eventing.{Decider, Timestamp}
import munit.FunSuite

class TestingKitSuite extends FunSuite:
  private val counterDecider: Decider[Int, Int, Int, String] = Decider(
    initial = 0,
    decide = (delta, state) =>
      if delta == 0 then Right(Vector.empty)
      else if state + delta < 0 then Left("negative")
      else Right(Vector(delta)),
    evolve = _ + _,
    isTerminal = _ >= 100
  )

  test(
    "BDD given/when/thenEvents, thenNoEvents, and thenRejected report matches and typed errors"
  ) {
    assertEquals(Bdd.`given`(counterDecider, Seq(10)).when(5).thenEvents(Seq(5)), Right(()))
    assertEquals(Bdd.givenHistory(counterDecider, Seq(10)).when(0).thenNoEvents, Right(()))
    assertEquals(
      Bdd.givenHistory(counterDecider, Seq(10)).when(-20).thenRejected("negative"),
      Right(())
    )

    assert(
      Bdd
        .givenHistory(counterDecider, Seq(10))
        .when(5)
        .thenEvents(Seq(9))
        .left
        .exists(_.isInstanceOf[BddAssertionError.EventsMismatch])
    )
    assert(
      Bdd
        .givenHistory(counterDecider, Seq(10))
        .when(5)
        .thenNoEvents
        .left
        .exists(_.isInstanceOf[BddAssertionError.UnexpectedEvents])
    )
    assert(
      Bdd
        .givenHistory(counterDecider, Seq(10))
        .when(-20)
        .thenEvents(Seq(1))
        .left
        .exists(_.isInstanceOf[BddAssertionError.UnexpectedRejection])
    )
    assert(
      Bdd
        .givenHistory(counterDecider, Seq(10))
        .when(5)
        .thenRejected("negative")
        .left
        .exists(_.isInstanceOf[BddAssertionError.ExpectedRejection])
    )
    assert(
      Bdd
        .givenHistory(counterDecider, Seq(10))
        .when(-20)
        .thenRejected("other")
        .left
        .exists(_.isInstanceOf[BddAssertionError.RejectionMismatch])
    )
    assertEquals(Bdd.givenHistory(counterDecider, Seq(95)).when(5).isTerminal, true)
  }

  test("FakeClock advances deterministically and reports NegativeDelta and Overflow") {
    val fc = new FakeClock(Timestamp(100L).toOption.get)
    assertEquals(fc.now.epochMillis, 100L)
    assertEquals(fc.advance(50L), Right(()))
    assertEquals(fc.clock.now().epochMillis, 150L)
    assertEquals(fc.advance(-1L), Left(FakeClockError.NegativeDelta(-1L)))
    assertEquals(
      fc.advance(Long.MaxValue),
      Left(FakeClockError.Overflow(150L, Long.MaxValue))
    )
  }

  test("SequentialIdGenerator validates prefixes and generates sequential EventIds") {
    assertEquals(SequentialIdGenerator(""), Left(SequentialIdGeneratorError.EmptyPrefix("")))
    assertEquals(
      SequentialIdGenerator("\u00A0evt"),
      Left(SequentialIdGeneratorError.SurroundingWhitespace("\u00A0evt"))
    )
    assertEquals(
      SequentialIdGenerator("e\u0000t"),
      Left(SequentialIdGeneratorError.ControlCharacter("e\u0000t"))
    )
    val bad237 = "a" * 237
    assertEquals(
      SequentialIdGenerator(bad237),
      Left(SequentialIdGeneratorError.PrefixTooLong(bad237, 236, 237))
    )
    val ok236 = "a" * 236
    assert(SequentialIdGenerator(ok236).isRight)

    val gen = SequentialIdGenerator.default
    assertEquals(gen.next().asString, "evt-1")
    assertEquals(gen.idGenerator.next().asString, "evt-2")
    assertEquals(gen.generatedCount, 2L)
  }
