import 'dart:typed_data';

/// 书源 HTTP 请求描述。
///
/// 仅定义契约；抓取、编码、重试、Cookie 等由后续 Wave 3C 实现。
class SourceRequest {
  const SourceRequest({
    required this.url,
    this.method = defaultMethod,
    this.headers = const <String, String>{},
    this.body,
    this.bodyBytes,
    this.charset,
    this.timeout = defaultTimeout,
    this.followRedirects = defaultFollowRedirects,
    this.proxy,
    this.dnsIp,
    this.enabledCookieJar = defaultEnabledCookieJar,
  });

  /// 默认 HTTP 方法。
  static const String defaultMethod = 'GET';

  /// 默认请求超时时间。
  static const Duration defaultTimeout = Duration(seconds: 30);

  /// 默认是否跟随重定向。
  static const bool defaultFollowRedirects = true;

  /// 默认是否启用书源 CookieJar（自动保存响应 Set-Cookie）。
  static const bool defaultEnabledCookieJar = true;

  final String url;

  /// HTTP 方法，如 GET / POST / HEAD。
  final String method;

  /// 请求头：书源级 `header` 与 URL 尾随选项 `headers` 经大小写不敏感
  /// 合并、请求级覆盖书源级后的最终结果。
  final Map<String, String> headers;

  /// 请求体文本（与 [bodyBytes] 二选一，优先 [bodyBytes]）。
  final String? body;

  /// 请求体字节（二进制上传等场景）。
  final List<int>? bodyBytes;

  /// 响应解码字符集（如 'gbk'）；null 表示按响应头/内容自动检测。
  final String? charset;

  final Duration timeout;

  /// 是否跟随重定向。
  final bool followRedirects;

  /// 代理地址，如 `socks5://127.0.0.1:1080`（与 [dnsIp] 互斥）。
  final String? proxy;

  /// 指定 DNS 解析 IP。
  final String? dnsIp;

  /// 书源级 `enabledCookieJar` 开关。
  ///
  /// 官方文档只确证该字段用于“自动保存响应 Set-Cookie”；据此最小实现为：
  /// `true` 时把响应 `Set-Cookie` 写入 [CookieStore]，`false` 时不写入。
  /// 公开代码推断 `false` 不阻止附带 [CookieStore] 中已保存的 Cookie，
  /// 手工 `Cookie` 请求头行为不变；该推断非官方明文，且当前 [CookieStore]
  /// 按 URL/domain 工作，没有书源分区。
  final bool enabledCookieJar;
}

/// 书源 HTTP 响应。
class SourceResponse {
  const SourceResponse({
    required this.url,
    required this.statusCode,
    required this.body,
    this.headers = const <String, String>{},
    this.setCookieHeaders = const <String>[],
    this.contentType,
    this.charset,
    this.bodyBytes,
    this.duration = Duration.zero,
  });

  /// 最终 URL（重定向后的地址）。
  final String url;
  final int statusCode;

  /// 按 [charset] 解码后的响应文本。
  final String body;

  /// 响应头（键为小写或原始大小写，实现应保证 [header] 查询不区分大小写）。
  final Map<String, String> headers;

  /// 响应中的 Set-Cookie 原始行，供 CookieStore 写入。
  final List<String> setCookieHeaders;

  final String? contentType;

  /// 实际用于解码的字符集。
  final String? charset;

  /// 原始响应字节（可选，供图片/二进制场景）。
  final Uint8List? bodyBytes;

  final Duration duration;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  /// 不区分大小写读取响应头。
  String? header(String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }
}

/// Cookie 存取抽象（对应规范中 enabledCookieJar / cookie.* 桥接）。
abstract interface class CookieStore {
  /// 返回可拼入 Cookie 请求头的文本；无 Cookie 时返回 null。
  String? getCookieHeader(String url);

  /// 写入响应中的 Set-Cookie 列表。
  void saveFromResponse(String url, List<String> setCookieHeaders);

  /// 清理指定 URL 的 Cookie。
  void clear(String url);
}

/// 书源 HTTP 客户端契约（Wave 3C 实现）。
abstract interface class SourceHttpClient {
  /// 发送请求；实现负责字符集解码、Cookie、header 合并、重试与超时。
  Future<SourceResponse> send(SourceRequest request);

  /// 释放底层资源。
  void close();
}
