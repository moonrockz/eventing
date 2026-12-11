package io.github.moonrockz.eventing.postgres

import java.io.{BufferedReader, InputStreamReader}
import java.util.concurrent.TimeUnit

final case class RunningPgContainer(
    containerId: Option[String],
    config: PgConnectionConfig
):
  def stop(): Unit =
    containerId.foreach { cid =>
      try
        val p = new ProcessBuilder("docker", "rm", "-f", cid).redirectErrorStream(true).start()
        val _ = p.waitFor(15, TimeUnit.SECONDS)
      catch case _: Throwable => ()
    }

object PgDockerHelper:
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
      "pg-docker-stderr"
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

  def startOrConnect(): Either[String, RunningPgContainer] =
    val envHost = Option(System.getenv("EVENTING_PG_HOST")).filter(_.nonEmpty)
    envHost match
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
          .map(e => s"invalid env PG config: $e")
          .map(cfg => RunningPgContainer(None, cfg))
      case None =>
        val (infoCode, infoOut) =
          try runCmd("docker", "info", "--format", "{{.ServerVersion}}")
          catch case err: Throwable => (-1, Option(err.getMessage).getOrElse("docker not found"))
        if infoCode != 0 then Left(s"Docker Engine unavailable: $infoOut")
        else
          val (runCode, runOut, runErr) = runCmdSplit(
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
          if runCode != 0 || cid.isEmpty then
            Left(s"failed to start postgres container: $runErr $runOut".trim)
          else
            val (portCode, portOut) = runCmd("docker", "port", cid, "5432/tcp")
            val portOpt =
              if portCode == 0 then
                portOut
                  .split("\n")
                  .headOption
                  .flatMap(_.split(":").lastOption)
                  .flatMap(_.trim.toIntOption)
              else None
            portOpt match
              case None =>
                val _ = runCmd("docker", "rm", "-f", cid)
                Left(s"failed to inspect mapped postgres port: $portOut")
              case Some(port) =>
                var ready = false
                var attempts = 0
                while !ready && attempts < 120 do
                  val (rc, _) = runCmd(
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
                  if rc == 0 then ready = true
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
                  Right(RunningPgContainer(Some(cid), cfg))
