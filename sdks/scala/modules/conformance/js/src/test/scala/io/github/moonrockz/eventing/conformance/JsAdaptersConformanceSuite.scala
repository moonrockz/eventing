package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.indexeddb.*
import io.github.moonrockz.eventing.jsonl.*
import io.github.moonrockz.eventing.sqlite.*

import scala.concurrent.{ExecutionContext, Future}
import scala.scalajs.js
import scala.scalajs.js.annotation.JSImport

@js.native
@JSImport("fake-indexeddb", "IDBFactory")
private class FakeIdbFactory extends js.Object

@js.native
@JSImport("fake-indexeddb", "IDBKeyRange")
private object FakeIdbKeyRange extends js.Object

@js.native
@JSImport("node:fs", JSImport.Namespace)
private object ConfNodeFs extends js.Object:
  def mkdtempSync(prefix: String): String = js.native
  def rmSync(path: String, options: js.Dynamic): Unit = js.native

@js.native
@JSImport("node:os", JSImport.Namespace)
private object ConfNodeOs extends js.Object:
  def tmpdir(): String = js.native

@js.native
@JSImport("node:path", JSImport.Namespace)
private object ConfNodePath extends js.Object:
  def join(paths: String*): String = js.native

class JsAdaptersConformanceSuite extends StoreConformanceSuite:
  private var idbCounter = 0

  registerStoreHarness(new StoreHarness:
    override val name: String = "IndexedDbEventStore"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      idbCounter += 1
      val env = IdbEnvironment.custom(new FakeIdbFactory(), FakeIdbKeyRange)
      val cfg = IndexedDbConfig(
        IndexedDbName(s"scala-conf-idb-$idbCounter").toOption.get,
        clock = Clock.fixed(fixedTimestamp)
      ).toOption.get
      IndexedDbStore.open(cfg, env).map { res =>
        val store = res.fold(e => fail(s"IndexedDbStore.open failed: $e"), identity)
        StoreContext(
          events = store.eventStore,
          checkpoints = store.checkpointStore,
          snapshots = store.snapshotStore,
          close = () => Future.successful(store.close())
        )
      })

  private def jsonlHarness(label: String, layout: JsonlLayout): StoreHarness = new StoreHarness:
    override val name: String = s"JsonlEventStore($label)"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      val dir =
        ConfNodeFs.mkdtempSync(ConfNodePath.join(ConfNodeOs.tmpdir(), s"scala-conf-jsonl-$label-"))
      val cfg = JsonlConfig
        .directory(
          JsonlRootDir(dir).toOption.get,
          clock = Clock.fixed(fixedTimestamp),
          layout = layout
        )
        .withSyncPolicy(SyncPolicy.NoSync)
      JsonlStore.open(cfg).map { res =>
        val store = res.fold(e => fail(s"JsonlStore.open failed: $e"), identity)
        StoreContext(
          events = store.eventStore,
          checkpoints = store.checkpointStore,
          snapshots = store.snapshotStore,
          close = () =>
            store.close().andThen { case _ =>
              ConfNodeFs.rmSync(dir, js.Dynamic.literal(recursive = true, force = true))
            }
        )
      }

  registerStoreHarness(jsonlHarness("SingleLog", JsonlLayout.SingleLog))
  registerStoreHarness(jsonlHarness("PerStream", JsonlLayout.PerStream))

  registerStoreHarness(new StoreHarness:
    override val name: String = "SqliteEventStore(JS-Memory)"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      SqliteDatabase.open(SqliteConfig.inMemory(clock = Clock.fixed(fixedTimestamp))).map { res =>
        val db = res.fold(e => fail(s"SqliteDatabase.open failed: $e"), identity)
        StoreContext(
          events = db.eventStore,
          checkpoints = db.checkpointStore,
          snapshots = db.snapshotStore,
          close = () => db.close()
        )
      })
