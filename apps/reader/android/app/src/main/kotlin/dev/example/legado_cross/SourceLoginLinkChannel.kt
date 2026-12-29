package dev.example.legado_cross

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.IDN
import java.net.InetAddress
import java.util.Locale

/**
 * 书源登录链接通道（legado/source_login_link）。
 *
 * 只响应用户明确点击后的 `open({sourceUrl, url})`：把经校验为公开 HTTPS 且与书源同源
 * （协议、host、端口三者一致）的链接交给系统浏览器打开；成功仅返回 true，表示已发起
 * 浏览器打开，不表示登录成功，也不等待或处理任何回跳。
 *
 * 安全边界：
 * - 只接受 sourceUrl / url 两个参数，出现其他参数一律拒绝，绝不把任何参数、凭据、
 *   头部、extra、grant、clipData 或 cookie 转交给 Intent 或浏览器；
 * - 拒绝非 https 的自定义 scheme、userinfo（凭据）、私网/回环/链路本地/保留地址、
 *   单标签主机名与数字型主机名绕过；
 * - 不创建或复用 WebView，不注入脚本，不注册回调，不读写 CookieManager，不隐式自动启动；
 * - 错误只返回固定错误码与固定文案，不回显 URL、主机名或异常文本。
 */
class SourceLoginLinkChannel(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> handleOpen(call, result)
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
    }

    private fun handleOpen(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) return result.error("unavailable", "Login link channel unavailable", null)
        val args = call.arguments as? Map<*, *>
            ?: return result.error("invalidRequest", "open requires sourceUrl and url", null)
        if (args.keys.any { it != "sourceUrl" && it != "url" }) {
            return result.error("invalidRequest", "open accepts only sourceUrl and url", null)
        }
        val sourceRaw = args["sourceUrl"] as? String
        val targetRaw = args["url"] as? String
        if (sourceRaw == null || targetRaw == null) {
            return result.error("invalidRequest", "open requires sourceUrl and url", null)
        }
        val source = parsePublicHttps(sourceRaw)
            ?: return result.error("invalidSourceUrl", "Source URL must be a public https origin", null)
        val target = parsePublicHttps(targetRaw)
            ?: return result.error("invalidUrl", "Login URL must be a public https origin", null)
        if (source.scheme != target.scheme || source.host != target.host || source.port != target.port) {
            return result.error("originMismatch", "Login URL must be same-origin with source", null)
        }
        if (activity.isFinishing || activity.isDestroyed) {
            return result.error("unavailable", "Login link channel unavailable", null)
        }
        // 全新 Intent：只带 ACTION_VIEW + 已校验 URL + BROWSABLE 类别，不附加任何 extra、
        // header、grant、clipData、referrer 或启动 flag，交由系统浏览器处理。
        val intent = Intent(Intent.ACTION_VIEW, target.uri).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
        }
        try {
            activity.startActivity(intent)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            result.error("browserUnavailable", "No browser available", null)
        } catch (e: SecurityException) {
            result.error("openFailed", "Unable to open browser", null)
        } catch (e: Exception) {
            result.error("openFailed", "Unable to open browser", null)
        }
    }

    /** 解析并校验一个公开 HTTPS URL；任何不合规都返回 null（调用方只回固定错误码）。 */
    private fun parsePublicHttps(raw: String): HttpsOrigin? {
        val value = raw.trim()
        if (value.isEmpty() || value.length > MAX_URL_CHARS) return null
        if (!value.startsWith("https://", ignoreCase = true)) return null
        for (c in value) {
            if (c.code <= 0x20 || c.code == 0x7f || c == '\\') return null
        }
        val authority = rawAuthority(value) ?: return null
        // 任何形式的 userinfo / 凭据（含编码或多余 @）一律拒绝。
        if (authority.contains('@')) return null
        val hostPort = splitAuthority(authority) ?: return null
        val host = normalizeHost(hostPort.first) ?: return null
        val port = hostPort.second?.toIntOrNull() ?: DEFAULT_HTTPS_PORT
        if (port !in 1..65535) return null
        val uri = try {
            Uri.parse(value)
        } catch (e: Exception) {
            return null
        }
        if (uri.scheme?.lowercase(Locale.ROOT) != "https") return null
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
        return HttpsOrigin("https", host, port, uri)
    }

    /** 取 https:// 之后到路径/查询/片段之前的原始 authority；为空则非法。 */
    private fun rawAuthority(value: String): String? {
        val start = HTTPS_PREFIX_LENGTH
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
    private fun splitAuthority(authority: String): Pair<String, String?>? {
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
            if (port != null && !isValidPortText(port)) return null
            return host to port
        }
        val colon = authority.indexOf(':')
        if (colon < 0) return authority to null
        if (authority.indexOf(':', colon + 1) >= 0) return null
        val host = authority.substring(0, colon)
        val port = authority.substring(colon + 1)
        if (host.isEmpty() || !isValidPortText(port)) return null
        return host to port
    }

    private fun isValidPortText(text: String): Boolean {
        if (text.isEmpty() || text.length > 5 || !text.all { it in '0'..'9' }) return false
        val port = text.toIntOrNull() ?: return false
        return port in 1..65535
    }

    /**
     * 规范化并校验 host：仅允许公网域名或公网 IP 字面量，拒绝单标签主机名、保留内网后缀、
     * 私网/回环/链路本地/保留 IPv4 与 IPv6 字面量；不做 DNS 解析（不产生网络请求）。
     */
    private fun normalizeHost(rawHost: String): String? {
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
            if (addr.address.size != 16 || !isPublicAddress(addr)) return null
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
            val addr = parseIpv4Literal(ascii) ?: return null
            return if (isPublicAddress(addr)) ascii else null
        }
        if (isReservedHostname(labels)) return null
        return ascii
    }

    /** 严格解析点分十进制 IPv4（拒绝前导零、越界与简写形式），不触发 DNS。 */
    private fun parseIpv4Literal(text: String): InetAddress? {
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

    private fun isReservedHostname(labels: List<String>): Boolean {
        val host = labels.joinToString(".")
        if (host == "localhost" || host == "local" || host == "internal" || host == "home.arpa") return true
        val tld = labels.last()
        return tld in RESERVED_TLDS
    }

    /** 只接受公网单播地址：拒绝 any/loopback/link-local/site-local/multicast 与保留网段。 */
    private fun isPublicAddress(addr: InetAddress): Boolean {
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
                    return isPublicAddress(mapped)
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

    private data class HttpsOrigin(val scheme: String, val host: String, val port: Int, val uri: Uri)

    private companion object {
        const val HTTPS_PREFIX_LENGTH = 8
        const val DEFAULT_HTTPS_PORT = 443
        const val MAX_URL_CHARS = 8_192
        const val MAX_HOST_CHARS = 253
        val RESERVED_TLDS = setOf(
            "localhost", "local", "internal", "lan", "home", "intranet", "corp", "private",
        )
    }
}
