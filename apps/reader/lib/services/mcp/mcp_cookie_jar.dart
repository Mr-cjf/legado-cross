import '../../core/contracts/source_http_client.dart';

/// MCP Cookie 适配器：把 cookies 工具映射到 core 的 [CookieStore]。
///
/// 本工程当前只有单一 Cookie 层（`AppServices.cookieStore` 内存存储，HTTP 客户端共用），
/// 没有独立的 WebView 会话层；因此：
/// - `get_cookies` 读取该层（按 url 的 host 匹配，含父域 Cookie）；
/// - `set_cookie` 与已有 Cookie 合并（同名覆盖，其余保留）后写回该层；
/// - `clear_cookies` 清理该层中 url 适用域名的全部 Cookie。
class McpCookieJar {
  McpCookieJar(this._store);

  final CookieStore _store;

  /// 持久 Cookie 的 Max-Age（秒）：写入后不随会话过期。
  static const int persistentMaxAgeSeconds = 365 * 24 * 3600;

  /// 读取 [url] 适用的 Cookie 文本；没有 Cookie 时返回 null。
  String? read(String url) {
    final header = _store.getCookieHeader(url);
    if (header == null || header.trim().isEmpty) return null;
    return header;
  }

  /// 将 [pairs] 与 [url] 已有 Cookie 合并后写回该层；同名项以新值为准。
  ///
  /// https URL 写入的 Cookie 追加 `; Secure`。
  /// 注意：底层 [CookieStore] 没有枚举/更新 API，因此先清理该域名再回写合并结果
  /// （该域名下不匹配 [url] 路径的旧 Cookie 会随之丢失）。
  void writePersistent(String url, Map<String, String> pairs) {
    if (pairs.isEmpty) return;
    final uri = Uri.tryParse(url);
    final secure = uri != null && uri.scheme.toLowerCase() == 'https';
    final merged = <String, String>{
      ...parseCookieHeader(_store.getCookieHeader(url) ?? ''),
      ...pairs,
    };
    _store.clear(url);
    _store.saveFromResponse(url, <String>[
      for (final entry in merged.entries)
        '${entry.key}=${entry.value}; Path=/; Max-Age=$persistentMaxAgeSeconds'
            '${secure ? '; Secure' : ''}',
    ]);
  }

  /// 清理 [url] 适用域名下的全部 Cookie。
  void clear(String url) => _store.clear(url);

  /// 解析 `name=value; name2=value2` 形式的 Cookie 文本（非法片段忽略）。
  static Map<String, String> parseCookieHeader(String header) {
    final result = <String, String>{};
    for (final segment in header.split(';')) {
      final part = segment.trim();
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      if (name.isEmpty) continue;
      result[name] = part.substring(eq + 1).trim();
    }
    return result;
  }
}
