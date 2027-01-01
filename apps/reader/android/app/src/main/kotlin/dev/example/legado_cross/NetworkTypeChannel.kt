package dev.example.legado_cross

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 网络类型通道（legado/network_type）：为「仅 WiFi 预加载」提供原生判断。
 *
 * `isWifi` 返回 true（WiFi）/ false（明确非 WiFi）/ null（无法判断，交给 Dart 侧放行）。
 * 缺少 ACCESS_NETWORK_STATE、读取异常或引擎已销毁一律返回 null（fail-open）。
 */
class NetworkTypeChannel(private val context: Context) : MethodChannel.MethodCallHandler {
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isWifi" -> result.success(if (disposed) null else isWifi())
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
    }

    @Suppress("DEPRECATION")
    private fun isWifi(): Boolean? {
        return try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val network = manager.activeNetwork ?: return null
                val capabilities = manager.getNetworkCapabilities(network) ?: return null
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
            } else {
                val info = manager.activeNetworkInfo ?: return null
                info.isConnected && info.type == ConnectivityManager.TYPE_WIFI
            }
        } catch (e: SecurityException) {
            // 未授予 ACCESS_NETWORK_STATE 或系统拒绝访问：按未知处理（放行）。
            null
        } catch (e: Exception) {
            null
        }
    }
}
