package dev.example.legado_cross

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    private var appUpdateChannel: AppUpdateChannel? = null
    private var sourceWebViewChannel: SourceWebViewChannel? = null
    private var sourceLoginLinkChannel: SourceLoginLinkChannel? = null
    private var systemProxyChannel: SystemProxyChannel? = null
    private var networkTypeChannel: NetworkTypeChannel? = null
    private var readerDownloadChannel: ReaderDownloadChannel? = null
    private var appUpdateNotificationChannel: AppUpdateNotificationChannel? = null
    private var keepAliveChannel: KeepAliveChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val updateChannel = AppUpdateChannel(this)
        appUpdateChannel = updateChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/app_update")
            .setMethodCallHandler(updateChannel)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/embedded_node")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nodePath" -> {
                        // 原生 Node CLI 运行器随 APK 只读安装到 nativeLibraryDir。
                        val node = File(applicationInfo.nativeLibraryDir, "liblegado_node.so")
                        result.success(if (node.isFile && node.canExecute()) node.absolutePath else null)
                    }
                    "licenseText" -> {
                        // 只允许读取随 APK 打包的三个固定许可 asset，不接受任意路径。
                        val assetPath = when (call.argument<String>("name")) {
                            "nodejsMobileLicense" -> "embedded_node/nodejs-mobile-LICENSE.txt"
                            "ndkLlvmLibcxxNotice" -> "embedded_node/ndk-llvm-libcxx-NOTICE.txt"
                            "ndkSysrootNotice" -> "embedded_node/ndk-sysroot-NOTICE.txt"
                            else -> null
                        }
                        if (assetPath == null) {
                            result.error("invalid_argument", "Unsupported license document", null)
                        } else {
                            try {
                                val text = applicationContext.assets.open(assetPath)
                                    .bufferedReader(Charsets.UTF_8)
                                    .use { it.readText() }
                                result.success(text)
                            } catch (e: IOException) {
                                result.error("unavailable", "License asset unavailable: $assetPath", null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        val webViewChannel = SourceWebViewChannel(this)
        sourceWebViewChannel = webViewChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/source_webview")
            .setMethodCallHandler(webViewChannel)
        val loginLinkChannel = SourceLoginLinkChannel(this)
        sourceLoginLinkChannel = loginLinkChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/source_login_link")
            .setMethodCallHandler(loginLinkChannel)
        val proxyChannel = SystemProxyChannel(applicationContext)
        systemProxyChannel = proxyChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/system_proxy")
            .setMethodCallHandler(proxyChannel)
        // 仅 WiFi 预加载门控的网络类型查询（Dart 侧 NetworkTypeProbe 对应 legado/network_type）。
        val netTypeChannel = NetworkTypeChannel(applicationContext)
        networkTypeChannel = netTypeChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/network_type")
            .setMethodCallHandler(netTypeChannel)
        // 整本下载前台服务保活（Dart 侧 ReaderDownloadBridge 对应 legado/reader_download）。
        val downloadChannel = ReaderDownloadChannel(this)
        readerDownloadChannel = downloadChannel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/reader_download")
            .setMethodCallHandler(downloadChannel)
        val updateNotificationChannel = AppUpdateNotificationChannel(this)
        appUpdateNotificationChannel = updateNotificationChannel
        val updateNotificationMessenger = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "legado/app_update_notification",
        )
        updateNotificationMessenger.setMethodCallHandler(updateNotificationChannel)
        updateNotificationChannel.attachMethodChannel(updateNotificationMessenger)
        // 后台保活通道（Dart 侧 KeepAliveService 对应 legado/keep_alive）。
        val keepAlive = KeepAliveChannel(this)
        keepAliveChannel = keepAlive
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "legado/keep_alive")
            .setMethodCallHandler(keepAlive)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        keepAliveChannel?.onRequestPermissionsResult(requestCode, grantResults)
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        appUpdateChannel?.dispose()
        appUpdateChannel = null
        sourceWebViewChannel?.dispose()
        sourceWebViewChannel = null
        sourceLoginLinkChannel?.dispose()
        sourceLoginLinkChannel = null
        systemProxyChannel?.dispose()
        systemProxyChannel = null
        networkTypeChannel?.dispose()
        networkTypeChannel = null
        readerDownloadChannel?.dispose()
        readerDownloadChannel = null
        // Activity 销毁会随 Flutter 引擎结束 Dart 侧下载：清理前台保活通知，避免残留。
        ReaderDownloadService.stopAll()
        appUpdateNotificationChannel?.dispose()
        appUpdateNotificationChannel = null
        keepAliveChannel?.dispose()
        keepAliveChannel = null
        super.onDestroy()
    }
}
