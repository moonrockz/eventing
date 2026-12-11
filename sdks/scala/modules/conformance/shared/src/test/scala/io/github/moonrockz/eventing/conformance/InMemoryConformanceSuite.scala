package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*

import scala.concurrent.{ExecutionContext, Future}

class InMemoryConformanceSuite extends StoreConformanceSuite:
  registerStoreHarness(new StoreHarness:
    override val name: String = "InMemoryEventStore"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      Future.successful(
        StoreContext(
          events = new InMemoryEventStore(Clock.fixed(fixedTimestamp)),
          checkpoints = new InMemoryCheckpointStore(),
          snapshots = new InMemorySnapshotStore(),
          close = () => Future.unit
        )
      ))
