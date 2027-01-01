package dev.example.legado_cross

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 整本下载前台服务通道（legado/reader_download）。
 *
 * 与 Dart 侧 ReaderDownloadBridge 对齐的方法与参数：
 * - startForeground：{bookId, title, total}
 * - updateProgress：{bookId, title, total, done}
 * - stop：{bookId}
 *
 * 通道只负责保活通知的启动 / 进度更新 / 停止；下载调度与缓存写入都在 Dart 侧，
 * 参数非法或系统拒绝时安全失败，不抛异常影响下载。
 */
class ReaderDownloadChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startForeground", "updateProgress", "stop" -> handle(call, result)
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        val bookId = args?.get("bookId") as? String
        if (args == null || bookId.isNullOrBlank()) {
            result.error("invalidArgument", "Missing bookId", null)
            return
        }
        if (disposed) {
            result.success(false)
            return
        }
        val context = activity.applicationContext
        when (call.method) {
            "startForeground" -> {
                requestNotificationPermissionIfNeeded()
                val ok = ReaderDownloadService.start(
                    context = context,
                    bookId = bookId,
                    title = args.stringArg("title"),
                    total = args.intArg("total"),
                )
                result.success(ok)
            }
            "updateProgress" -> {
                val ok = ReaderDownloadService.updateProgress(
                    context = context,
                    bookId = bookId,
                    title = args.stringArg("title"),
                    total = args.intArg("total"),
                    done = args.intArg("done"),
                )
                result.success(ok)
            }
            "stop" -> result.success(ReaderDownloadService.stop(bookId))
        }
    }

    /** Android 13+ 首次展示下载通知前请求通知权限；拒绝只影响通知可见性，不影响保活。 */
    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val act = if (activity.isFinishing || activity.isDestroyed) null else activity
        act ?: return
        val granted = ContextCompat.checkSelfPermission(
            act,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) return
        try {
            act.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_PERMISSION_REQUEST,
            )
        } catch (e: RuntimeException) {
            // 请求通知权限失败不影响前台服务保活。
        }
    }

    private fun Map<*, *>.stringArg(key: String): String = (this[key] as? String) ?: ""

    private fun Map<*, *>.intArg(key: String): Int = (this[key] as? Number)?.toInt() ?: 0

    companion object {
        private const val NOTIFICATION_PERMISSION_REQUEST = 0x4C44
    }
}
