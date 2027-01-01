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
    this.dnsIps,
    this.enabledCookieJar = defaultEnabledCookieJar,
    this.maxResponseBytes,
  }) : assert(
         maxResponseBytes == null || maxResponseBytes > 0,
         'maxResponseBytes 必须是正整数；null 表示不额外限制',
       );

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

  /// 去重后的全部已验证解析 IP 候选（按优先级排序）。
  ///
  /// 与 [dnsIp] 语义一致但允许连接层轮换：连接失败时按顺序尝试下一地址，
  /// 直到全部尝试失败或预算耗尽。与 [dnsIp]、[proxy] 三者互斥；只指定
  /// [dnsIp] 时保持原有单 IP 语义不变。Host 头、TLS SNI 与证书校验仍使用
  /// URL 原域名，绝不因轮换放宽。
  final List<String>? dnsIps;

  /// 书源级 `enabledCookieJar` 开关。
  ///
  /// 官方文档只确证该字段用于“自动保存响应 Set-Cookie”；据此最小实现为：
  /// `true` 时把响应 `Set-Cookie` 写入 [CookieStore]，`false` 时不写入。
  /// 公开代码推断 `false` 不阻止附带 [CookieStore] 中已保存的 Cookie，
  /// 手工 `Cookie` 请求头行为不变；该推断非官方明文，且当前 [CookieStore]
  /// 按 URL/domain 工作，没有书源分区。
  final bool enabledCookieJar;

  /// 响应体字节上限；null 表示不额外限制（保持既有默认行为）。
  ///
  /// 只接受正数：非正值不是“放宽限制”的写法，客户端会明确拒绝，禁止静默
  /// 失去上限。实现必须在接收响应流时累计字节，超限立即取消订阅并报告
  /// `response_too_large` 资源诊断，不得先拼完整响应再判断。
  final int? maxResponseBytes;

  /// 复制请求并覆盖部分字段。
  ///
  /// [maxResponseBytes] 按“原有限额与新限额取较小值”合并：重定向或包装复制
  /// 只能收紧、不能放大已有上限；调用方传 null 表示保留原有限额。
  SourceRequest copyWith({
    String? url,
    String? method,
    Map<String, String>? headers,
    String? body,
    List<int>? bodyBytes,
    String? charset,
    Duration? timeout,
    bool? followRedirects,
    String? proxy,
    String? dnsIp,
    List<String>? dnsIps,
    bool? enabledCookieJar,
    int? maxResponseBytes,
  }) {
    return SourceRequest(
      url: url ?? this.url,
      method: method ?? this.method,
      headers: headers ?? this.headers,
      body: body ?? this.body,
      bodyBytes: bodyBytes ?? this.bodyBytes,
      charset: charset ?? this.charset,
      timeout: timeout ?? this.timeout,
      followRedirects: followRedirects ?? this.followRedirects,
      proxy: proxy ?? this.proxy,
      dnsIp: dnsIp ?? this.dnsIp,
      dnsIps: dnsIps ?? this.dnsIps,
      enabledCookieJar: enabledCookieJar ?? this.enabledCookieJar,
      maxResponseBytes: _mergeResponseLimit(
        this.maxResponseBytes,
        maxResponseBytes,
      ),
    );
  }

  /// 取原有限额与新限额的较小者；任一为 null 时取另一侧。
  static int? _mergeResponseLimit(int? current, int? next) {
    if (current == null) return next;
    if (next == null) return current;
    return current <= next ? current : next;
  }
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

  /// 覆盖写入 Set-Cookie 列表：同名同路径的旧 Cookie 先删除再写入。
  ///
  /// 与 [saveFromResponse] 的合并写入对应 Legado 的 `cookie.setCookie` /
  /// `cookie.replaceCookie` 语义差异；当前实现按「同名 + 同路径（且 domain
  /// 匹配目标 URL）」删除旧记录后写入新值。
  void replaceCookies(String url, List<String> setCookieHeaders);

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
