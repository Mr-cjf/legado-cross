/// Phase 0 MCP 取证工具 `fetch_page` 的实现（匿名页面抓取）。
///
/// 安全边界（SSRF 与数据最小化）：
/// - 仅允许 `http` / `https`；拒绝 userinfo（`user:pass@host`）；拒绝本地服务端口
///   1234 / 1235 / 1236；
/// - 对 URL 主机做 DNS 解析（IP 字面量直接使用），解析出的**每一个** IP 都校验：
///   拒绝 10/8、172.16/12、192.168/16、127/8、169.254/16（含 169.254.169.254 元数据
///   地址）、100.64/10、0.0.0.0/8、::1、fc00::/7、fe80::/10、::ffff:127.0.0.1，
///   以及组播/保留/文档/基准测试等非公网地址；
/// - 重定向手动逐跳跟随（最多 5 跳），每一跳都重新做 URL / DNS / IP / 端口校验，
///   重定向到私网地址返回 `E_SSRF_BLOCKED`；
/// - 每次请求使用独立的 `HttpClient`，不接入 App CookieStore；请求头仅接受受控白名单，
///   拒绝 `Cookie`、`Authorization`、`Host` 等，不携带任何 App Cookie；
/// - 响应流式读取，超过 `maxBytes`（默认且上限 256 KiB）立即取消读取并截断；
/// - 整个抓取（DNS + 所有重定向 + 响应读取）共享同一份超时预算，上限 15 秒；
/// - 默认传输层使用 `HttpClient.connectionFactory` 只连接**已校验的 IP**
///   （TLS 的 SNI 与证书校验仍使用 URL 原主机名），防 DNS rebinding；测试可注入
///   [PageProbeTransport] 与 DNS 解析函数，不依赖真实网络。
///
/// 返回 [PageProbeResult] 为结构化结果；网络/安全/挑战等失败通过 `errorCode` 表达，
/// 不抛出业务异常。错误码：
/// - `E_INVALID_URL`：URL 无法解析、协议不是 http/https 或缺少主机名；
/// - `E_INVALID_ARGUMENT`：method、headers（不在白名单）、body 等参数非法；
/// - `E_SSRF_BLOCKED`：URL userinfo、禁用端口、DNS 解析结果含被禁 IP（含重定向目标）；
/// - `E_REDIRECT_LIMIT`：重定向超过 5 跳；
/// - `E_CHALLENGE_REQUIRED`：403/429/503 且响应体命中 Cloudflare/验证码特征；
/// - `E_CANCELLED`：调用方取消（MCP `notifications/cancelled` 触发）后中止抓取；
/// - `E_FETCH`：DNS 失败、连接失败、超时、读取失败等网络错误。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'html_analyzer.dart';

/// 默认/最大请求超时（秒）。
const int pageProbeDefaultTimeoutSec = 15;
const int pageProbeMaxTimeoutSec = 15;

/// 默认/最大响应字节上限（256 KiB）。
const int pageProbeDefaultMaxBytes = 256 * 1024;
const int pageProbeMaxBytesLimit = 256 * 1024;

/// 最大重定向跳数。
const int pageProbeMaxRedirects = 5;

/// 禁止访问的本地服务端口（Web 1234 / 调试 WS 1235 / MCP 1236）。
const Set<int> pageProbeBlockedPorts = <int>{1234, 1235, 1236};

/// 错误码。
const String pageProbeErrorInvalidUrl = 'E_INVALID_URL';
const String pageProbeErrorInvalidArgument = 'E_INVALID_ARGUMENT';
const String pageProbeErrorSsrfBlocked = 'E_SSRF_BLOCKED';
const String pageProbeErrorRedirectLimit = 'E_REDIRECT_LIMIT';
const String pageProbeErrorChallengeRequired = 'E_CHALLENGE_REQUIRED';
const String pageProbeErrorCancelled = 'E_CANCELLED';
const String pageProbeErrorFetch = 'E_FETCH';

/// 允许调用方传入的请求头白名单（小写）。`Cookie` / `Authorization` / `Host` /
/// 代理相关头等一律拒绝（`E_INVALID_ARGUMENT`）。
const Set<String> pageProbeAllowedHeaders = <String>{
  'accept',
  'accept-language',
  'cache-control',
  'content-type',
  'pragma',
  'referer',
  'user-agent',
  'x-requested-with',
};

/// 默认 User-Agent（与书源 HTTP 客户端一致的固定值，避免暴露 `Dart/<ver>`）。
const String pageProbeDefaultUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

/// `fetch_page` 的结构化结果。
class PageProbeResult {
  const PageProbeResult({
    this.status,
    required this.finalUrl,
    this.redirects = const <String>[],
    this.contentType,
    this.charset,
    this.html,
    this.truncated = false,
    this.errorCode,
    this.errorMessage,
  });

  /// 最终响应状态码；未收到响应时为 null。
  final int? status;

  /// 最终请求地址（成功时）或失败时的当前目标地址。
  final String finalUrl;

  /// 逐跳跟随的重定向目标地址（按顺序）。
  final List<String> redirects;

  /// 响应 `Content-Type` 头原文（可能包含 charset）。
  final String? contentType;

  /// 实际解码使用的字符集名（如 `utf-8`、`gbk`）。
  final String? charset;

  /// 解码后的 HTML（已按 `maxBytes` 截断）；未收到响应时为 null。
  final String? html;

  /// 响应体是否因字节上限被截断。
  final bool truncated;

  /// 错误码；成功时为 null。
  final String? errorCode;

  /// 错误详情（面向调用方的简短说明）；成功时为 null。
  final String? errorMessage;

  /// 是否成功（无错误码）。
  bool get ok => errorCode == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'status': status,
    'finalUrl': finalUrl,
    'redirects': redirects,
    'contentType': contentType,
    'charset': charset,
    'html': html,
    'truncated': truncated,
    'errorCode': errorCode,
    'errorMessage': errorMessage,
  };
}

/// 传输层请求：所有字段均在服务层完成校验/解析后填入。
class PageProbeTransportRequest {
  const PageProbeTransportRequest({
    required this.uri,
    required this.method,
    required this.headers,
    required this.bodyBytes,
    required this.addresses,
    required this.maxBytes,
    required this.timeout,
    this.isCancelled,
  });

  /// 当前跳的目标地址（已通过 SSRF 校验）。
  final Uri uri;

  /// `GET` 或 `POST`（大写）。
  final String method;

  /// 最终请求头（默认头 + 白名单内的用户头）。
  final Map<String, String> headers;

  /// 请求体字节；无请求体时为 null。
  final List<int>? bodyBytes;

  /// 已校验可连接的目标 IP（连接必须固定使用其中之一）。
  final List<InternetAddress> addresses;

  /// 响应字节上限。
  final int maxBytes;

  /// 本次请求的剩余超时预算。
  final Duration timeout;

  /// 取消检查（MCP 取消令牌桥接）；传输层应在等待/读取期间检查并尽快中止。
  final bool Function()? isCancelled;
}

/// 传输层响应：只暴露服务层需要的字段。
class PageProbeTransportResponse {
  const PageProbeTransportResponse({
    required this.statusCode,
    this.contentType,
    this.location,
    this.bodyBytes = const <int>[],
    this.truncated = false,
  });

  final int statusCode;

  /// `Content-Type` 头原文。
  final String? contentType;

  /// `Location` 头原文。
  final String? location;

  /// 响应体字节（不超过请求的 `maxBytes`；服务层还会再做一次防御性截断）。
  final List<int> bodyBytes;

  /// 传输层是否已按上限截断。
  final bool truncated;
}

/// 可替换的传输层；默认实现为 [DartIoPageProbeTransport]。
abstract interface class PageProbeTransport {
  Future<PageProbeTransportResponse> send(PageProbeTransportRequest request);
}

/// DNS 解析函数：返回主机的全部地址（测试可注入，不联网）。
typedef PageProbeDnsLookup = Future<List<InternetAddress>> Function(
  String host,
);

/// SSRF 地址策略（纯函数，便于单测与复用）。
class PageProbeAddressPolicy {
  const PageProbeAddressPolicy._();

  /// 地址是否属于禁止访问的范围（非公网、回环、私网、链路本地、CGNAT、
  /// 未指定、组播/保留、文档/基准测试、IPv6 ULA/链路本地/站点本地/多播等）。
  static bool isBlocked(InternetAddress address) {
    final raw = address.rawAddress;
    if (raw.length == 4) return _isBlockedIpv4(raw[0], raw[1], raw[2], raw[3]);
    if (raw.length == 16) return _isBlockedIpv6(raw);
    return true;
  }

  static bool _isBlockedIpv4(int a, int b, int c, int d) {
    // 0.0.0.0/8（未指定 / “本网络”）
    if (a == 0) return true;
    // 10.0.0.0/8
    if (a == 10) return true;
    // 100.64.0.0/10（CGNAT，共享地址空间）
    if (a == 100 && b >= 64 && b <= 127) return true;
    // 127.0.0.0/8（回环）
    if (a == 127) return true;
    // 169.254.0.0/16（链路本地，含 169.254.169.254 云元数据地址）
    if (a == 169 && b == 254) return true;
    // 172.16.0.0/12
    if (a == 172 && b >= 16 && b <= 31) return true;
    // 192.0.0.0/24（IETF 协议分配）与 192.0.2.0/24（TEST-NET-1）
    if (a == 192 && b == 0 && (c == 0 || c == 2)) return true;
    // 192.88.99.0/24（6to4 中继，已废弃）
    if (a == 192 && b == 88 && c == 99) return true;
    // 192.168.0.0/16
    if (a == 192 && b == 168) return true;
    // 198.18.0.0/15（基准测试）
    if (a == 198 && (b == 18 || b == 19)) return true;
    // 198.51.100.0/24（TEST-NET-2）
    if (a == 198 && b == 51 && c == 100) return true;
    // 203.0.113.0/24（TEST-NET-3）
    if (a == 203 && b == 0 && c == 113) return true;
    // 224.0.0.0/4（组播）、240.0.0.0/4（保留）与 255.255.255.255 广播
    if (a >= 224) return true;
    return false;
  }

  static bool _isBlockedIpv6(List<int> bytes) {
    bool allZero(int start, int end) {
      for (var i = start; i < end; i++) {
        if (bytes[i] != 0) return false;
      }
      return true;
    }

    // ::ffff:0:0/96 IPv4 映射地址：按内嵌 IPv4 校验（::ffff:127.0.0.1 等被拒）
    if (allZero(0, 10) && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isBlockedIpv4(bytes[12], bytes[13], bytes[14], bytes[15]);
    }
    // ::ffff:0:0/96 IPv4-translated 地址（RFC 2765 SIIT）：按内嵌 IPv4 校验
    if (allZero(0, 8) &&
        bytes[8] == 0xff &&
        bytes[9] == 0xff &&
        bytes[10] == 0 &&
        bytes[11] == 0) {
      return _isBlockedIpv4(bytes[12], bytes[13], bytes[14], bytes[15]);
    }
    // ::（未指定）、::1（回环）与 ::a.b.c.d（IPv4 兼容，已废弃）
    if (allZero(0, 12)) return true;
    // 64:ff9b::/96（NAT64）：按内嵌 IPv4 校验
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b &&
        allZero(4, 12)) {
      return _isBlockedIpv4(bytes[12], bytes[13], bytes[14], bytes[15]);
    }
    // fc00::/7（唯一本地地址 ULA）
    if ((bytes[0] & 0xfe) == 0xfc) return true;
    // fe80::/10（链路本地，第二字节高两位为 10）与 fec0::/10（站点本地，已废弃，
    // 高两位为 11）；精确匹配这两个 /10，不误伤 fe40::–fe7f:: 等其它 fe00::/9 地址。
    if (bytes[0] == 0xfe) {
      final topTwo = bytes[1] & 0xc0;
      if (topTwo == 0x80 || topTwo == 0xc0) return true;
    }
    // ff00::/8（组播）
    if (bytes[0] == 0xff) return true;
    // 2001::/32（Teredo）与 2001:db8::/32（文档）
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) return true;
    if (bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return true;
    }
    // 2002::/16（6to4）
    if (bytes[0] == 0x20 && bytes[1] == 0x02) return true;
    // 其余只有 2000::/3 全球单播允许
    return (bytes[0] & 0xe0) != 0x20;
  }
}

/// 默认传输层：`dart:io` `HttpClient`，每个请求独立实例（不共享 Cookie / 连接池）。
class DartIoPageProbeTransport implements PageProbeTransport {
  const DartIoPageProbeTransport();

  @override
  Future<PageProbeTransportResponse> send(
    PageProbeTransportRequest request,
  ) async {
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = request.timeout;
    // 连接固定走服务层校验过的 IP（防 DNS rebinding）；Host、TLS SNI 与证书校验
    // 仍使用 URL 原主机名。
    client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) =>
        _connect(uri, request, proxyHost);
    HttpClientRequest? activeRequest;
    final isCancelled = request.isCancelled;
    Timer? cancelWatch;
    if (isCancelled != null) {
      // 轮询取消信号：取消后立即中止在途请求并关闭客户端，避免最长等满超时。
      cancelWatch = Timer.periodic(const Duration(milliseconds: 20), (_) {
        if (!isCancelled()) return;
        _abort(activeRequest);
        client.close(force: true);
      });
    }
    try {
      if (isCancelled != null && isCancelled()) {
        throw const SocketException('抓取已取消');
      }
      return await _send(client, request, (req) => activeRequest = req).timeout(
        request.timeout,
        onTimeout: () {
          _abort(activeRequest);
          client.close(force: true);
          throw TimeoutException('请求超时（${request.timeout.inSeconds}s）');
        },
      );
    } finally {
      cancelWatch?.cancel();
      client.close(force: true);
    }
  }

  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    PageProbeTransportRequest request,
    String? proxyHost,
  ) async {
    if (proxyHost != null) {
      throw const SocketException('禁止通过代理连接目标主机');
    }
    Object? lastError;
    StackTrace? lastStack;
    for (final address in request.addresses) {
      Socket raw;
      try {
        // Socket.startConnect 的 Future 在**开始连接**时就完成，连接失败发生在
        // task.socket 上；必须 await task.socket 才能捕获失败并回退到下一个地址。
        final task = await Socket.startConnect(address, uri.port);
        raw = await task.socket;
      } catch (error, stackTrace) {
        lastError = error;
        lastStack = stackTrace;
        continue;
      }
      Socket connected = raw;
      if (uri.isScheme('https')) {
        try {
          // SNI 与证书/主机名校验使用 URL 原主机名，绝不放宽。
          connected = await SecureSocket.secure(raw, host: uri.host);
        } catch (error, stackTrace) {
          try {
            raw.destroy();
          } catch (_) {
            // 已销毁时忽略
          }
          lastError = error;
          lastStack = stackTrace;
          continue;
        }
      }
      final socketToClose = connected;
      return ConnectionTask.fromSocket<Socket>(
        Future<Socket>.value(socketToClose),
        () {
          try {
            socketToClose.destroy();
          } catch (_) {
            // 已销毁时忽略
          }
        },
      );
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw const SocketException('没有可连接的目标地址');
  }

  Future<PageProbeTransportResponse> _send(
    HttpClient client,
    PageProbeTransportRequest request,
    void Function(HttpClientRequest request) onRequest,
  ) async {
    final req = await client.openUrl(request.method, request.uri);
    onRequest(req);
    // 重定向由 PageProbeService 逐跳处理并重新校验。
    req.followRedirects = false;
    for (final entry in request.headers.entries) {
      req.headers.set(entry.key, entry.value, preserveHeaderCase: true);
    }
    final body = request.bodyBytes;
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    } else if (request.method == 'POST') {
      req.contentLength = 0;
    }
    final res = await req.close();
    final contentType = res.headers.value(HttpHeaders.contentTypeHeader);
    final location = res.headers.value(HttpHeaders.locationHeader);
    final limited = await _readLimited(
      res,
      request.maxBytes,
      request.isCancelled,
    );
    return PageProbeTransportResponse(
      statusCode: res.statusCode,
      contentType: contentType,
      location: location,
      bodyBytes: limited.bytes,
      truncated: limited.truncated,
    );
  }

  /// 流式读取响应体，最多保留 [maxBytes] 字节；超过后立即取消订阅并标记截断。
  static Future<({List<int> bytes, bool truncated})> _readLimited(
    HttpClientResponse response,
    int maxBytes, [
    bool Function()? isCancelled,
  ]) {
    final completer = Completer<({List<int> bytes, bool truncated})>();
    final builder = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    var received = 0;
    var truncated = false;

    void finish(bool isTruncated) {
      if (completer.isCompleted) return;
      completer.complete((bytes: builder.takeBytes(), truncated: isTruncated));
    }

    subscription = response.listen(
      (chunk) {
        if (isCancelled != null && isCancelled()) {
          final sub = subscription;
          if (sub != null) unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(const SocketException('抓取已取消'));
          }
          return;
        }
        if (truncated) return;
        final remaining = maxBytes - received;
        if (chunk.length <= remaining) {
          builder.add(chunk);
          received += chunk.length;
          return;
        }
        if (remaining > 0) builder.add(chunk.sublist(0, remaining));
        received = maxBytes;
        truncated = true;
        final sub = subscription;
        if (sub != null) unawaited(sub.cancel());
        finish(true);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (completer.isCompleted) return;
        final sub = subscription;
        if (sub != null) unawaited(sub.cancel());
        completer.completeError(error, stackTrace);
      },
      onDone: () {
        finish(truncated);
      },
      cancelOnError: true,
    );
    return completer.future;
  }

  static void _abort(HttpClientRequest? request) {
    if (request == null) return;
    try {
      // 迟到 open 被取消时请求可能尚未 close，先消费 done 的异常再 abort。
      request.done.ignore();
      request.abort();
    } catch (_) {
      // 请求可能已完成/已关闭，忽略
    }
  }
}

/// `fetch_page` 服务：参数校验 → SSRF 逐跳校验 → 抓取 → 截断 → 结构化结果。
class PageProbeService {
  PageProbeService({
    PageProbeTransport? transport,
    PageProbeDnsLookup? dnsLookup,
  }) : _transport = transport ?? const DartIoPageProbeTransport(),
       _dnsLookup = dnsLookup ?? InternetAddress.lookup;

  final PageProbeTransport _transport;
  final PageProbeDnsLookup _dnsLookup;

  /// 匿名抓取一个页面（不携带 App Cookie，不写入任何 Cookie Store）。
  ///
  /// - [method]：仅 `GET` / `POST`（大小写不敏感）；`GET` 不允许携带 [body]。
  /// - [headers]：仅允许 [pageProbeAllowedHeaders] 白名单内的请求头。
  /// - [timeoutSec]：默认 15，clamp 到 1..15（总预算，含 DNS 与所有重定向）。
  /// - [maxBytes]：默认 256 KiB，clamp 到 1..256 KiB。
  ///
  /// 所有可预期失败均以 [PageProbeResult] 的 `errorCode` 返回，不抛出业务异常。
  Future<PageProbeResult> fetchPage({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const <String, String>{},
    String? body,
    int timeoutSec = pageProbeDefaultTimeoutSec,
    int maxBytes = pageProbeDefaultMaxBytes,
    bool Function()? isCancelled,
  }) async {
    final requestUrl = url.trim();
    if (isCancelled != null && isCancelled()) {
      return _cancelled(requestUrl, const <String>[]);
    }
    final normalizedMethod = method.trim().toUpperCase();
    if (normalizedMethod != 'GET' && normalizedMethod != 'POST') {
      return PageProbeResult(
        finalUrl: requestUrl,
        errorCode: pageProbeErrorInvalidArgument,
        errorMessage: 'method 仅支持 GET 或 POST',
      );
    }
    if (normalizedMethod == 'GET' && body != null && body.isNotEmpty) {
      return PageProbeResult(
        finalUrl: requestUrl,
        errorCode: pageProbeErrorInvalidArgument,
        errorMessage: 'GET 请求不支持 body',
      );
    }
    final allowedHeaders = <String, String>{};
    for (final entry in headers.entries) {
      final name = entry.key.trim().toLowerCase();
      if (!pageProbeAllowedHeaders.contains(name)) {
        return PageProbeResult(
          finalUrl: requestUrl,
          errorCode: pageProbeErrorInvalidArgument,
          errorMessage: '请求头不在白名单内：${entry.key.trim()}',
        );
      }
      if (entry.value.contains('\r') || entry.value.contains('\n')) {
        return PageProbeResult(
          finalUrl: requestUrl,
          errorCode: pageProbeErrorInvalidArgument,
          errorMessage: '请求头 $name 的值包含非法换行符',
        );
      }
      allowedHeaders[name] = entry.value;
    }

    final initialUri = Uri.tryParse(requestUrl);
    if (initialUri == null || requestUrl.isEmpty) {
      return PageProbeResult(
        finalUrl: requestUrl,
        errorCode: pageProbeErrorInvalidUrl,
        errorMessage: 'URL 无法解析',
      );
    }
    final effectiveTimeoutSec = timeoutSec.clamp(1, pageProbeMaxTimeoutSec);
    final effectiveMaxBytes = maxBytes.clamp(1, pageProbeMaxBytesLimit);
    final timeout = Duration(seconds: effectiveTimeoutSec);
    final stopwatch = Stopwatch()..start();

    var currentUri = initialUri;
    var currentMethod = normalizedMethod;
    List<int>? currentBody =
        (normalizedMethod == 'POST' && body != null && body.isNotEmpty)
        ? utf8.encode(body)
        : null;
    final redirects = <String>[];

    while (true) {
      final remaining = timeout - stopwatch.elapsed;
      if (isCancelled != null && isCancelled()) {
        return _cancelled(currentUri.toString(), redirects);
      }
      if (remaining <= Duration.zero) {
        return PageProbeResult(
          finalUrl: currentUri.toString(),
          redirects: redirects,
          errorCode: pageProbeErrorFetch,
          errorMessage: '请求超时（${effectiveTimeoutSec}s）',
        );
      }
      final check = await _checkTarget(
        currentUri,
        remaining,
        isCancelled: isCancelled,
      );
      if (isCancelled != null && isCancelled()) {
        return _cancelled(currentUri.toString(), redirects);
      }
      if (!check.isOk) {
        return PageProbeResult(
          finalUrl: currentUri.toString(),
          redirects: redirects,
          errorCode: check.errorCode,
          errorMessage: check.errorMessage,
        );
      }
      final transportRequest = PageProbeTransportRequest(
        uri: currentUri,
        method: currentMethod,
        headers: _buildRequestHeaders(allowedHeaders, currentBody),
        bodyBytes: currentBody,
        addresses: check.addresses,
        maxBytes: effectiveMaxBytes,
        timeout: remaining,
        isCancelled: isCancelled,
      );
      final PageProbeTransportResponse response;
      try {
        response = await _transport.send(transportRequest).timeout(remaining);
      } on TimeoutException {
        if (isCancelled != null && isCancelled()) {
          return _cancelled(currentUri.toString(), redirects);
        }
        return PageProbeResult(
          finalUrl: currentUri.toString(),
          redirects: redirects,
          errorCode: pageProbeErrorFetch,
          errorMessage: '请求超时（${effectiveTimeoutSec}s）',
        );
      } catch (error) {
        if (isCancelled != null && isCancelled()) {
          return _cancelled(currentUri.toString(), redirects);
        }
        return PageProbeResult(
          finalUrl: currentUri.toString(),
          redirects: redirects,
          errorCode: pageProbeErrorFetch,
          errorMessage: '抓取失败：${_describeError(error)}',
        );
      }
      if (isCancelled != null && isCancelled()) {
        return _cancelled(currentUri.toString(), redirects);
      }

      final statusCode = response.statusCode;
      final location = response.location?.trim();
      if (_isRedirectStatus(statusCode) &&
          location != null &&
          location.isNotEmpty) {
        if (redirects.length >= pageProbeMaxRedirects) {
          return PageProbeResult(
            status: statusCode,
            finalUrl: currentUri.toString(),
            redirects: redirects,
            truncated: response.truncated,
            errorCode: pageProbeErrorRedirectLimit,
            errorMessage: '重定向次数超过上限（$pageProbeMaxRedirects 跳）',
          );
        }
        final Uri nextUri;
        try {
          nextUri = currentUri.resolve(location);
        } on FormatException {
          return PageProbeResult(
            status: statusCode,
            finalUrl: currentUri.toString(),
            redirects: redirects,
            errorCode: pageProbeErrorFetch,
            errorMessage: '无法解析重定向地址',
          );
        }
        redirects.add(nextUri.toString());
        // 方法/请求体重写规则：303 一律改 GET（丢弃 body）；301/302 的非 GET
        // 改 GET 并丢弃 body；307/308 保持原方法与 body。下一跳仍会重新校验。
        if (statusCode == HttpStatus.seeOther ||
            ((statusCode == HttpStatus.movedPermanently ||
                    statusCode == HttpStatus.found) &&
                currentMethod != 'GET')) {
          currentMethod = 'GET';
          currentBody = null;
        }
        currentUri = nextUri;
        continue;
      }

      // 防御性截断：即使注入的传输层没有按 maxBytes 限流，也不超过上限。
      final rawBytes = response.bodyBytes;
      final wasTruncated =
          response.truncated || rawBytes.length > effectiveMaxBytes;
      final limitedBytes = rawBytes.length > effectiveMaxBytes
          ? rawBytes.sublist(0, effectiveMaxBytes)
          : rawBytes;
      final decoded = HtmlAnalyzer.decodeHtmlBytes(
        limitedBytes,
        contentType: response.contentType,
      );
      final challenge =
          _isChallengeStatus(statusCode) && _looksLikeChallenge(decoded.text);
      if (challenge) {
        return PageProbeResult(
          status: statusCode,
          finalUrl: currentUri.toString(),
          redirects: redirects,
          contentType: response.contentType,
          charset: decoded.charset,
          html: decoded.text,
          truncated: wasTruncated,
          errorCode: pageProbeErrorChallengeRequired,
          errorMessage: '目标站点要求完成人机验证/挑战（HTTP $statusCode），请人工在浏览器打开，不要绕过',
        );
      }
      return PageProbeResult(
        status: statusCode,
        finalUrl: currentUri.toString(),
        redirects: redirects,
        contentType: response.contentType,
        charset: decoded.charset,
        html: decoded.text,
        truncated: wasTruncated,
      );
    }
  }

  static bool _isRedirectStatus(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  static bool _isChallengeStatus(int statusCode) =>
      statusCode == HttpStatus.forbidden ||
      statusCode == HttpStatus.tooManyRequests ||
      statusCode == HttpStatus.serviceUnavailable;

  /// Cloudflare / 验证码挑战特征（小写匹配）。
  static const List<String> _challengeSignals = <String>[
    'cf-chl',
    'cf_chl',
    '__cf_chl',
    'challenge-platform',
    'cf-browser-verification',
    'just a moment...',
    'just a moment…',
    'captcha',
    'checking your browser',
    'attention required! | cloudflare',
  ];

  static bool _looksLikeChallenge(String text) {
    final haystack = text.toLowerCase();
    for (final signal in _challengeSignals) {
      if (haystack.contains(signal)) return true;
    }
    return false;
  }

  static PageProbeResult _cancelled(String url, List<String> redirects) {
    return PageProbeResult(
      finalUrl: url,
      redirects: redirects,
      errorCode: pageProbeErrorCancelled,
      errorMessage: '抓取已取消',
    );
  }

  Future<_TargetCheck> _checkTarget(
    Uri uri,
    Duration remaining, {
    bool Function()? isCancelled,
  }) async {
    if (isCancelled != null && isCancelled()) {
      return const _TargetCheck.blocked(pageProbeErrorCancelled, '抓取已取消');
    }
    if (!uri.isScheme('http') && !uri.isScheme('https')) {
      return const _TargetCheck.blocked(
        pageProbeErrorInvalidUrl,
        '仅支持 http/https 协议',
      );
    }
    if (uri.host.isEmpty) {
      return const _TargetCheck.blocked(pageProbeErrorInvalidUrl, 'URL 缺少主机名');
    }
    if (uri.userInfo.isNotEmpty) {
      return const _TargetCheck.blocked(
        pageProbeErrorSsrfBlocked,
        'URL 不允许包含用户信息（userinfo）',
      );
    }
    final port = uri.port;
    if (pageProbeBlockedPorts.contains(port)) {
      return _TargetCheck.blocked(
        pageProbeErrorSsrfBlocked,
        '禁止访问本地服务端口 $port',
      );
    }
    final literal = InternetAddress.tryParse(uri.host);
    final List<InternetAddress> addresses;
    if (literal != null) {
      addresses = <InternetAddress>[literal];
    } else {
      if (remaining <= Duration.zero) {
        return const _TargetCheck.blocked(pageProbeErrorFetch, '请求超时');
      }
      try {
        addresses = await _dnsLookup(uri.host).timeout(remaining);
      } on TimeoutException {
        return const _TargetCheck.blocked(pageProbeErrorFetch, 'DNS 解析超时');
      } catch (_) {
        return _TargetCheck.blocked(
          pageProbeErrorFetch,
          'DNS 解析失败：${uri.host}',
        );
      }
      if (addresses.isEmpty) {
        return _TargetCheck.blocked(
          pageProbeErrorFetch,
          'DNS 解析结果为空：${uri.host}',
        );
      }
      if (isCancelled != null && isCancelled()) {
        return const _TargetCheck.blocked(pageProbeErrorCancelled, '抓取已取消');
      }
    }
    for (final address in addresses) {
      if (PageProbeAddressPolicy.isBlocked(address)) {
        return _TargetCheck.blocked(
          pageProbeErrorSsrfBlocked,
          '目标地址被 SSRF 策略拒绝：${address.address}',
        );
      }
    }
    return _TargetCheck.ok(addresses);
  }

  static Map<String, String> _buildRequestHeaders(
    Map<String, String> userHeaders,
    List<int>? bodyBytes,
  ) {
    final headers = <String, String>{
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'User-Agent': pageProbeDefaultUserAgent,
    };
    for (final entry in userHeaders.entries) {
      final lower = entry.key.toLowerCase();
      String? existingKey;
      for (final key in headers.keys) {
        if (key.toLowerCase() == lower) {
          existingKey = key;
          break;
        }
      }
      if (existingKey != null) {
        headers[existingKey] = entry.value;
      } else {
        headers[entry.key] = entry.value;
      }
    }
    final hasContentType = userHeaders.keys.any(
      (key) => key.toLowerCase() == 'content-type',
    );
    if (bodyBytes != null && bodyBytes.isNotEmpty && !hasContentType) {
      headers['Content-Type'] =
          'application/x-www-form-urlencoded; charset=utf-8';
    }
    return headers;
  }

  static String _describeError(Object error) {
    if (error is SocketException) {
      final detail = error.osError?.message ?? error.message;
      return detail.isEmpty ? '网络连接失败' : detail;
    }
    if (error is HttpException) {
      return error.message.isEmpty ? 'HTTP 请求失败' : error.message;
    }
    if (error is HandshakeException) {
      return 'TLS 握手失败';
    }
    if (error is TimeoutException) {
      return '请求超时';
    }
    return error.toString();
  }
}

class _TargetCheck {
  const _TargetCheck.ok(this.addresses) : errorCode = null, errorMessage = null;

  const _TargetCheck.blocked(this.errorCode, this.errorMessage)
    : addresses = const <InternetAddress>[];

  final String? errorCode;
  final String? errorMessage;
  final List<InternetAddress> addresses;

  bool get isOk => errorCode == null;
}
