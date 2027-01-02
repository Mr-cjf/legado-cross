/// 图片请求头模型与纯函数构造。
///
/// 只透传三类非敏感请求头：`Referer`、`User-Agent`、`Cookie`；
/// `Authorization`、`Proxy-Authorization`、`X-Api-Key` 等敏感头一律不复制。
/// 值以 `@js:` 开头的书源 header 键直接跳过（图片请求不执行任何 JS）。
library;

/// 一次图片请求应携带的 HTTP 请求头（键为规范大小写，只含非敏感头）。
class ImageRequestHeaders {
  const ImageRequestHeaders({this.headers = const <String, String>{}});

  /// 请求头映射，例如 `{'Referer': 'https://a.example/', 'User-Agent': '...'}`。
  final Map<String, String> headers;

  /// 大小写不敏感地读取某个请求头的值；不存在返回 null。
  String? operator [](String name) {
    final wanted = name.trim().toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.trim().toLowerCase() == wanted) return entry.value;
    }
    return null;
  }

  bool get isEmpty => headers.isEmpty;

  bool get isNotEmpty => headers.isNotEmpty;

  /// 转为普通 map（副本），可直接交给 HttpClient/HttpHeaders 使用。
  Map<String, String> toMap() => Map<String, String>.unmodifiable(headers);

  @override
  String toString() => 'ImageRequestHeaders($headers)';
}

/// 从书源 header map、图片块 Referer、目标地址与书源/页面的来源构建请求头。
///
/// 规则：
/// - Referer：优先 [blockReferer]（非空时），否则回退到书源 header 中的
///   `Referer`（再退到 `Referrer`）；空的或 `@js:` 开头的值不使用。
/// - User-Agent：取书源 header 的 `User-Agent`（键名大小写不敏感）。
/// - Cookie：仅当 [targetUri] 与书源来源或页面来源**同源**时附带；默认不附带。
///   * 推荐传入 [sourceUri] / [pageUri]（书源地址/页面地址的完整 URI）：按
///     scheme + host（忽略大小写）+ 有效端口（http=80、https=443，缺省按 scheme
///     取默认端口）严格比较，避免 https 页面的 Cookie 发往 http 图床或不同端口。
///   * 兼容旧调用：[sourceHost] / [pageHost] 仍可用，但只比较 host（忽略 scheme
///     与端口），不安全，仅为不破坏既有接线而保留；新接线应改传 Uri 参数。
///   * [sourceUri]/[pageUri] 与 [sourceHost]/[pageHost] 同时传入时 Uri 参数优先；
///     传入的 Uri 缺少 scheme 或 host 时回退到对应的旧 host 参数。
///   * 书源来源或页面来源任一与目标同源即附带。
/// - 其它 header（含 `Authorization` 等敏感头）不复制。
/// - 书源 header 中值以 `@js:` 开头的键一律跳过。
///
/// 旧参数说明：[sourceHost]/[pageHost] 可传纯 host（`img.example.com`）、
/// `host:port` 或完整 URL，函数内部会提取其 host 部分再比较（仅比较 host）。
ImageRequestHeaders buildImageRequestHeaders({
  required Uri targetUri,
  Map<String, String> sourceHeaders = const <String, String>{},
  String blockReferer = '',
  String sourceHost = '',
  String pageHost = '',
  Uri? sourceUri,
  Uri? pageUri,
}) {
  // 规范化书源 header：键小写去空白，跳过 @js: 动态值，先出现的键优先。
  final normalized = <String, String>{};
  sourceHeaders.forEach((rawKey, rawValue) {
    final key = rawKey.trim().toLowerCase();
    final value = rawValue.trim();
    if (key.isEmpty || value.isEmpty) return;
    if (value.toLowerCase().startsWith('@js:')) return;
    normalized.putIfAbsent(key, () => value);
  });

  final result = <String, String>{};

  final trimmedBlockReferer = blockReferer.trim();
  final sourceReferer = normalized['referer'] ?? normalized['referrer'] ?? '';
  final referer = trimmedBlockReferer.isNotEmpty
      ? trimmedBlockReferer
      : sourceReferer;
  if (referer.isNotEmpty && !referer.toLowerCase().startsWith('@js:')) {
    result['Referer'] = referer;
  }

  final userAgent = normalized['user-agent'];
  if (userAgent != null && userAgent.isNotEmpty) {
    result['User-Agent'] = userAgent;
  }

  final cookie = normalized['cookie'];
  final targetHost = targetUri.host.trim().toLowerCase();
  if (cookie != null && cookie.isNotEmpty && targetHost.isNotEmpty) {
    final sameOrigin =
        _matchesOrigin(
          targetUri: targetUri,
          originUri: sourceUri,
          legacyHost: sourceHost,
        ) ||
        _matchesOrigin(
          targetUri: targetUri,
          originUri: pageUri,
          legacyHost: pageHost,
        );
    if (sameOrigin) {
      result['Cookie'] = cookie;
    }
  }

  return ImageRequestHeaders(headers: Map<String, String>.unmodifiable(result));
}

/// 判断某个来源与 [targetUri] 是否同源。
///
/// 优先使用 [originUri]：有非空 scheme 与 host 时按 scheme + host + 有效端口
/// 严格比较；否则回退到旧路径 [legacyHost]，仅按 host（忽略 scheme 与端口）比较。
bool _matchesOrigin({
  required Uri targetUri,
  required Uri? originUri,
  required String legacyHost,
}) {
  if (originUri != null &&
      originUri.scheme.isNotEmpty &&
      originUri.host.isNotEmpty) {
    return _sameOrigin(targetUri, originUri);
  }
  final source = _normalizeHost(legacyHost);
  return source.isNotEmpty && source == targetUri.host.trim().toLowerCase();
}

/// scheme + host + 有效端口 全部一致才算同源（scheme/host 忽略大小写）。
bool _sameOrigin(Uri targetUri, Uri originUri) {
  if (targetUri.scheme.isEmpty || originUri.scheme.isEmpty) return false;
  if (targetUri.scheme.toLowerCase() != originUri.scheme.toLowerCase()) {
    return false;
  }
  final targetHost = targetUri.host.trim().toLowerCase();
  if (targetHost.isEmpty) return false;
  if (targetHost != originUri.host.trim().toLowerCase()) return false;
  return _effectivePort(targetUri) == _effectivePort(originUri);
}

/// 有效端口：显式端口优先；缺省时 [Uri.port] 按 scheme 给出默认端口
/// （http/ws=80、https/wss=443），其它 scheme 无默认端口时为 0。
int _effectivePort(Uri uri) => uri.port;

/// 从 host、host:port 或完整 URL 中提取规范化的小写 host。
String _normalizeHost(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  final candidate = value.contains('://') ? value : 'http://$value';
  final parsed = Uri.tryParse(candidate);
  if (parsed != null && parsed.host.isNotEmpty) {
    return parsed.host.toLowerCase();
  }
  return value.toLowerCase();
}
