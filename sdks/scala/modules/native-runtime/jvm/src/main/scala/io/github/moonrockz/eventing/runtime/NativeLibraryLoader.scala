package io.github.moonrockz.eventing.runtime

import java.nio.file.{Files, LinkOption, Path, Paths, StandardCopyOption}
import java.nio.file.attribute.PosixFilePermissions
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

  private def sanitizedUserName(): String =
    val raw = Option(System.getProperty("user.name")).filter(_.nonEmpty).getOrElse("user")
    val cleaned = raw.map(ch =>
      if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_'
      then ch
      else '_'
    )
    if cleaned.isEmpty then "user" else cleaned

  private def ensurePrivateUserDir(tmpRoot: Path, osArch: String): Path =
    val isPosix = tmpRoot.getFileSystem.supportedFileAttributeViews().contains("posix")
    val candidate = tmpRoot.resolve(s"eventing-native-${sanitizedUserName()}-$osArch")
    if !isPosix then
      Files.createDirectories(candidate)
      candidate
    else
      val ownerOnly = PosixFilePermissions.fromString("rwx------")
      val ownerOnlyAttr = PosixFilePermissions.asFileAttribute(ownerOnly)
      if !Files.exists(candidate, LinkOption.NOFOLLOW_LINKS) then
        try Files.createDirectory(candidate, ownerOnlyAttr)
        catch case _: java.nio.file.FileAlreadyExistsException => ()
      val secureExisting =
        try
          !Files.isSymbolicLink(candidate) &&
            Files.isDirectory(candidate, LinkOption.NOFOLLOW_LINKS) &&
            Files.getOwner(candidate, LinkOption.NOFOLLOW_LINKS).getName == System.getProperty(
              "user.name"
            ) && {
              Files.setPosixFilePermissions(candidate, ownerOnly)
              true
            }
        catch case _: Throwable => false
      if secureExisting then candidate
      else Files.createTempDirectory(tmpRoot, s"eventing-native-$osArch-", ownerOnlyAttr)

  private def extractContentAddressed(
      tmpRoot: Path,
      osArch: String,
      fileName: String,
      bytes: Array[Byte],
      sha256: String
  ): Either[NativeRuntimeError, Path] =
    try
      Files.createDirectories(tmpRoot)
      val userBase = ensurePrivateUserDir(tmpRoot, osArch)
      val targetDir = userBase.resolve(sha256.take(16))
      val isPosix = tmpRoot.getFileSystem.supportedFileAttributeViews().contains("posix")
      if !Files.exists(targetDir, LinkOption.NOFOLLOW_LINKS) then
        if isPosix then
          val attr = PosixFilePermissions.asFileAttribute(
            PosixFilePermissions.fromString("rwx------")
          )
          try Files.createDirectory(targetDir, attr)
          catch case _: java.nio.file.FileAlreadyExistsException => ()
        else Files.createDirectories(targetDir)
      val targetFile = targetDir.resolve(fileName)

      val alreadyValid =
        !Files.isSymbolicLink(targetFile) &&
          Files.isRegularFile(targetFile, LinkOption.NOFOLLOW_LINKS) &&
          sha256Hex(Files.readAllBytes(targetFile)) == sha256
      if !alreadyValid then
        val tmpFile = Files.createTempFile(targetDir, "lib-", ".tmp")
        try
          Files.write(tmpFile, bytes)
          if isPosix then
            Files.setPosixFilePermissions(
              tmpFile,
              PosixFilePermissions.fromString("rwx------")
            )
          else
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
      if sha256Hex(Files.readAllBytes(targetFile)) != sha256 then
        Left(
          NativeRuntimeError.LibraryLoadError(
            s"extracted native library failed SHA-256 verification: $targetFile"
          )
        )
      else Right(targetFile)
    catch
      case err: Throwable =>
        val msg = Option(err.getMessage).filter(_.nonEmpty).getOrElse(err.getClass.getName)
        Left(
          NativeRuntimeError.LibraryLoadError(
            s"failed to extract native library into $tmpRoot: $msg"
          )
        )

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
