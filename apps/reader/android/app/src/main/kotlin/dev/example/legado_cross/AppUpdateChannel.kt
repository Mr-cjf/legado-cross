package dev.example.legado_cross

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 应用内更新通道（legado/app_update）。
 *
 * 只接受应用私有缓存目录下固定的候选 APK，不接受外部路径或 URI；
 * 校验失败、权限未授予或活动无效时安全失败，不主动跳转系统设置或安装器。
 */
class AppUpdateChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val appContext = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    // 仅在主线程访问（MethodChannel 回调、onDestroy、mainHandler.post），无需加锁。
    private val pending = mutableSetOf<PendingReply>()
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "currentVersion" -> result.success(currentVersion())
            "installApk" -> handleInstallApk(call, result)
            "openInstallSettings" -> handleOpenInstallSettings(result)
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        // 不等待后台线程结束（不阻塞主线程）；为所有仍未回复的任务（运行中 + 队列中）
        // 补发 installerUnavailable，避免 shutdownNow 丢弃排队任务导致 Dart Future 悬挂。
        executor.shutdownNow()
        val remaining = pending.toList()
        pending.clear()
        for (entry in remaining) {
            entry.deliver { result ->
                result.error("installerUnavailable", "Update verifier unavailable", null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun currentVersion(): Map<String, Any> {
        val pm = appContext.packageManager
        val info = if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageInfo(appContext.packageName, PackageManager.PackageInfoFlags.of(0))
        } else {
            pm.getPackageInfo(appContext.packageName, 0)
        }
        return mapOf(
            "version" to (info.versionName ?: ""),
            "build" to versionCodeOf(info),
        )
    }

    private fun handleInstallApk(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        val version = args?.get("version") as? String
        val sha256 = args?.get("sha256") as? String
        val buildRaw = args?.get("build")

        if (args == null || version == null || !VERSION_PATTERN.matches(version)) {
            result.error("versionMismatch", "Invalid target version", null)
            return
        }
        if (sha256 == null || !SHA256_PATTERN.matches(sha256)) {
            result.error("hashMismatch", "Invalid update hash", null)
            return
        }
        val expectedBuild: Long? = when (buildRaw) {
            null -> null
            is Number -> {
                val value = buildRaw.toLong()
                if (value <= 0) {
                    result.error("versionMismatch", "Invalid target build", null)
                    return
                }
                value
            }
            else -> {
                result.error("versionMismatch", "Invalid target build", null)
                return
            }
        }

        // 唯一候选文件：Dart 写入 getTemporaryDirectory()/app_updates 并已完成首次校验。
        val apk = File(File(appContext.cacheDir, UPDATE_DIR), UPDATE_FILE)
        if (!apk.isFile) {
            result.error("invalidPackage", "Update package unavailable", null)
            return
        }

        val pendingReply = PendingReply(result)
        if (disposed) {
            pendingReply.deliver { it.error("installerUnavailable", "Update verifier unavailable", null) }
            return
        }
        pending.add(pendingReply)
        try {
            executor.execute {
                val outcome = try {
                    verify(apk, version, expectedBuild, sha256)
                } catch (e: Exception) {
                    VerifyOutcome.Failure("invalidPackage", "Update package verification failed")
                }
                mainHandler.post {
                    pendingReply.deliver { res ->
                        when (outcome) {
                            is VerifyOutcome.Verified -> launchInstaller(apk, res)
                            is VerifyOutcome.Failure -> res.error(outcome.code, outcome.message, null)
                        }
                    }
                }
            }
        } catch (e: RejectedExecutionException) {
            pendingReply.deliver { it.error("installerUnavailable", "Update verifier unavailable", null) }
        }
    }

    /**
     * 单次回复包装：确保每个 MethodChannel.Result 至多回复一次（先到先得），
     * 回调均在主线程执行；活动/引擎销毁后 reply 抛异常时安全忽略。
     */
    private inner class PendingReply(val result: MethodChannel.Result) {
        private val replied = AtomicBoolean(false)

        fun deliver(action: (MethodChannel.Result) -> Unit) {
            if (!replied.compareAndSet(false, true)) return
            pending.remove(this)
            try {
                action(result)
            } catch (e: RuntimeException) {
                // MethodChannel 已随引擎销毁时 reply 可能抛异常，忽略以免崩溃。
            }
        }
    }

    private fun verify(
        apk: File,
        expectedVersion: String,
        expectedBuild: Long?,
        expectedSha256: String,
    ): VerifyOutcome {
        if (!apk.isFile) {
            return VerifyOutcome.Failure("invalidPackage", "Update package unavailable")
        }
        // 校验前锁定候选文件为只读，避免哈希校验完成到系统安装器读取之间被写入；
        // 重复验证已只读文件正常通过，后续新下载可在同目录用 rename 替换该路径。
        if (!ensureReadOnly(apk)) {
            return VerifyOutcome.Failure("invalidPackage", "Update package not read-only")
        }
        val actualSha256 = try {
            sha256OfFile(apk)
        } catch (e: Exception) {
            return VerifyOutcome.Failure("invalidPackage", "Update package unreadable")
        }
        if (!actualSha256.equals(expectedSha256, ignoreCase = true)) {
            return VerifyOutcome.Failure("hashMismatch", "Update package hash mismatch")
        }

        val pm = appContext.packageManager
        val installed: PackageInfo = try {
            installedPackageInfo(pm, appContext.packageName)
        } catch (e: Exception) {
            return VerifyOutcome.Failure("invalidPackage", "Installed package unavailable")
        }
        val archive: PackageInfo? = try {
            archivePackageInfo(pm, apk)
        } catch (e: Exception) {
            null
        }
        if (archive == null || archive.packageName != appContext.packageName) {
            return VerifyOutcome.Failure("invalidPackage", "Update package invalid")
        }
        if (archive.versionName != expectedVersion) {
            return VerifyOutcome.Failure("versionMismatch", "Update version mismatch")
        }
        val archivedBuild = versionCodeOf(archive)
        val installedBuild = versionCodeOf(installed)
        if (archivedBuild <= installedBuild) {
            return VerifyOutcome.Failure("versionMismatch", "Update version is not newer")
        }
        if (expectedBuild != null && archivedBuild != expectedBuild) {
            return VerifyOutcome.Failure("versionMismatch", "Update build mismatch")
        }
        val installedSignatures = signatureDigests(installed)
        val archivedSignatures = signatureDigests(archive)
        if (installedSignatures == null || archivedSignatures == null ||
            installedSignatures.isEmpty() || archivedSignatures != installedSignatures
        ) {
            return VerifyOutcome.Failure("signatureMismatch", "Update signature mismatch")
        }
        return VerifyOutcome.Verified
    }

    private fun launchInstaller(apk: File, result: MethodChannel.Result) {
        val act = activeActivity()
        if (act == null) {
            result.error("installerUnavailable", "Activity unavailable", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !act.packageManager.canRequestPackageInstalls()
        ) {
            // 未获得“安装未知应用”许可时不跳转设置，由 Dart 端提示用户在书架手动点击后调用 openInstallSettings。
            result.success("permissionRequired")
            return
        }
        try {
            val authority = "${appContext.packageName}.appupdate.fileprovider"
            val uri = FileProvider.getUriForFile(act, authority, apk)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, APK_MIME_TYPE)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                clipData = ClipData.newRawUri("update", uri)
            }
            act.startActivity(intent)
            result.success("installerOpened")
        } catch (e: Exception) {
            result.error("installerUnavailable", "Unable to open system installer", null)
        }
    }

    private fun handleOpenInstallSettings(result: MethodChannel.Result) {
        val act = activeActivity()
        if (act == null) {
            result.error("settingsUnavailable", "Activity unavailable", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(null)
            return
        }
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${act.packageName}"),
            )
            act.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("settingsUnavailable", "Unable to open install settings", null)
        }
    }

    private fun activeActivity(): Activity? {
        return if (activity.isFinishing || activity.isDestroyed) null else activity
    }

    private fun installedPackageInfo(pm: PackageManager, packageName: String): PackageInfo {
        return if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(signatureFlags().toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, signatureFlags())
        }
    }

    private fun archivePackageInfo(pm: PackageManager, apk: File): PackageInfo? {
        return if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageArchiveInfo(apk.absolutePath, PackageManager.PackageInfoFlags.of(signatureFlags().toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageArchiveInfo(apk.absolutePath, signatureFlags())
        }
    }

    private fun signatureFlags(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
    }

    private fun versionCodeOf(info: PackageInfo): Long {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }

    private fun signatureDigests(info: PackageInfo): Set<String>? {
        val signatures: Array<Signature> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = info.signingInfo ?: return null
            signingInfo.apkContentsSigners ?: return null
        } else {
            @Suppress("DEPRECATION")
            info.signatures ?: return null
        }
        if (signatures.isEmpty()) return null
        val digest = MessageDigest.getInstance("SHA-256")
        return signatures.map { signature ->
            hex(digest.digest(signature.toByteArray()))
        }.toSet()
    }

    private fun ensureReadOnly(file: File): Boolean {
        if (!file.canWrite()) return true
        return try {
            file.setReadOnly()
            !file.canWrite()
        } catch (e: SecurityException) {
            false
        }
    }

    private fun sha256OfFile(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return hex(digest.digest())
    }

    private fun hex(bytes: ByteArray): String {
        val digits = "0123456789abcdef"
        val builder = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val value = b.toInt() and 0xff
            builder.append(digits[value ushr 4]).append(digits[value and 0x0f])
        }
        return builder.toString()
    }

    private sealed class VerifyOutcome {
        object Verified : VerifyOutcome()
        data class Failure(val code: String, val message: String) : VerifyOutcome()
    }

    companion object {
        private const val UPDATE_DIR = "app_updates"
        private const val UPDATE_FILE = "legado-cross-android.apk"
        private const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        private val VERSION_PATTERN = Regex("^\\d+\\.\\d+\\.\\d+$")
        private val SHA256_PATTERN = Regex("^[0-9a-fA-F]{64}$")
    }
}
