package dev.example.legado_cross

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * 应用更新通知通道（legado/app_update_notification）。
 *
 * 在通知栏展示应用更新下载进度、完成与失败状态，固定通知 ID 原位刷新，避免逐条堆积。
 * 通知里的「取消下载」动作通过应用内广播回到 Dart 侧（cancelRequested），
 * 由更新管理器决定取消流程；通知正文点击打开主 Activity。
 *
 * 通知为尽力而为的增强能力：Android 13+ 未授予 POST_NOTIFICATIONS 时只在首次
 * 展示进度时请求一次授权；无权限或系统通知服务异常时静默降级，不阻塞应用内下载。
 */
class AppUpdateNotificationChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val appContext: Context = activity.applicationContext
    private var methodChannel: MethodChannel? = null
    private var receiverRegistered = false
    private var permissionRequested = false
    private var disposed = false

    // 仅接收通知「取消下载」动作的自定义广播；显式限定本应用包名，注册为不导出接收器。
    private val cancelReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != ACTION_CANCEL) return
            // 先撤回进行中的通知，再交由 Dart 侧更新管理器取消下载并刷新状态。
            dismissNotification()
            try {
                methodChannel?.invokeMethod("cancelRequested", null)
            } catch (e: Exception) {
                // 引擎已销毁（onDestroy 会注销接收器），忽略此次取消信号。
            }
        }
    }

    init {
        ensureNotificationChannel()
        registerCancelReceiver()
    }

    /** 持有 Dart 侧同一名称（legado/app_update_notification）的 MethodChannel，用于回发 cancelRequested。 */
    fun attachMethodChannel(channel: MethodChannel) {
        methodChannel = channel
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            // 引擎已销毁：通知属尽力而为能力，不让 Dart 侧因生命周期竞态抛异常。
            result.success(null)
            return
        }
        when (call.method) {
            "showProgress" -> showProgress(normalizeArguments(call))
            "showComplete" -> showResult(
                args = normalizeArguments(call),
                defaultTitle = "下载完成",
                defaultBody = "点击打开应用确认安装",
                iconRes = android.R.drawable.stat_sys_download_done,
                category = NotificationCompat.CATEGORY_STATUS,
            )
            "showFailed" -> showResult(
                args = normalizeArguments(call),
                defaultTitle = "下载失败",
                defaultBody = "点击打开应用重试",
                iconRes = android.R.drawable.stat_notify_error,
                category = NotificationCompat.CATEGORY_ERROR,
            )
            "dismiss" -> dismissNotification()
            else -> {
                result.notImplemented()
                return
            }
        }
        result.success(null)
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        methodChannel = null
        if (receiverRegistered) {
            try {
                appContext.unregisterReceiver(cancelReceiver)
            } catch (e: IllegalArgumentException) {
                // 未注册或已随进程清理：无需处理。
            }
            receiverRegistered = false
        }
        dismissNotification()
    }

    /**
     * 兼容 Dart 侧两种传参：命名参数 Map（title/body/progress/indeterminate/cancellable）
     * 或按协议顺序排列的 List。
     */
    private fun normalizeArguments(call: MethodCall): Map<String, Any?> {
        val names = ARGUMENT_NAMES[call.method] ?: return emptyMap()
        return when (val raw = call.arguments) {
            is Map<*, *> -> names.associateWith { key -> raw[key] }
            is List<*> -> names.withIndex().associate { (index, key) -> key to raw.getOrNull(index) }
            else -> emptyMap()
        }
    }

    private fun showProgress(args: Map<String, Any?>) {
        requestNotificationPermissionIfNeeded()
        val title = stringArg(args, "title", "正在下载更新")
        val body = stringArg(args, "body", "")
        // Dart 侧进度为 0..1 的比例；缺失进度时按不确定进度展示。
        val indeterminate = booleanArg(args, "indeterminate", false) || args["progress"] == null
        val percent = progressPercent(args, indeterminate)
        val cancellable = booleanArg(args, "cancellable", true)
        val text = body.ifBlank { if (percent != null) "$percent%" else "" }
        val builder = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(mainActivityPendingIntent())
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setProgress(PROGRESS_MAX, percent ?: 0, indeterminate)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setAutoCancel(false)
        if (cancellable) {
            builder.addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                ACTION_CANCEL_LABEL,
                cancelPendingIntent(),
            )
        }
        postNotification(builder.build())
    }

    private fun showResult(
        args: Map<String, Any?>,
        defaultTitle: String,
        defaultBody: String,
        iconRes: Int,
        category: String,
    ) {
        val title = stringArg(args, "title", defaultTitle)
        val body = stringArg(args, "body", defaultBody)
        val builder = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(iconRes)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(mainActivityPendingIntent())
            .setCategory(category)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setOngoing(false)
            .setAutoCancel(true)
        postNotification(builder.build())
    }

    private fun stringArg(args: Map<String, Any?>, key: String, defaultValue: String): String {
        return when (val value = args[key]) {
            is String -> value.ifBlank { defaultValue }
            null -> defaultValue
            else -> value.toString()
        }
    }

    private fun booleanArg(args: Map<String, Any?>, key: String, defaultValue: Boolean): Boolean {
        return when (val value = args[key]) {
            is Boolean -> value
            is Number -> value.toInt() != 0
            is String -> value.equals("true", ignoreCase = true) || value == "1"
            else -> defaultValue
        }
    }

    private fun progressPercent(args: Map<String, Any?>, indeterminate: Boolean): Int? {
        if (indeterminate) return null
        val raw = when (val value = args["progress"]) {
            is Number -> value.toFloat()
            is String -> value.toFloatOrNull() ?: return null
            else -> return null
        }
        if (raw.isNaN() || raw.isInfinite()) return null
        // Dart 侧传 0..1 的进度比例，换算为通知进度条 0..100 的百分比。
        return (raw.coerceIn(0f, 1f) * PROGRESS_MAX).roundToInt()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = CHANNEL_DESCRIPTION
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun registerCancelReceiver() {
        val filter = IntentFilter(ACTION_CANCEL)
        try {
            ContextCompat.registerReceiver(
                appContext,
                cancelReceiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            receiverRegistered = true
        } catch (e: Exception) {
            // 注册失败只影响通知里的取消动作，应用内取消入口仍可用。
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (permissionRequested) return
        val granted = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) return
        if (activity.isFinishing) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR1 && activity.isDestroyed) return
        permissionRequested = true
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST_CODE,
        )
    }

    private fun mainActivityPendingIntent(): PendingIntent {
        val intent = Intent(appContext, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        return PendingIntent.getActivity(
            appContext,
            CONTENT_REQUEST_CODE,
            intent,
            pendingIntentFlags(),
        )
    }

    private fun cancelPendingIntent(): PendingIntent {
        val intent = Intent(ACTION_CANCEL).setPackage(appContext.packageName)
        return PendingIntent.getBroadcast(
            appContext,
            CANCEL_REQUEST_CODE,
            intent,
            pendingIntentFlags(),
        )
    }

    private fun pendingIntentFlags(): Int {
        // Android 12+ 要求 PendingIntent 显式声明可变性；minSdk 较低时仅在 M+ 附加 IMMUTABLE。
        val immutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        return PendingIntent.FLAG_UPDATE_CURRENT or immutable
    }

    @SuppressLint("MissingPermission")
    private fun postNotification(notification: Notification) {
        try {
            NotificationManagerCompat.from(appContext).notify(NOTIFICATION_ID, notification)
        } catch (e: SecurityException) {
            // Android 13+ 未授予 POST_NOTIFICATIONS 时静默忽略，应用内进度不受影响。
        } catch (e: Exception) {
            // 个别 ROM 通知服务不可用：同样视为通知降级，不阻塞更新流程。
        }
    }

    private fun dismissNotification() {
        try {
            NotificationManagerCompat.from(appContext).cancel(NOTIFICATION_ID)
        } catch (e: SecurityException) {
            // 无通知权限或系统服务不可用：没有可撤回的通知。
        } catch (e: Exception) {
        }
    }

    companion object {
        private const val CHANNEL_ID = "app_update"
        private const val CHANNEL_NAME = "应用更新下载"
        private const val CHANNEL_DESCRIPTION = "应用更新下载进度、完成与失败提醒"
        private const val NOTIFICATION_ID = 1001
        private const val PROGRESS_MAX = 100
        private const val ACTION_CANCEL = "dev.example.legado_cross.action.APP_UPDATE_CANCEL"
        private const val ACTION_CANCEL_LABEL = "取消下载"
        private const val PERMISSION_REQUEST_CODE = 7301
        private const val CONTENT_REQUEST_CODE = 1001
        private const val CANCEL_REQUEST_CODE = 1002
        private val ARGUMENT_NAMES = mapOf(
            "showProgress" to listOf("title", "body", "progress", "indeterminate", "cancellable"),
            "showComplete" to listOf("title", "body"),
            "showFailed" to listOf("title", "body"),
        )
    }
}
