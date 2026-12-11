package io.github.moonrockz.eventing.conformance

import io.github.moonrockz.eventing.*
import io.github.moonrockz.eventing.jsonl.*
import io.github.moonrockz.eventing.postgres.*
import io.github.moonrockz.eventing.sqlite.*

import java.io.{BufferedReader, InputStreamReader}
import java.nio.file.{Files, Path}
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import scala.concurrent.{ExecutionContext, Future}

private object ConformanceFsUtil:
  def deleteRec(path: Path): Unit =
    if Files.exists(path) then
      if Files.isDirectory(path) then
        val s = Files.list(path)
        try
          val it = s.iterator()
          while it.hasNext do deleteRec(it.next())
        finally s.close()
      val _ = Files.deleteIfExists(path)

private object ConformancePgDocker:
  private def runCmd(args: String*): (Int, String) =
    val pb = new ProcessBuilder(args*)
    pb.redirectErrorStream(true)
    val proc = pb.start()
    val sb = new StringBuilder
    val reader = new BufferedReader(new InputStreamReader(proc.getInputStream))
    var line = reader.readLine()
    while line != null do
      if sb.nonEmpty then sb.append('\n')
      sb.append(line)
      line = reader.readLine()
    val _ = proc.waitFor(120, TimeUnit.SECONDS)
    (proc.exitValue(), sb.toString.trim)

  private def runCmdSplit(args: String*): (Int, String, String) =
    val pb = new ProcessBuilder(args*)
    val proc = pb.start()
    val outSb = new StringBuilder
    val errSb = new StringBuilder
    val errThread = new Thread(
      () => {
        val errReader = new BufferedReader(new InputStreamReader(proc.getErrorStream))
        var l = errReader.readLine()
        while l != null do
          if errSb.nonEmpty then errSb.append('\n')
          errSb.append(l)
          l = errReader.readLine()
      },
      "conformance-pg-docker-stderr"
    )
    errThread.setDaemon(true)
    errThread.start()
    val outReader = new BufferedReader(new InputStreamReader(proc.getInputStream))
    var line = outReader.readLine()
    while line != null do
      if outSb.nonEmpty then outSb.append('\n')
      outSb.append(line)
      line = outReader.readLine()
    val _ = proc.waitFor(120, TimeUnit.SECONDS)
    errThread.join(5000L)
    (proc.exitValue(), outSb.toString.trim, errSb.toString.trim)

  def requireDocker: Boolean =
    val raw = Option(System.getenv("EVENTING_REQUIRE_DOCKER")).getOrElse("").trim.toLowerCase
    raw == "true" || raw == "1"

  def startOrConnect(): Either[String, (Option[String], PgConnectionConfig)] =
    Option(System.getenv("EVENTING_PG_HOST")).filter(_.nonEmpty) match
      case Some(host) =>
        val port = Option(System.getenv("EVENTING_PG_PORT")).flatMap(_.toIntOption).getOrElse(5432)
        val user =
          Option(System.getenv("EVENTING_PG_USER")).filter(_.nonEmpty).getOrElse("eventing")
        val pass = Option(System.getenv("EVENTING_PG_PASSWORD")).getOrElse("eventing")
        val db =
          Option(System.getenv("EVENTING_PG_DATABASE")).filter(_.nonEmpty).getOrElse("eventing")
        PgConnectionConfig(
          host = host,
          port = port,
          user = user,
          password = pass,
          database = db
        ).left
          .map(e => s"invalid PG env config: $e")
          .map(cfg => (None, cfg))
      case None =>
        val (code, out) =
          try runCmd("docker", "info", "--format", "{{.ServerVersion}}")
          catch case err: Throwable => (-1, Option(err.getMessage).getOrElse("docker not found"))
        if code != 0 then Left(s"Docker Engine unavailable: $out")
        else
          val (rc, runOut, runErr) = runCmdSplit(
            "docker",
            "run",
            "-d",
            "--rm",
            "-p",
            "127.0.0.1::5432",
            "-e",
            "POSTGRES_USER=eventing",
            "-e",
            "POSTGRES_PASSWORD=eventing",
            "-e",
            "POSTGRES_DB=eventing",
            "postgres:17-alpine"
          )
          val cid = runOut.split("\n").map(_.trim).filter(_.nonEmpty).lastOption.getOrElse("")
          if rc != 0 || cid.isEmpty then
            Left(s"failed to start postgres container: $runErr $runOut".trim)
          else
            val (pc, po) = runCmd("docker", "port", cid, "5432/tcp")
            val portOpt =
              if pc == 0 then
                po.split("\n")
                  .headOption
                  .flatMap(_.split(":").lastOption)
                  .flatMap(_.trim.toIntOption)
              else None
            portOpt match
              case None =>
                val _ = runCmd("docker", "rm", "-f", cid)
                Left(s"failed to inspect postgres port: $po")
              case Some(port) =>
                var ready = false
                var attempts = 0
                while !ready && attempts < 120 do
                  val (r, _) = runCmd(
                    "docker",
                    "exec",
                    "-e",
                    "PGPASSWORD=eventing",
                    cid,
                    "psql",
                    "-h",
                    "127.0.0.1",
                    "-p",
                    "5432",
                    "-U",
                    "eventing",
                    "-d",
                    "eventing",
                    "-tAc",
                    "SELECT 1"
                  )
                  if r == 0 then ready = true
                  else
                    Thread.sleep(250L)
                    attempts += 1
                if !ready then
                  val _ = runCmd("docker", "rm", "-f", cid)
                  Left("postgres container did not become ready in 30s")
                else
                  val cfg = PgConnectionConfig(
                    host = "127.0.0.1",
                    port = port,
                    user = "eventing",
                    password = "eventing",
                    database = "eventing"
                  ).toOption.get
                  Right((Some(cid), cfg))

  def stop(cidOpt: Option[String]): Unit =
    cidOpt.foreach { cid =>
      try
        val _ = runCmd("docker", "rm", "-f", cid)
      catch case _: Throwable => ()
    }

class NativeAdaptersConformanceSuite extends StoreConformanceSuite:
  private val pgSchemaSeq = new AtomicInteger(1)
  @volatile private var pgContainerId: Option[String] = None
  @volatile private var pgConfig: Option[PgConnectionConfig] = None
  @volatile private var pgUnavailableReason: Option[String] = None

  override def beforeAll(): Unit =
    ConformancePgDocker.startOrConnect() match
      case Right((cid, cfg)) =>
        pgContainerId = cid
        pgConfig = Some(cfg)
      case Left(reason) =>
        if ConformancePgDocker.requireDocker then
          fail(s"EVENTING_REQUIRE_DOCKER=true but PostgreSQL Docker container unavailable: $reason")
        else
          println(s"[SKIP] PgEventStore conformance skipped locally ($reason)")
          pgUnavailableReason = Some(reason)

  override def afterAll(): Unit =
    ConformancePgDocker.stop(pgContainerId)
    pgContainerId = None
    pgConfig = None

  private def jsonlHarness(label: String, layout: JsonlLayout): StoreHarness = new StoreHarness:
    override val name: String = s"JsonlEventStore($label)"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      val dir = Files.createTempDirectory(s"scala-conf-jsonl-$label-")
      val cfg = JsonlConfig
        .directory(
          JsonlRootDir(dir.toString).toOption.get,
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
          close = () => store.close().andThen { case _ => ConformanceFsUtil.deleteRec(dir) }
        )
      }

  registerStoreHarness(jsonlHarness("SingleLog", JsonlLayout.SingleLog))
  registerStoreHarness(jsonlHarness("PerStream", JsonlLayout.PerStream))

  registerStoreHarness(new StoreHarness:
    override val name: String = "SqliteEventStore(Memory)"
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

  registerStoreHarness(new StoreHarness:
    override val name: String = "SqliteEventStore(File-WAL)"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      val dir = Files.createTempDirectory("scala-conf-sqlite-wal-")
      val path = SqliteFilePath(dir.resolve("store.db").toString).toOption.get
      val cfg = SqliteConfig.file(
        path,
        clock = Clock.fixed(fixedTimestamp),
        journalMode = Some(FileJournalMode.Wal)
      )
      SqliteDatabase.open(cfg).map { res =>
        val db = res.fold(e => fail(s"SqliteDatabase.open(File) failed: $e"), identity)
        StoreContext(
          events = db.eventStore,
          checkpoints = db.checkpointStore,
          snapshots = db.snapshotStore,
          close = () => db.close().andThen { case _ => ConformanceFsUtil.deleteRec(dir) }
        )
      })

  registerStoreHarness(new StoreHarness:
    override val name: String = "PgEventStore(Docker)"
    override def create(fixedTimestamp: Timestamp)(using ExecutionContext): Future[StoreContext] =
      pgConfig match
        case None =>
          assume(
            false,
            s"Skipping PgEventStore conformance: ${pgUnavailableReason.getOrElse("Docker unavailable")}"
          )
          Future.failed(new IllegalStateException("unreachable"))
        case Some(conn) =>
          val schema = PgSchemaName(s"conf_pg_${pgSchemaSeq.getAndIncrement()}").toOption.get
          val cfg = PgStoreConfig(clock = Clock.fixed(fixedTimestamp), schema = schema)
          for
            poolRes <- PgPool.open(conn)
            pool = poolRes.fold(e => fail(s"PgPool.open failed: $e"), identity)
            boot <- PgSchemaBootstrap.ensureSchema(pool, cfg)
            _ = boot.fold(e => fail(s"PgSchemaBootstrap failed: $e"), identity)
            storeRes <- PgEventStore.open(pool, cfg)
            store = storeRes.fold(e => fail(s"PgEventStore.open failed: $e"), identity)
          yield StoreContext(
            events = store,
            checkpoints = store.checkpointStore,
            snapshots = store.snapshotStore,
            close = () => pool.close()
          ))
