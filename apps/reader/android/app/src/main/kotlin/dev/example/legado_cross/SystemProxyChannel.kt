package dev.example.legado_cross

import android.content.Context
import android.net.ConnectivityManager
import android.net.ProxyInfo
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 系统代理读取通道（legado/system_proxy）：读取默认网络或当前活动网络的
 * ProxyInfo，供 Dart 侧 HttpClient 跟随 Android Wi-Fi 手动代理。
 *
 * `getProxy` 返回 `{host, port, exclusionList, pacUrl}`；无代理、缺少权限或
 * 读取异常一律返回 null。PAC（pacUrl 非空）原样回传，由 Dart 侧降级直连。
 */
class SystemProxyChannel(private val context: Context) : MethodChannel.MethodCallHandler {
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // 引擎销毁后不再读取系统服务，按无代理直连处理。
            "getProxy" -> result.success(if (disposed) null else readProxyInfo())
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
    }

    private fun readProxyInfo(): Map<String, Any?>? {
        return try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return null
            val proxy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                manager.defaultProxy ?: activeNetworkProxy(manager)
            } else {
                activeNetworkProxy(manager)
            } ?: return null
            val host = proxy.host?.trim().orEmpty()
            val port = proxy.port
            val pacUrl = proxy.pacFileUrl?.toString()?.takeIf { it.isNotBlank() }
            if (pacUrl == null && (host.isEmpty() || port <= 0)) return null
            val exclusions: List<String> = try {
                proxy.exclusionList
                    .mapNotNull { item -> item.trim().takeIf { value -> value.isNotEmpty() } }
            } catch (e: Exception) {
                emptyList()
            }
            mapOf<String, Any?>(
                "host" to host,
                "port" to port,
                "exclusionList" to exclusions,
                "pacUrl" to pacUrl,
            )
        } catch (e: SecurityException) {
            // 未授予 ACCESS_NETWORK_STATE 或系统拒绝访问：按无代理处理。
            null
        } catch (e: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun activeNetworkProxy(manager: ConnectivityManager): ProxyInfo? {
        val network = manager.activeNetwork ?: return null
        return manager.getLinkProperties(network)?.httpProxy
    }
}
