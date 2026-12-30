package dev.example.legado_cross

import android.app.Activity
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.webkit.*
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayInputStream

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
 */
class SourceWebViewChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var active: Pending? = null
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "render" -> return handleRender(call, result)
            "cancel", "close" -> return handleCancel(call, result)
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
        result.success(null)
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

    private fun utf8Bytes(value: String): Int = value.toByteArray(Charsets.UTF_8).size

    private class Pending(
        val requestId: String?,
        val result: MethodChannel.Result,
        val script: String?,
    ) {
        var webView: WebView? = null; var timeout: Runnable? = null
        var started = false; var finished = false; var scriptResult: String? = null
    }

    private companion object {
        const val MAX_HTML_BYTES = 2 * 1024 * 1024
        const val MAX_SCRIPT_BYTES = 128 * 1024
        const val MAX_RESULT_BYTES = 512 * 1024
        const val MAX_BASE_URL_CHARS = 8_192
        const val DEFAULT_TIMEOUT_MS = 15_000L
        const val MIN_TIMEOUT_MS = 100L
        const val MAX_TIMEOUT_MS = 60_000L
        val DOCTYPE_PATTERN = Regex("^\uFEFF?\\s*<!doctype[^>]*>", RegexOption.IGNORE_CASE)
        const val DOM_SCRIPT =
            "(function(){try{var d=document.documentElement;return JSON.stringify({ok:true,value:d?d.outerHTML:''});}" +
                "catch(e){return '{\"ok\":false}';}})()"
    }
}
