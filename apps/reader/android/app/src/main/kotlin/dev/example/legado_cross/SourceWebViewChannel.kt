package dev.example.legado_cross

import android.app.Activity
import android.app.AlertDialog
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.*
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayInputStream
import java.net.IDN
import java.net.InetAddress
import java.util.Locale

/**
 * 书源单次离屏渲染（legado/source_webview）：每次新建未附着的隔离 WebView，只渲染调用方已取回的
 * HTML；页面以不透明 origin 加载（baseUrl 为 null），相对地址仅通过注入的 <base> 解析，不继承
 * 原站 origin；禁止联网、导航、本地文件、站点权限与 Android JS 接口，不读写 CookieManager；
 * 同一时刻仅允许一次活跃渲染，任何结束路径都回复一次并立即销毁 WebView。
 *
 * `cancel`（别名 `close`）只终止当前这次活跃渲染（携带 `requestId` 时仅取消匹配的请求）：
 * 销毁其 WebView、以 `cancelled` 回复唯一的挂起请求，但不关闭通道，后续 `render` 仍可继续；
 * 只有 `dispose` 是终态，之后才拒绝新的 `render`。旧请求的回调与超时按各自的 Pending
 * 检查 `finished`，不会误伤新任务。
 *
 * 浏览器等待（`openBrowserAwait` / `cancelBrowserAwait`）：使用独立于离屏渲染的
 * `activeBrowser` 槽位，以 AlertDialog 承载独立 WebView 加载已校验的公开 http(s) URL；
 * 仅在用户点击「完成」时读取 CookieManager 回传 `{cookie}`，用户取消/dismiss 返回
 * `cancelled`，超时返回 `timeout`，渲染进程退出返回 `renderFailed`；同一 URL 的并发
 * 请求共享同一次弹窗与结果，不同 URL 则返回 `busy`。
 *
 * 联网加载（`loadUrl`）：使用独立的 `activeLoad` 槽位，以新建的离屏 WebView 加载已校验的
 * 公开 http(s) URL（允许联网、禁用本地文件与 JS 接口），加载完成后取 DOM / 可选脚本结果，
 * 并回传观测到的重定向 URL（`overrideUrl`）；同一时刻仅允许一次活跃加载，超时 / 取消 /
 * 渲染进程退出与离屏渲染同口径回复。
 */
class SourceWebViewChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var active: Pending? = null
    private var activeLoad: LoadPending? = null
    private var activeBrowser: BrowserSession? = null
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "render" -> return handleRender(call, result)
            "loadUrl" -> return handleLoadUrl(call, result)
            "cancel", "close" -> return handleCancel(call, result)
            "openBrowserAwait" -> return handleOpenBrowserAwait(call, result)
            "cancelBrowserAwait" -> return handleCancelBrowserAwait(call, result)
            else -> return result.notImplemented()
        }
    }

    private fun handleRender(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) return result.error("disposed", "Source WebView channel disposed", null)
        if (active != null) return result.error("busy", "Source WebView busy", null)
        val args = call.arguments as? Map<*, *> ?: return result.error("invalidRequest", "render requires arguments", null)
        val html = args["html"] as? String
        val baseUrlRaw = args["baseUrl"] as? String
        val script = args["script"] as? String
        val requestId = args["requestId"] as? String
        if (html == null || html.isEmpty() || baseUrlRaw == null || (args["script"] != null && script == null))
            return result.error("invalidRequest", "render requires html and http(s) baseUrl", null)
        val baseUrl = baseUrlRaw.trim()
        if (!isAllowedBaseUrl(baseUrl))
            return result.error("invalidRequest", "render requires html and http(s) baseUrl", null)
        val timeoutMs = when (val raw = args["timeoutMs"]) {
            null -> DEFAULT_TIMEOUT_MS
            is Number -> raw.toLong().coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)
            else -> return result.error("invalidRequest", "Invalid timeoutMs", null)
        }
        if (utf8Bytes(html) > MAX_HTML_BYTES || (script != null && utf8Bytes(script) > MAX_SCRIPT_BYTES))
            return result.error("payloadTooLarge", "Source render input too large", null)
        val entry = Pending(requestId, result, script?.takeIf { it.isNotBlank() })
        active = entry
        val timeout = Runnable { finish(entry, code = "timeout", message = "Source render timed out") }
        entry.timeout = timeout
        mainHandler.postDelayed(timeout, timeoutMs)
        try { start(entry, html, baseUrl) } catch (e: Exception) {
            finish(entry, code = "renderFailed", message = "Unable to create source WebView")
        }
    }

    /**
     * 结束当前这次活跃渲染（携带 requestId 时仅取消匹配的请求）：只回复一次 (cancelled)、
     * 只销毁一次 WebView，通道保持可用；旧请求迟到的取消或重复调用直接成功返回，
     * 不产生额外回复，也不影响后来启动的新渲染。
     */
    private fun handleCancel(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) return result.success(null)
        val requestId = (call.arguments as? Map<*, *>)?.get("requestId") as? String
        val entry = active
        if (entry != null && (requestId == null || entry.requestId == requestId)) {
            finish(entry, code = "cancelled", message = "Source WebView render cancelled")
        }
        val load = activeLoad
        if (load != null && (requestId == null || load.requestId == requestId)) {
            finishLoad(load, code = "cancelled", message = "Source WebView load cancelled")
        }
        result.success(null)
    }

    /** 联网加载：校验公开 http(s) URL 后，用离屏 WebView 加载并取 DOM / 脚本结果 / 重定向 URL。 */
    private fun handleLoadUrl(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) return result.error("disposed", "Source WebView channel disposed", null)
        if (activeLoad != null) return result.error("busy", "Source WebView load busy", null)
        val args = call.arguments as? Map<*, *>
            ?: return result.error("invalidRequest", "loadUrl requires arguments", null)
        val urlRaw = args["url"] as? String
            ?: return result.error("invalidRequest", "loadUrl requires a public http(s) url", null)
        val url = parsePublicBrowserUrl(urlRaw)
            ?: return result.error("invalidRequest", "loadUrl requires a public http(s) url", null)
        val script = args["script"] as? String
        if (args["script"] != null && script == null) {
            return result.error("invalidRequest", "Invalid load script", null)
        }
        if (script != null && utf8Bytes(script) > MAX_SCRIPT_BYTES) {
            return result.error("payloadTooLarge", "Source load input too large", null)
        }
        val timeoutMs = when (val raw = args["timeoutMs"]) {
            null -> DEFAULT_TIMEOUT_MS
            is Number -> raw.toLong().coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)
            else -> return result.error("invalidRequest", "Invalid timeoutMs", null)
        }
        val requestId = args["requestId"] as? String
        val entry = LoadPending(requestId, result, script?.takeIf { it.isNotBlank() })
        entry.initialUrl = url
        activeLoad = entry
        val timeout = Runnable { finishLoad(entry, code = "timeout", message = "Source load timed out") }
        entry.timeout = timeout
        mainHandler.postDelayed(timeout, timeoutMs)
        try {
            startLoad(entry, url)
        } catch (e: Exception) {
            finishLoad(entry, code = "renderFailed", message = "Unable to create source WebView")
        }
    }

    @Suppress("DEPRECATION")
    private fun startLoad(entry: LoadPending, url: String) {
        val webView = WebView(activity)
        entry.webView = webView
        webView.settings.apply {
            javaScriptEnabled = true // 取 DOM / 执行可选脚本所必需
            domStorageEnabled = true // 联网页面自身存储；不使用本地文件访问
            databaseEnabled = false; saveFormData = false
            loadsImagesAutomatically = false
            blockNetworkLoads = false
            allowFileAccess = false; allowContentAccess = false
            allowFileAccessFromFileURLs = false; allowUniversalAccessFromFileURLs = false
            javaScriptCanOpenWindowsAutomatically = false; setSupportMultipleWindows(false)
            setGeolocationEnabled(false)
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) safeBrowsingEnabled = false
        }
        // 不添加任何 JavascriptInterface，并移除旧版 WebView 内建桥接对象。
        for (name in arrayOf("searchBoxJavaBridge_", "accessibility", "accessibilityTraversal")) {
            webView.removeJavascriptInterface(name)
        }
        webView.webChromeClient = WebChromeClient()
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean =
                recordLoadNavigation(entry, request?.url?.toString())

            override fun shouldOverrideUrlLoading(view: WebView?, target: String?): Boolean =
                recordLoadNavigation(entry, target)

            override fun onPageFinished(view: WebView?, loadedUrl: String?) {
                view?.let { onLoadReady(entry, it, loadedUrl) }
            }

            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                if (request?.isForMainFrame == true) {
                    finishLoad(entry, code = "renderFailed", message = "Source page failed to load")
                }
            }

            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                finishLoad(entry, code = "renderFailed", message = "Source renderer stopped")
                return true
            }
        }
        webView.loadUrl(url)
    }

    /**
     * 记录联网加载中的重定向 / 导航目标：只放行公开 http(s) 地址，其余 scheme 一律拦截；
     * 与初始地址不同的目标记为 `overrideUrl` 并继续加载（取最终页面 DOM）。
     */
    private fun recordLoadNavigation(entry: LoadPending, target: String?): Boolean {
        if (target.isNullOrEmpty()) return true
        if (parsePublicBrowserUrl(target) == null) return true
        if (target != entry.initialUrl) entry.overrideUrl = target
        return false
    }

    private fun onLoadReady(entry: LoadPending, webView: WebView, loadedUrl: String?) {
        if (entry.finished || entry.started) return
        entry.started = true
        if (!loadedUrl.isNullOrEmpty() && loadedUrl != entry.initialUrl) {
            entry.overrideUrl = loadedUrl
        }
        val script = entry.script
        if (script == null) {
            collectLoadHtml(entry, webView)
            return
        }
        webView.evaluateJavascript(buildScript(script)) { raw ->
            if (entry.finished) return@evaluateJavascript
            val (ok, value) = parseEnvelope(raw)
            if (!ok) {
                finishLoad(entry, code = "renderFailed", message = "Source script execution failed")
            } else {
                entry.scriptResult = value
                collectLoadHtml(entry, webView)
            }
        }
    }

    private fun collectLoadHtml(entry: LoadPending, webView: WebView) {
        webView.evaluateJavascript(DOM_SCRIPT) { raw ->
            if (entry.finished) return@evaluateJavascript
            val (ok, html) = parseEnvelope(raw)
            if (!ok) {
                finishLoad(entry, code = "renderFailed", message = "Source DOM collection failed")
                return@evaluateJavascript
            }
            val dom = html ?: ""
            val result = entry.scriptResult
            if (utf8Bytes(dom) > MAX_HTML_BYTES || (result != null && utf8Bytes(result) > MAX_RESULT_BYTES)) {
                finishLoad(entry, code = "payloadTooLarge", message = "Source load output too large")
            } else {
                finishLoad(entry, payload = mapOf(
                    "html" to dom,
                    "overrideUrl" to entry.overrideUrl,
                    "result" to result,
                ))
            }
        }
    }

    private fun finishLoad(entry: LoadPending, payload: Any? = null, code: String? = null, message: String? = null) {
        if (entry.finished) return
        entry.finished = true
        entry.timeout?.let { mainHandler.removeCallbacks(it) }
        if (activeLoad === entry) activeLoad = null
        entry.webView?.let { destroyWebView(it) }
        entry.webView = null
        try {
            if (code == null) entry.result.success(payload) else entry.result.error(code, message ?: code, null)
        } catch (e: RuntimeException) {
            // Flutter 引擎销毁后忽略迟到回复。
        }
    }

    /**
     * 浏览器等待：校验公开 http(s) URL 后，用独立 WebView 在 AlertDialog 中加载；
     * 需要用户点「完成」才读取 CookieManager 回传 `{cookie}`，不会自动完成。
     * 同一 URL 已有活跃会话时把 Result 追加到等待列表复用同一次完成；不同 URL 返回 `busy`。
     */
    private fun handleOpenBrowserAwait(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) return result.error("unavailable", "Source WebView channel unavailable", null)
        if (activity.isFinishing || activity.isDestroyed) {
            return result.error("unavailable", "Source WebView channel unavailable", null)
        }
        val args = call.arguments as? Map<*, *>
            ?: return result.error("invalidRequest", "openBrowserAwait requires url", null)
        val urlRaw = args["url"] as? String
            ?: return result.error("invalidRequest", "openBrowserAwait requires a public http(s) url", null)
        val url = parsePublicBrowserUrl(urlRaw)
            ?: return result.error("invalidRequest", "openBrowserAwait requires a public http(s) url", null)
        val timeoutMs = when (val raw = args["timeoutMs"]) {
            null -> BROWSER_DEFAULT_TIMEOUT_MS
            is Number -> raw.toLong().coerceIn(BROWSER_MIN_TIMEOUT_MS, BROWSER_MAX_TIMEOUT_MS)
            else -> return result.error("invalidRequest", "Invalid timeoutMs", null)
        }
        val title = ((args["title"] as? String)?.trim().orEmpty().ifEmpty { DEFAULT_BROWSER_TITLE })
            .take(MAX_BROWSER_TITLE_CHARS)
        val existing = activeBrowser
        if (existing != null && !existing.finished) {
            if (existing.url != url) return result.error("busy", "Another browser is already open", null)
            existing.results.add(result)
            return
        }
        val session = BrowserSession(url)
        session.results.add(result)
        activeBrowser = session
        val timeout = Runnable { finishBrowser(session, code = "timeout", message = "Browser await timed out") }
        session.timeout = timeout
        mainHandler.postDelayed(timeout, timeoutMs)
        try {
            showBrowser(session, title)
        } catch (e: Exception) {
            finishBrowser(session, code = "renderFailed", message = "Unable to show browser")
        }
    }

    private fun handleCancelBrowserAwait(call: MethodCall, result: MethodChannel.Result) {
        activeBrowser?.let { finishBrowser(it, code = "cancelled", message = "Browser await cancelled") }
        result.success(null)
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    private fun showBrowser(session: BrowserSession, title: String) {
        // 每次新建独立 WebView，不复用离屏渲染实例与其受限设置。
        val webView = WebView(activity)
        session.webView = webView
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            loadsImagesAutomatically = true
            blockNetworkLoads = false
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            javaScriptCanOpenWindowsAutomatically = false; setSupportMultipleWindows(false)
            allowFileAccess = false; allowContentAccess = false
            allowFileAccessFromFileURLs = false; allowUniversalAccessFromFileURLs = false
            setGeolocationEnabled(false)
        }
        // 不添加任何 JavascriptInterface，并移除旧版 WebView 内建桥接对象。
        for (name in arrayOf("searchBoxJavaBridge_", "accessibility", "accessibilityTraversal")) {
            webView.removeJavascriptInterface(name)
        }
        webView.webChromeClient = WebChromeClient()
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean =
                !isAllowedBrowserNavigation(request?.url?.toString())

            override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean =
                !isAllowedBrowserNavigation(url)

            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                finishBrowser(session, code = "renderFailed", message = "Browser renderer stopped")
                return true
            }
        }
        val metrics = activity.resources.displayMetrics
        val dialogHeight = (metrics.heightPixels * 0.65f).toInt().coerceAtLeast(1)
        val container = FrameLayout(activity)
        container.addView(webView, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dialogHeight
        ))
        val dialog = AlertDialog.Builder(activity)
            .setTitle(title)
            .setView(container)
            .setPositiveButton("完成") { _, _ ->
                finishBrowser(session, payload = mapOf("cookie" to readBrowserCookie(session.url)))
            }
            .setNegativeButton("取消") { _, _ ->
                finishBrowser(session, code = "cancelled", message = "Browser await cancelled")
            }
            .setOnCancelListener {
                finishBrowser(session, code = "cancelled", message = "Browser await cancelled")
            }
            .create()
        session.dialog = dialog
        dialog.setOnDismissListener {
            finishBrowser(session, code = "cancelled", message = "Browser await cancelled")
        }
        dialog.show()
        webView.loadUrl(session.url)
    }

    /** 用户点「完成」：读取当前 URL 的 Cookie（可为 null）并 flush，随后结束所有等待中的 Result。 */
    private fun readBrowserCookie(url: String): String? {
        val cookie = try { CookieManager.getInstance().getCookie(url) } catch (e: Exception) { null }
        try { CookieManager.getInstance().flush() } catch (e: Exception) { }
        return cookie
    }

    /** WebView 内只允许 http/https 导航；其余 scheme 一律拦截。 */
    private fun isAllowedBrowserNavigation(url: String?): Boolean {
        if (url.isNullOrEmpty()) return false
        return try {
            val scheme = Uri.parse(url).scheme?.lowercase(Locale.ROOT)
            scheme == "http" || scheme == "https"
        } catch (e: Exception) {
            false
        }
    }

    /** 结束浏览器会话：销毁 WebView、关闭弹窗、移除超时回调并回复所有等待中的 Result（只回复一次）。 */
    private fun finishBrowser(
        session: BrowserSession,
        payload: Any? = null,
        code: String? = null,
        message: String? = null,
    ) {
        if (session.finished) return
        session.finished = true
        session.timeout?.let { mainHandler.removeCallbacks(it) }
        if (activeBrowser === session) activeBrowser = null
        session.dialog?.let { dialog ->
            session.dialog = null
            try { dialog.setOnDismissListener(null) } catch (e: Exception) { }
            try { dialog.dismiss() } catch (e: Exception) { }
        }
        session.webView?.let { webView ->
            session.webView = null
            try { webView.stopLoading() } catch (e: Exception) { }
            try { webView.removeAllViews() } catch (e: Exception) { }
            try { webView.destroy() } catch (e: Exception) { }
        }
        val pending = ArrayList(session.results)
        session.results.clear()
        for (waiter in pending) {
            try {
                if (code == null) waiter.success(payload) else waiter.error(code, message ?: code, null)
            } catch (e: RuntimeException) {
                // Flutter 引擎销毁后忽略迟到回复。
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun start(entry: Pending, html: String, baseUrl: String) {
        val webView = WebView(activity)
        entry.webView = webView
        webView.settings.apply {
            javaScriptEnabled = true // evaluateJavascript 取 DOM/执行脚本所必需
            javaScriptCanOpenWindowsAutomatically = false; setSupportMultipleWindows(false)
            // 页面为不透明 origin，且不启用 DOM/数据库/表单存储，无法访问原站持久化数据。
            domStorageEnabled = false; databaseEnabled = false; saveFormData = false
            allowFileAccess = false; allowContentAccess = false
            allowFileAccessFromFileURLs = false; allowUniversalAccessFromFileURLs = false
            blockNetworkLoads = true; loadsImagesAutomatically = false; setGeolocationEnabled(false)
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW; cacheMode = WebSettings.LOAD_NO_CACHE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) safeBrowsingEnabled = false
        }
        // 不添加任何 JavascriptInterface，并移除旧版 WebView 内建桥接对象。
        for (name in arrayOf("searchBoxJavaBridge_", "accessibility", "accessibilityTraversal")) webView.removeJavascriptInterface(name)
        webView.setWebChromeClient(object : WebChromeClient() {
            override fun onJsAlert(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean { result?.cancel(); return true }
            override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: JsResult?): Boolean { result?.cancel(); return true }
            override fun onJsPrompt(view: WebView?, url: String?, message: String?, defaultValue: String?, result: JsPromptResult?): Boolean { result?.cancel(); return true }
            override fun onPermissionRequest(request: PermissionRequest?) { request?.deny() }
        })
        webView.setWebViewClient(object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = true
            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse = blockedResponse()
            override fun onPageFinished(view: WebView?, url: String?) { view?.let { onPageReady(entry, it) } }
            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                if (request?.isForMainFrame == true) finish(entry, code = "renderFailed", message = "Source page failed to load")
            }
            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                finish(entry, code = "renderFailed", message = "Source renderer stopped"); return true
            }
        })
        // baseUrl 传 null：页面执行 origin 为不透明（null），不继承原站 Cookie/存储；相对地址由 <base> 提供。
        webView.loadDataWithBaseURL(null, withBaseElement(html, baseUrl), "text/html", "UTF-8", null)
    }

    private fun onPageReady(entry: Pending, webView: WebView) {
        if (entry.finished || entry.started) return
        entry.started = true
        val script = entry.script
        if (script == null) {
            collectHtml(entry, webView)
            return
        }
        webView.evaluateJavascript(buildScript(script)) { raw ->
            if (entry.finished) return@evaluateJavascript
            val (ok, value) = parseEnvelope(raw)
            if (!ok) {
                // 脚本抛异常/求值失败：返回固定脱敏错误，不回传脚本、异常文本或页面内容。
                finish(entry, code = "renderFailed", message = "Source script execution failed")
            } else {
                entry.scriptResult = value
                collectHtml(entry, webView)
            }
        }
    }

    private fun collectHtml(entry: Pending, webView: WebView) {
        webView.evaluateJavascript(DOM_SCRIPT) { raw ->
            if (entry.finished) return@evaluateJavascript
            val (ok, html) = parseEnvelope(raw)
            if (!ok) {
                finish(entry, code = "renderFailed", message = "Source DOM collection failed")
                return@evaluateJavascript
            }
            val dom = html ?: ""
            val result = entry.scriptResult
            if (utf8Bytes(dom) > MAX_HTML_BYTES || (result != null && utf8Bytes(result) > MAX_RESULT_BYTES)) {
                finish(entry, code = "payloadTooLarge", message = "Source render output too large")
            } else {
                finish(entry, payload = mapOf("html" to dom, "result" to result))
            }
        }
    }

    private fun finish(entry: Pending, payload: Any? = null, code: String? = null, message: String? = null) {
        if (entry.finished) return
        entry.finished = true
        entry.timeout?.let { mainHandler.removeCallbacks(it) }
        if (active === entry) active = null
        entry.webView?.let { destroyWebView(it) }
        entry.webView = null
        try { if (code == null) entry.result.success(payload) else entry.result.error(code, message ?: code, null) }
        catch (e: RuntimeException) { /* Flutter 引擎销毁后忽略迟到回复。 */ }
    }

    private fun destroyWebView(webView: WebView) {
        try { webView.stopLoading(); webView.destroy() } catch (e: Exception) { }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        active?.let { finish(it, code = "disposed", message = "Source WebView channel disposed") }
        active = null
        activeLoad?.let { finishLoad(it, code = "cancelled", message = "Source WebView load cancelled") }
        activeLoad = null
        activeBrowser?.let { finishBrowser(it, code = "cancelled", message = "Browser await cancelled") }
        activeBrowser = null
        mainHandler.removeCallbacksAndMessages(null)
    }

    private fun blockedResponse(): WebResourceResponse =
        WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))

    /** 解析脚本/DOM 包装返回值：ok=false 或非字符串结果一律视为失败，合法 null 返回 (true, null)。 */
    private fun parseEnvelope(raw: String?): Pair<Boolean, String?> {
        if (raw == null || raw == "null") return false to null
        val inner = decodeJs(raw) ?: return false to null
        return try {
            val obj = JSONObject(inner)
            if (!obj.optBoolean("ok", false)) {
                false to null
            } else if (!obj.has("value") || obj.isNull("value")) {
                true to null
            } else {
                val value = obj.opt("value") as? String
                if (value == null) false to null else true to value
            }
        } catch (e: Exception) {
            false to null
        }
    }

    private fun decodeJs(value: String?): String? {
        if (value == null || value == "null") return null
        return try {
            JSONTokener(value).nextValue() as? String
        } catch (e: Exception) {
            null
        }
    }

    /** 把用户脚本包进 try/catch；异常只回 {ok:false}，合法 null/undefined 回 {ok:true,value:null}。 */
    private fun buildScript(code: String): String =
        "(function(){try{var v=(0,eval)(" + jsStringLiteral(code) + ");var s=null;" +
            "if(v!==undefined&&v!==null){if(typeof v==='string'){s=v;}" +
            "else{try{s=JSON.stringify(v);}catch(e){s=String(v);}}}" +
            "return JSON.stringify({ok:true,value:s});}" +
            "catch(e){return '{\"ok\":false}';}})()"

    private fun jsStringLiteral(value: String): String =
        JSONObject.quote(value).replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")

    /** 在文档最前端（doctype 之后）注入 <base>，只影响相对地址解析，不改变文档 origin。 */
    private fun withBaseElement(html: String, baseUrl: String): String {
        val tag = "<base href=\"${escapeHtmlAttribute(baseUrl)}\">"
        val doctype = DOCTYPE_PATTERN.find(html)
        return if (doctype != null) {
            html.substring(0, doctype.range.last + 1) + tag + html.substring(doctype.range.last + 1)
        } else {
            tag + html
        }
    }

    private fun escapeHtmlAttribute(value: String): String = buildString {
        for (c in value) {
            when (c) {
                '&' -> append("&amp;")
                '"' -> append("&quot;")
                '<' -> append("&lt;")
                '>' -> append("&gt;")
                else -> append(c)
            }
        }
    }

    private fun isAllowedBaseUrl(url: String): Boolean {
        if (url.isEmpty() || url.length > MAX_BASE_URL_CHARS) return false
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        return (scheme == "http" || scheme == "https") && !uri.host.isNullOrEmpty()
    }

    /**
     * 校验浏览器目标 URL：只接受公开的 http/https URL，拒绝 userinfo、私网/回环/保留主机名
     * 与数字型主机绕过；返回 trim 后的原始 URL，任何不合规返回 null。
     */
    private fun parsePublicBrowserUrl(raw: String): String? {
        val value = raw.trim()
        if (value.isEmpty() || value.length > MAX_BROWSER_URL_CHARS) return null
        for (c in value) {
            if (c.code <= 0x20 || c.code == 0x7f || c == '\\') return null
        }
        val lower = value.lowercase(Locale.ROOT)
        val scheme = when {
            lower.startsWith("https://") -> "https"
            lower.startsWith("http://") -> "http"
            else -> return null
        }
        val authority = browserRawAuthority(value, scheme.length + 3) ?: return null
        // 任何形式的 userinfo / 凭据（含编码或多余 @）一律拒绝。
        if (authority.contains('@')) return null
        val hostPort = splitBrowserAuthority(authority) ?: return null
        val host = normalizeBrowserHost(hostPort.first) ?: return null
        val defaultPort = if (scheme == "https") DEFAULT_HTTPS_PORT else DEFAULT_HTTP_PORT
        val port = hostPort.second?.toIntOrNull() ?: defaultPort
        if (port !in 1..65535) return null
        val uri = try {
            Uri.parse(value)
        } catch (e: Exception) {
            return null
        }
        if (uri.scheme?.lowercase(Locale.ROOT) != scheme) return null
        if (uri.userInfo != null || uri.encodedUserInfo != null) return null
        if (uri.encodedAuthority?.contains('@') == true) return null
        val uriHost = uri.host?.lowercase(Locale.ROOT) ?: return null
        val rawHostLower = hostPort.first.lowercase(Locale.ROOT)
        val expectedHost = if (hostPort.first.contains(':')) "[$host]" else host
        if (uriHost != expectedHost && uriHost != host && uriHost != rawHostLower) return null
        val declaredPort = hostPort.second?.toIntOrNull()
        if (declaredPort == null) {
            if (uri.port != -1) return null
        } else if (uri.port != declaredPort) {
            return null
        }
        return value
    }

    /** 取 scheme:// 之后到路径/查询/片段之前的原始 authority；为空则非法。 */
    private fun browserRawAuthority(value: String, start: Int): String? {
        if (value.length <= start) return null
        var end = value.length
        for (i in start until value.length) {
            val c = value[i]
            if (c == '/' || c == '?' || c == '#') {
                end = i
                break
            }
        }
        val authority = value.substring(start, end)
        return authority.ifEmpty { null }
    }

    /** 把 authority 拆成 host 与可选端口；拒绝未加括号的 IPv6、多冒号与非法端口。 */
    private fun splitBrowserAuthority(authority: String): Pair<String, String?>? {
        if (authority.startsWith("[")) {
            val close = authority.indexOf(']')
            if (close <= 1) return null
            val host = authority.substring(1, close)
            if (!host.contains(':')) return null
            val rest = authority.substring(close + 1)
            val port = when {
                rest.isEmpty() -> null
                rest.startsWith(":") -> rest.substring(1)
                else -> return null
            }
            if (port != null && !isValidBrowserPort(port)) return null
            return host to port
        }
        val colon = authority.indexOf(':')
        if (colon < 0) return authority to null
        if (authority.indexOf(':', colon + 1) >= 0) return null
        val host = authority.substring(0, colon)
        val port = authority.substring(colon + 1)
        if (host.isEmpty() || !isValidBrowserPort(port)) return null
        return host to port
    }

    private fun isValidBrowserPort(text: String): Boolean {
        if (text.isEmpty() || text.length > 5 || !text.all { it in '0'..'9' }) return false
        val port = text.toIntOrNull() ?: return false
        return port in 1..65535
    }

    /**
     * 规范化并校验 host：仅允许公网域名或公网 IP 字面量，拒绝单标签主机名、保留内网后缀、
     * 私网/回环/链路本地/保留 IPv4 与 IPv6 字面量；不做 DNS 解析（不产生网络请求）。
     */
    private fun normalizeBrowserHost(rawHost: String): String? {
        if (rawHost.isEmpty()) return null
        if (rawHost.contains('%')) return null
        if (rawHost.contains(':')) {
            // 仅 IPv6 字面量：本地解析，不触发 DNS。
            val literal = rawHost.lowercase(Locale.ROOT)
            val addr = try {
                InetAddress.getByName(literal)
            } catch (e: Exception) {
                return null
            }
            if (addr.address.size != 16 || !isPublicBrowserAddress(addr)) return null
            return literal
        }
        val lower = rawHost.lowercase(Locale.ROOT)
        if (lower.endsWith(".")) return null
        val ascii = if (lower.all { it.code < 0x80 }) {
            lower
        } else {
            try {
                IDN.toASCII(lower, IDN.ALLOW_UNASSIGNED).lowercase(Locale.ROOT)
            } catch (e: Exception) {
                return null
            }
        }
        if (ascii.isEmpty() || ascii.length > MAX_HOST_CHARS || ascii.endsWith(".")) return null
        val labels = ascii.split('.')
        if (labels.size < 2) return null
        for (label in labels) {
            if (label.isEmpty() || label.length > 63) return null
            if (label.startsWith("-") || label.endsWith("-")) return null
            if (!label.all { it in 'a'..'z' || it in '0'..'9' || it == '-' }) return null
        }
        val last = labels.last()
        // 末段为纯数字或 0x 前缀时按 IP 字面量处理，避免 127.1 / 2130706433 之类绕过。
        if (last.all { it in '0'..'9' } || last.startsWith("0x")) {
            val addr = parseBrowserIpv4(ascii) ?: return null
            return if (isPublicBrowserAddress(addr)) ascii else null
        }
        if (ascii == "home.arpa" || ascii.endsWith(".home.arpa")) return null
        if (labels.last() in BROWSER_RESERVED_TLDS) return null
        return ascii
    }

    /** 严格解析点分十进制 IPv4（拒绝前导零、越界与简写形式），不触发 DNS。 */
    private fun parseBrowserIpv4(text: String): InetAddress? {
        val parts = text.split('.')
        if (parts.size != 4) return null
        val octets = ByteArray(4)
        for (i in 0 until 4) {
            val part = parts[i]
            if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' }) return null
            if (part.length > 1 && part[0] == '0') return null
            val value = part.toIntOrNull() ?: return null
            if (value !in 0..255) return null
            octets[i] = value.toByte()
        }
        return try {
            InetAddress.getByAddress(octets)
        } catch (e: Exception) {
            null
        }
    }

    /** 只接受公网单播地址：拒绝 any/loopback/link-local/site-local/multicast 与保留网段。 */
    private fun isPublicBrowserAddress(addr: InetAddress): Boolean {
        if (addr.isAnyLocalAddress || addr.isLoopbackAddress || addr.isLinkLocalAddress ||
            addr.isSiteLocalAddress || addr.isMulticastAddress
        ) return false
        val bytes = addr.address
        if (bytes.size == 4) {
            val b0 = bytes[0].toInt() and 0xff
            val b1 = bytes[1].toInt() and 0xff
            val b2 = bytes[2].toInt() and 0xff
            if (b0 == 0 || b0 == 10 || b0 == 127) return false
            if (b0 == 100 && b1 in 64..127) return false // 100.64.0.0/10 CGNAT
            if (b0 == 169 && b1 == 254) return false // 169.254.0.0/16
            if (b0 == 172 && b1 in 16..31) return false // 172.16.0.0/12
            if (b0 == 192 && b1 == 0 && (b2 == 0 || b2 == 2)) return false // 192.0.0.0/24, 192.0.2.0/24
            if (b0 == 192 && b1 == 168) return false // 192.168.0.0/16
            if (b0 == 198 && (b1 == 18 || b1 == 19)) return false // 198.18.0.0/15
            if (b0 == 198 && b1 == 51 && b2 == 100) return false // 198.51.100.0/24
            if (b0 == 203 && b1 == 0 && b2 == 113) return false // 203.0.113.0/24
            if (b0 >= 224) return false // 组播与保留/广播
            return true
        }
        if (bytes.size == 16) {
            val b0 = bytes[0].toInt() and 0xff
            val b1 = bytes[1].toInt() and 0xff
            val prefixZero = (0..9).all { bytes[it].toInt() == 0 }
            if (prefixZero) {
                val b10 = bytes[10].toInt() and 0xff
                val b11 = bytes[11].toInt() and 0xff
                if ((b10 == 0xff && b11 == 0xff) || (b10 == 0 && b11 == 0)) {
                    val mapped = try {
                        InetAddress.getByAddress(byteArrayOf(bytes[12], bytes[13], bytes[14], bytes[15]))
                    } catch (e: Exception) {
                        return false
                    }
                    return isPublicBrowserAddress(mapped)
                }
            }
            if ((b0 and 0xfe) == 0xfc) return false // fc00::/7 ULA
            if (b0 == 0xfe && (b1 and 0xc0) == 0x80) return false // fe80::/10
            if (b0 == 0xff) return false // 组播
            if (b0 == 0x20 && b1 == 0x01 && (bytes[2].toInt() and 0xff) == 0x0d &&
                (bytes[3].toInt() and 0xff) == 0xb8
            ) return false // 2001:db8::/32 文档保留
            return true
        }
        return false
    }

    private fun utf8Bytes(value: String): Int = value.toByteArray(Charsets.UTF_8).size

    private class Pending(
        val requestId: String?,
        val result: MethodChannel.Result,
        val script: String?,
    ) {
        var webView: WebView? = null; var timeout: Runnable? = null
        var started = false; var finished = false; var scriptResult: String? = null
    }

    private class LoadPending(
        val requestId: String?,
        val result: MethodChannel.Result,
        val script: String?,
    ) {
        var webView: WebView? = null
        var timeout: Runnable? = null
        var started = false
        var finished = false
        var scriptResult: String? = null
        var overrideUrl: String? = null
        var initialUrl: String = ""
    }

    private class BrowserSession(val url: String) {
        val results = ArrayList<MethodChannel.Result>()
        var webView: WebView? = null
        var dialog: AlertDialog? = null
        var timeout: Runnable? = null
        var finished = false
    }

    private companion object {
        const val MAX_HTML_BYTES = 2 * 1024 * 1024
        const val MAX_SCRIPT_BYTES = 128 * 1024
        const val MAX_RESULT_BYTES = 512 * 1024
        const val MAX_BASE_URL_CHARS = 8_192
        const val MAX_BROWSER_URL_CHARS = 8_192
        const val MAX_BROWSER_TITLE_CHARS = 256
        const val DEFAULT_BROWSER_TITLE = "网页浏览"
        const val BROWSER_DEFAULT_TIMEOUT_MS = 120_000L
        const val BROWSER_MIN_TIMEOUT_MS = 10_000L
        const val BROWSER_MAX_TIMEOUT_MS = 600_000L
        const val DEFAULT_HTTP_PORT = 80
        const val DEFAULT_HTTPS_PORT = 443
        const val MAX_HOST_CHARS = 253
        val BROWSER_RESERVED_TLDS = setOf(
            "localhost", "local", "internal", "lan", "home", "intranet", "corp", "private",
        )
        const val DEFAULT_TIMEOUT_MS = 15_000L
        const val MIN_TIMEOUT_MS = 100L
        const val MAX_TIMEOUT_MS = 60_000L
        val DOCTYPE_PATTERN = Regex("^\uFEFF?\\s*<!doctype[^>]*>", RegexOption.IGNORE_CASE)
        const val DOM_SCRIPT =
            "(function(){try{var d=document.documentElement;return JSON.stringify({ok:true,value:d?d.outerHTML:''});}" +
                "catch(e){return '{\"ok\":false}';}})()"
    }
}
