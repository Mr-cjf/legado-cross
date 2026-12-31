/// 书源挑战页自动人机验证的目标地址与 Cookie / User-Agent 工具（纯函数）。
///
/// 本文件只做字符串与 URI 判定，不做 DNS、不发网络请求，供 `SourceParser`
/// 的挑战恢复闭环与其它调用方复用同一套口径：
/// - [resolveBrowserAwaitUrl]：解析并校验「与书源来源同源」的 http(s) 目标地址；
/// - [isPublicBrowserAwaitHost]：拒绝单标签主机名、内网域名后缀与非公网 IP 字面量；
/// - [browserAwaitCookieLines]：把 `a=b; c=d` 形态的 Cookie 头拆成 Set-Cookie 行；
/// - [pickAwaitUserAgent]：大小写不敏感取请求头 `User-Agent`，缺失回落默认 UA。
library;

import 'dart:io' show InternetAddress;

import '../engine/dart_io_source_http_client.dart';

/// 内网 / mDNS / 保留域名后缀：主机名命中即判为非公网。
///
/// 只按后缀字面判断，不做 DNS 解析；`localhost` 与单标签主机名在调用方
/// 另行拒绝（[isPublicBrowserAwaitHost]）。
const List<String> _privateHostSuffixes = <String>[
  '.local',
  '.internal',
  '.lan',
  '.home.arpa',
];

/// 解析并校验浏览器人机验证的目标地址：必须与书源来源同源。
///
/// 规则：
/// 1. [raw] 先 trim，空串或含控制字符（< 0x20 或 0x7f）直接拒绝；
/// 2. `Uri.tryParse` 失败或带 userinfo 直接拒绝；
/// 3. 相对地址按 [sourceUri] 解析（`resolveUri`）；
/// 4. 最终地址必须是 http(s)、host 非空、端口 1..65535；
/// 5. 必须与 [sourceUri] 同 scheme / 规范化 host / 有效端口。
///
/// 任一校验失败返回 null；不抛错、不发起网络请求。
Uri? resolveBrowserAwaitUrl({required String raw, required Uri sourceUri}) {
  final text = raw.trim();
  if (text.isEmpty || _hasControlCharacters(text)) return null;
  final parsed = Uri.tryParse(text);
  if (parsed == null || parsed.userInfo.isNotEmpty) return null;
  final Uri target;
  try {
    target = sourceUri.resolveUri(parsed);
  } catch (_) {
    return null;
  }
  if (!_isUsableHttpUri(target)) return null;
  if (!_sameOrigin(target, sourceUri)) return null;
  return target;
}

/// 判定 [uri] 的主机是否属于公网单播地址（供自动弹窗前的安全校验）。
///
/// 拒绝：
/// - 空 host；
/// - IP 字面量（`InternetAddress.tryParse`，不做 DNS）中的私网 / 回环 / 链路本地 /
///   CGNAT / 组播 / 文档保留段与 IPv4 映射地址；
/// - 单标签主机名（无 `.`，涵盖 `localhost`）、`*.localhost`；
/// - `home.arpa` 与 `*.local` / `*.internal` / `*.lan` / `*.home.arpa`。
bool isPublicBrowserAwaitHost(Uri uri) {
  final host = _normalizeHost(uri.host);
  if (host.isEmpty) return false;
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return _isPublicAddress(literal);
  if (!host.contains('.')) return false;
  if (host == 'localhost' || host.endsWith('.localhost')) return false;
  if (host == 'home.arpa') return false;
  for (final suffix in _privateHostSuffixes) {
    if (host.endsWith(suffix)) return false;
  }
  return true;
}

/// 把 `a=b; c=d` 形态的 Cookie 头拆成多条 Set-Cookie 行，交给
/// `CookieStore.saveFromResponse`（补 `Path=/`，https 目标补 `; Secure`）。
///
/// 空片段、不含 `=`、名为空或值为空的片段直接跳过；不保留原始 Cookie 头，
/// 也不回传 Cookie 值。
List<String> browserAwaitCookieLines(String header, Uri target) {
  final secureSuffix =
      target.scheme.toLowerCase() == 'https' ? '; Secure' : '';
  final lines = <String>[];
  for (final part in header.split(';')) {
    final text = part.trim();
    if (text.isEmpty) continue;
    final eq = text.indexOf('=');
    if (eq <= 0) continue;
    final name = text.substring(0, eq).trim();
    final value = text.substring(eq + 1).trim();
    if (name.isEmpty || value.isEmpty) continue;
    lines.add('$name=$value; Path=/$secureSuffix');
  }
  return lines;
}

/// 取验证窗口应使用的 User-Agent：大小写不敏感读 [headers] 的 `User-Agent`。
///
/// 显式配置且去空白后非空时使用书源自己的 UA（与 Dart 请求保持一致）；
/// 缺失、空白时回落 [DartIoSourceHttpClient.defaultUserAgentValue]。
String pickAwaitUserAgent(Map<String, String> headers) {
  for (final entry in headers.entries) {
    if (entry.key.trim().toLowerCase() != 'user-agent') continue;
    final value = entry.value.trim();
    if (value.isNotEmpty) return value;
  }
  return DartIoSourceHttpClient.defaultUserAgentValue;
}

/// 是否为可用的 http(s) 绝对地址（无 userinfo、端口有效、host 非空）。
bool _isUsableHttpUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
  return true;
}

/// 同 scheme / 规范化 host / 有效端口判定。
bool _sameOrigin(Uri a, Uri b) {
  if (a.scheme.toLowerCase() != b.scheme.toLowerCase()) return false;
  if (_normalizeHost(a.host) != _normalizeHost(b.host)) return false;
  return _effectivePort(a) == _effectivePort(b);
}

int _effectivePort(Uri uri) {
  if (uri.hasPort) return uri.port;
  return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
}

/// 规范化 host：trim、小写、去 IPv6 方括号、去 FQDN 尾随点。
String _normalizeHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.length > 2 && host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

bool _hasControlCharacters(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7f) return true;
  }
  return false;
}

/// 只接受公网单播地址：拒绝 any / loopback / link-local / site-local /
/// multicast 与保留网段（与 Android 宿主 `SourceWebViewChannel.kt` 同口径）。
bool _isPublicAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    if (b0 == 0 || b0 == 10 || b0 == 127) return false;
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return false; // 100.64.0.0/10 CGNAT
    if (b0 == 169 && b1 == 254) return false; // 169.254.0.0/16
    if (b0 == 172 && b1 >= 16 && b1 <= 31) return false; // 172.16.0.0/12
    if (b0 == 192 && b1 == 0 && (b2 == 0 || b2 == 2)) return false; // 192.0.0.0/24, 192.0.2.0/24
    if (b0 == 192 && b1 == 168) return false; // 192.168.0.0/16
    if (b0 == 198 && (b1 == 18 || b1 == 19)) return false; // 198.18.0.0/15
    if (b0 == 198 && b1 == 51 && b2 == 100) return false; // 198.51.100.0/24
    if (b0 == 203 && b1 == 0 && b2 == 113) return false; // 203.0.113.0/24
    if (b0 >= 224) return false; // 组播与保留 / 广播
    return true;
  }
  if (bytes.length == 16) {
    final b0 = bytes[0];
    final b1 = bytes[1];
    final prefixZero = bytes.take(10).every((byte) => byte == 0);
    if (prefixZero) {
      final b10 = bytes[10];
      final b11 = bytes[11];
      if ((b10 == 0xff && b11 == 0xff) || (b10 == 0 && b11 == 0)) {
        final mapped = InternetAddress.fromRawAddress(bytes.sublist(12));
        return _isPublicAddress(mapped);
      }
    }
    if ((b0 & 0xfe) == 0xfc) return false; // fc00::/7 ULA
    if (b0 == 0xfe && (b1 & 0xc0) == 0x80) return false; // fe80::/10
    if (b0 == 0xff) return false; // 组播
    if (b0 == 0x20 && b1 == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) {
      return false; // 2001:db8::/32 文档保留
    }
    return true;
  }
  return false;
}
