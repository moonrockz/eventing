package io.github.moonrockz.eventing.runtime

import java.nio.file.{Files, Path, Paths, StandardCopyOption}
import java.security.MessageDigest
import java.util.Locale

object NativeLibraryLoader:
  final val LibProp: String = "eventing.native.lib"
  final val LibEnv: String = "EVENTING_NATIVE_LIB"
  final val TmpDirProp: String = "eventing.native.tmpdir"
  final val TmpDirEnv: String = "EVENTING_NATIVE_TMPDIR"

  final case class PlatformTarget(osArch: String, fileName: String) derives CanEqual

  def detectPlatform(): Either[NativeRuntimeError, PlatformTarget] =
    val osName = System.getProperty("os.name", "").toLowerCase(Locale.ROOT)
    val osArch = System.getProperty("os.arch", "").toLowerCase(Locale.ROOT)
    val normArch = osArch match
      case "amd64" | "x86_64" => "x86_64"
      case "aarch64" | "arm64" => "aarch64"
      case other => other
    if osName.contains("linux") then
      Right(PlatformTarget(s"linux-$normArch", "libeventing_native.so"))
    else if osName.contains("mac") || osName.contains("darwin") then
      Right(PlatformTarget(s"osx-$normArch", "libeventing_native.dylib"))
    else if osName.contains("win") then
      Right(PlatformTarget(s"windows-$normArch", "eventing_native.dll"))
    else Left(NativeRuntimeError.LibraryLoadError(s"unsupported OS/arch: $osName / $osArch"))

  def resolveLibraryPath(
      explicitLibOverride: Option[String] = None,
      explicitTmpDirOverride: Option[String] = None,
      classLoader: ClassLoader = classOf[NativeBridgeSession].getClassLoader
  ): Either[NativeRuntimeError, Path] =
    val libOverride = explicitLibOverride
      .orElse(Option(System.getProperty(LibProp)).filter(_.nonEmpty))
      .orElse(Option(System.getenv(LibEnv)).filter(_.nonEmpty))

    libOverride match
      case Some(rawPath) =>
        val p = Paths.get(rawPath).toAbsolutePath.normalize()
        if Files.isRegularFile(p) && Files.isReadable(p) then Right(p)
        else
          Left(
            NativeRuntimeError.LibraryLoadError(
              s"configured native library path does not exist or is not readable: $p"
            )
          )
      case None =>
        detectPlatform().flatMap { target =>
          val resourcePath = s"META-INF/native/shared/${target.osArch}/${target.fileName}"
          val stream = Option(classLoader.getResourceAsStream(resourcePath))
          stream match
            case None =>
              Left(
                NativeRuntimeError.LibraryLoadError(
                  s"bundled native library resource '$resourcePath' not found on classpath; set -D$LibProp or $LibEnv"
                )
              )
            case Some(in) =>
              val bytes =
                try in.readAllBytes()
                finally in.close()
              val sha256 = sha256Hex(bytes)
              val tmpRoot = resolveTmpRoot(explicitTmpDirOverride)
              extractContentAddressed(tmpRoot, target.osArch, target.fileName, bytes, sha256)
        }

  private def resolveTmpRoot(explicitOverride: Option[String]): Path =
    val raw = explicitOverride
      .orElse(Option(System.getProperty(TmpDirProp)).filter(_.nonEmpty))
      .orElse(Option(System.getenv(TmpDirEnv)).filter(_.nonEmpty))
      .getOrElse(System.getProperty("java.io.tmpdir", "/tmp"))
    Paths.get(raw).toAbsolutePath.normalize()

  private def extractContentAddressed(
      tmpRoot: Path,
      osArch: String,
      fileName: String,
      bytes: Array[Byte],
      sha256: String
  ): Either[NativeRuntimeError, Path] =
    try
      Files.createDirectories(tmpRoot)
      val dirPrefix = s"eventing-native-$osArch-"
      val targetDir = tmpRoot.resolve(s"$dirPrefix${sha256.take(16)}")
      Files.createDirectories(targetDir)
      val targetFile = targetDir.resolve(fileName)

      // Clean stale version directories best-effort (never fail if locked by another process)
      cleanupStaleDirs(tmpRoot, dirPrefix, targetDir)

      val alreadyValid =
        Files.isRegularFile(targetFile) && sha256Hex(Files.readAllBytes(targetFile)) == sha256
      if !alreadyValid then
        val tmpFile = Files.createTempFile(targetDir, "lib-", ".tmp")
        try
          Files.write(tmpFile, bytes)
          val _ = tmpFile.toFile.setExecutable(true, true)
          try
            Files.move(
              tmpFile,
              targetFile,
              StandardCopyOption.REPLACE_EXISTING,
              StandardCopyOption.ATOMIC_MOVE
            )
          catch
            case _: Throwable =>
              Files.move(tmpFile, targetFile, StandardCopyOption.REPLACE_EXISTING)
        finally
          val _ = Files.deleteIfExists(tmpFile)
      Right(targetFile)
    catch
      case err: Throwable =>
        val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
        Left(
          NativeRuntimeError.LibraryLoadError(
            s"failed to extract native library into $tmpRoot: $msg"
          )
        )

  private def cleanupStaleDirs(tmpRoot: Path, prefix: String, keepDir: Path): Unit =
    try
      val stream = Files.list(tmpRoot)
      try
        val it = stream.iterator()
        while it.hasNext do
          val child = it.next()
          val name = Option(child.getFileName).map(_.toString).getOrElse("")
          if name.startsWith(prefix) && child != keepDir && Files.isDirectory(child) then
            try
              val inner = Files.list(child)
              try
                val iit = inner.iterator()
                while iit.hasNext do Files.deleteIfExists(iit.next())
              finally inner.close()
              Files.deleteIfExists(child)
            catch case _: Throwable => ()
      finally stream.close()
    catch case _: Throwable => ()

  private[runtime] def sha256Hex(bytes: Array[Byte]): String =
    val md = MessageDigest.getInstance("SHA-256")
    val digest = md.digest(bytes)
    val sb = new StringBuilder(digest.length * 2)
    val hex = "0123456789abcdef"
    var i = 0
    while i < digest.length do
      val b = digest(i) & 0xff
      sb.append(hex.charAt(b >>> 4))
      sb.append(hex.charAt(b & 0x0f))
      i += 1
    sb.toString
