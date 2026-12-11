# `eventing-testing`

Cross-compiled Scala 3 (`JVM`, `Scala.js`, `Scala Native`) Given-When-Then BDD specification kit and deterministic test doubles for `io.github.moonrockz.eventing`.

## Dependency

```scala
libraryDependencies += "io.github.moonrockz.eventing" %%% "eventing-testing" % "0.5.0" % Test
```

Depends only on `eventing-core`.

## Highlights

- `Bdd.givenHistory(decider, history).when(command)` (and ``Bdd.`given`(decider, history)``) with `thenEvents`, `thenNoEvents`, and `thenRejected` returning `Either[BddAssertionError, Unit]`.
- `FakeClock` with explicit `advance(millis): Either[FakeClockError, Unit]` and `.clock`.
- `SequentialIdGenerator` with validated prefixes (`Either[SequentialIdGeneratorError, SequentialIdGenerator]`) and `.idGenerator`.
