package dev.example.legado_cross

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 后台保活通道（legado/keep_alive）。
 *
 * 启动/停止前台服务并暴露通知权限、电池优化与厂商自启动设置入口；
 * 所有系统设置跳转失败时返回 false / opened=false，由 Dart 侧降级提示。
 */
class KeepAliveChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val appContext = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    // 仅在主线程访问（MethodChannel 回调、Activity 权限回调、dispose）。
    private var pendingNotificationResult: MethodChannel.Result? = null
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "start" -> handleStart(result)
            "stop" -> handleStop(result)
            "requestNotificationPermission" -> handleRequestNotificationPermission(result)
            "openNotificationSettings" -> result.success(openNotificationSettings())
            "requestIgnoreBatteryOptimization" -> result.success(requestIgnoreBatteryOptimization())
            "openAppSettings" -> result.success(openAppSettings())
            "openAutoStartSettings" -> result.success(openAutoStartSettings())
            else -> result.notImplemented()
        }
    }

    /**
     * 由 MainActivity 转发权限结果。返回 true 表示该请求属于本通道；
     * 在主线程释放挂起结果，且每个 Result 只回复一次。
     */
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE_NOTIFICATIONS) return false
        val pending = pendingNotificationResult ?: return true
        pendingNotificationResult = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        val reply = Runnable {
            deliver(pending) { it.success(mapOf("requested" to true, "granted" to granted)) }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            reply.run()
        } else {
            mainHandler.post(reply)
        }
        return true
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        val pending = pendingNotificationResult
        pendingNotificationResult = null
        if (pending != null) {
            deliver(pending) { it.error("unavailable", "Keep-alive channel unavailable", null) }
        }
    }

    private fun status(): Map<String, Any> {
        return mapOf<String, Any>(
            "supported" to true,
            "running" to KeepAliveService.running,
            "notificationsAllowed" to areNotificationsAllowed(),
            "ignoringBatteryOptimizations" to isIgnoringBatteryOptimizations(),
            "apiLevel" to Build.VERSION.SDK_INT,
            "platform" to "android",
            "mode" to "foregroundService",
        )
    }

    private fun handleStart(result: MethodChannel.Result) {
        if (disposed) {
            result.error("unavailable", "Keep-alive channel unavailable", null)
            return
        }
        try {
            ContextCompat.startForegroundService(
                appContext,
                Intent(appContext, KeepAliveService::class.java),
            )
            result.success(mapOf<String, Any>("started" to true))
        } catch (e: SecurityException) {
            result.error("permissionDenied", "Unable to start foreground service: ${e.message}", null)
        } catch (e: IllegalStateException) {
            // API 31+ 的 ForegroundServiceStartNotAllowedException 是 IllegalStateException 子类；
            // 低版本同样按系统不允许处理为 foregroundServiceNotAllowed 或 unavailable。
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                result.error("foregroundServiceNotAllowed", "Foreground service start not allowed", null)
            } else {
                result.error("unavailable", "Unable to start foreground service: ${e.message}", null)
            }
        } catch (e: Exception) {
            result.error("unavailable", "Unable to start foreground service: ${e.message}", null)
        }
    }

    private fun handleStop(result: MethodChannel.Result) {
        try {
            val stopped = appContext.stopService(Intent(appContext, KeepAliveService::class.java))
            // stopService 未抛异常时才复位静态运行标志：异常时服务可能仍在运行，不能清标志。
            KeepAliveService.markStopped()
            result.success(mapOf<String, Any>("stopped" to stopped))
        } catch (e: Exception) {
            result.error("unavailable", "Unable to stop foreground service: ${e.message}", null)
        }
    }

    private fun handleRequestNotificationPermission(result: MethodChannel.Result) {
        if (disposed) {
            result.error("unavailable", "Keep-alive channel unavailable", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(mapOf<String, Any>("requested" to false, "granted" to true))
            return
        }
        val act = activeActivity()
        if (act == null) {
            result.error("activityUnavailable", "Activity unavailable", null)
            return
        }
        if (pendingNotificationResult != null) {
            result.error("unavailable", "Notification permission request already in progress", null)
            return
        }
        pendingNotificationResult = result
        try {
            act.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_CODE_NOTIFICATIONS,
            )
        } catch (e: Exception) {
            pendingNotificationResult = null
            result.error("unavailable", "Unable to request notification permission: ${e.message}", null)
        }
    }

    private fun openNotificationSettings(): Boolean {
        val act = activeActivity() ?: return false
        return try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                }
            } else {
                // minSdk 24/25 没有应用级通知设置页，回退到应用详情设置页。
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:${appContext.packageName}")
                }
            }
            act.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun requestIgnoreBatteryOptimization(): Map<String, Any> {
        val ignoring = isIgnoringBatteryOptimizations()
        val act = activeActivity()
            ?: return mapOf<String, Any>(
                "requested" to false,
                "ignoring" to ignoring,
            )
        val requested = try {
            act.startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:${appContext.packageName}")
                }
            )
            true
        } catch (e: Exception) {
            // 系统/厂商拒绝直接请求时退回电池优化列表页。
            try {
                act.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                true
            } catch (e2: Exception) {
                false
            }
        }
        return mapOf<String, Any>("requested" to requested, "ignoring" to ignoring)
    }

    private fun openAppSettings(): Boolean {
        val act = activeActivity() ?: return false
        return try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${appContext.packageName}")
            }
            act.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun openAutoStartSettings(): Map<String, Any> {
        val act = activeActivity() ?: return mapOf<String, Any>("opened" to false)
        for (component in AUTO_START_COMPONENTS) {
            try {
                val intent = Intent().apply {
                    this.component = component
                }
                act.startActivity(intent)
                return mapOf<String, Any>("opened" to true)
            } catch (e: Exception) {
                // 该厂商入口不存在或不可导出，继续尝试下一个。
            }
        }
        return mapOf<String, Any>("opened" to false)
    }

    private fun areNotificationsAllowed(): Boolean {
        // 用户在系统设置里关闭通知时 areNotificationsEnabled() 为 false（API 24+ 通用）；
        // API 33+ 还需额外检查运行时 POST_NOTIFICATIONS 权限。
        val enabled = try {
            NotificationManagerCompat.from(appContext).areNotificationsEnabled()
        } catch (e: Exception) {
            false
        }
        if (!enabled) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        return try {
            val manager = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                ?: return false
            manager.isIgnoringBatteryOptimizations(appContext.packageName)
        } catch (e: Exception) {
            false
        }
    }

    private fun activeActivity(): Activity? {
        return if (activity.isFinishing || activity.isDestroyed) null else activity
    }

    private fun deliver(result: MethodChannel.Result, action: (MethodChannel.Result) -> Unit) {
        try {
            action(result)
        } catch (e: RuntimeException) {
            // 引擎销毁后 reply 可能抛异常，忽略以免崩溃。
        }
    }

    companion object {
        private const val REQUEST_CODE_NOTIFICATIONS = 10041

        // 尽力而为的厂商自启动管理入口，逐个尝试，全部不可用时由 Dart 侧降级到应用设置。
        private val AUTO_START_COMPONENTS = listOf(
            ComponentName(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity",
            ),
            ComponentName(
                "com.huawei.systemmanager",
                "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            ),
            ComponentName(
                "com.huawei.systemmanager",
                "com.huawei.systemmanager.optimize.process.ProtectActivity",
            ),
            ComponentName(
                "com.coloros.safecenter",
                "com.coloros.safecenter.permission.startup.StartupAppListActivity",
            ),
            ComponentName(
                "com.coloros.safecenter",
                "com.coloros.safecenter.startupapp.StartupAppListActivity",
            ),
            ComponentName(
                "com.oppo.safe",
                "com.oppo.safe.permission.startup.StartupAppListActivity",
            ),
            ComponentName(
                "com.vivo.permissionmanager",
                "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            ),
            ComponentName(
                "com.oneplus.security",
                "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity",
            ),
            ComponentName(
                "com.meizu.safe",
                "com.meizu.safe.permission.SmartBGActivity",
            ),
        )
    }
}
