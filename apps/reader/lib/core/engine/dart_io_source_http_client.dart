import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';

import '../contracts/source_http_client.dart';
import 'charset_decoder.dart';
import 'js_http_bridge.dart' show JsHttpBridgeException;

/// 基于 `dart:io HttpClient` 的书源 HTTP 客户端实现。
///
/// 已支持：
/// - 自定义方法/请求头、文本与二进制请求体（`bodyBytes` 优先于 `body`）
/// - 字符集解码（显式 > 响应头 > BOM > meta > UTF-8）、超时、`close()`
/// - 手动逐跳跟随重定向（最多 [_maxRedirects] 次）；逐跳收集
///   `Set-Cookie`，最终响应的 `setCookieHeaders` 包含链路各跳的 `Set-Cookie`；
///   [SourceRequest.enabledCookieJar] 为 `true` 时写入 [cookieStore]，
///   为 `false` 时仍附加 [cookieStore] 中已保存的 Cookie 但不保存新响应
/// - HTTP 代理（[SourceRequest.proxy]）：明文 HTTP 代理，HTTPS 目标经
///   `CONNECT` 隧道转发并仍按目标域名校验证书
/// - 指定解析 IP（[SourceRequest.dnsIp]）：直连该 IP，Host 头与 TLS
///   SNI/证书校验仍使用 URL 原域名
/// - 请求级响应字节上限（[SourceRequest.maxResponseBytes]）：流式接收时累计
///   字节，超限立即取消订阅并报 `response_too_large` 资源诊断，不先拼完整
///   响应
///
/// 明确拒绝（抛错而非静默降级）：
/// - `socks*://` 代理、`https://` 代理：dart:io `HttpClient` 原生不支持，
///   抛 [UnsupportedError]
/// - `proxy` 与 `dnsIp` 同时指定：互斥，抛 [ArgumentError]
/// - 无法解析的代理地址、非 IP 的 `dnsIp`：抛 [ArgumentError]
/// - `maxResponseBytes` 非正：抛 [ArgumentError]，不允许退化为无限制
/// - 重定向次数超过 [_maxRedirects]：抛 [RedirectException]
///
/// 平台说明：[SourceRequest.dnsIp] 基于 dart:io 公共能力
/// `HttpClient.connectionFactory` 与 `Socket.startConnect`，Android / iOS /
/// Windows / macOS / Linux 均可用，未使用平台专属 API；HarmonyOS 沿用
/// dart:io 实现。
class DartIoSourceHttpClient implements SourceHttpClient {
  DartIoSourceHttpClient({HttpClient? httpClient, this.cookieStore})
    : _client = httpClient ?? HttpClient();

  final HttpClient _client;

  /// 可选 Cookie 存储；非空时自动附加 Cookie 请求头，并在
  /// [SourceRequest.enabledCookieJar] 为 `true` 时保存响应 Set-Cookie。
  final CookieStore? cookieStore;

  static const int _maxRedirects = 5;

  static const Set<String> _restrictedHeaders = <String>{
    'content-length',
    'host',
    'transfer-encoding',
    'connection',
  };

  /// 跨源重定向时剥离的敏感请求头。
  static const Set<String> _sensitiveHeaders = <String>{
    'authorization',
    'www-authenticate',
    'proxy-authorization',
    'proxy-authenticate',
    'cookie',
    'cookie2',
  };

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final stopwatch = Stopwatch()..start();
    final byteLimit = _resolveByteLimit(request.maxResponseBytes);
    final proxyDirective = _buildProxyDirective(request.proxy);
    final dnsIp = _normalizeDnsIp(request.dnsIp);
    if (proxyDirective != null && dnsIp != null) {
      throw ArgumentError('proxy 与 dnsIp 互斥，不能同时指定');
    }

    HttpClient? ephemeral;
    if (proxyDirective != null) {
      ephemeral = HttpClient()..findProxy = (_) => proxyDirective;
    } else if (dnsIp != null) {
      final address = _parseIpLiteral(dnsIp);
      ephemeral = HttpClient()
        ..findProxy = (_) {
          return 'DIRECT';
        }
        ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
          return _connectViaIp(address, uri);
        };
    }
    final client = ephemeral ?? _client;
    HttpClientRequest? httpReq;
    var timedOut = false;

    try {
      return await _run(
        request,
        client,
        stopwatch,
        byteLimit: byteLimit,
        onRequest: (req) => httpReq = req,
        isCancelled: () => timedOut,
      ).timeout(
        request.timeout,
        onTimeout: () {
          // 先标记本次请求已超时并中止当前请求，防止迟到的 openUrl
          // 继续写入请求体或向源站发起新请求。
          timedOut = true;
          _safeAbort(httpReq);
          return Future<SourceResponse>.error(
            TimeoutException('请求超时（${request.timeout.inMilliseconds}ms）'),
          );
        },
      );
    } on TimeoutException {
      _safeAbort(httpReq);
      final uri = Uri.tryParse(request.url);
      final target = uri == null
          ? request.url
          : '${uri.host}${uri.path.isEmpty ? '/' : uri.path}';
      throw TimeoutException(
        '请求超时（${request.timeout.inMilliseconds}ms）: $target',
      );
    } catch (_) {
      _safeAbort(httpReq);
      rethrow;
    } finally {
      ephemeral?.close(force: true);
    }
  }

  @override
  void close() {
    _client.close(force: true);
  }

  Future<SourceResponse> _run(
    SourceRequest request,
    HttpClient client,
    Stopwatch stopwatch, {
    required int? byteLimit,
    required void Function(HttpClientRequest request) onRequest,
    required bool Function() isCancelled,
  }) async {
    final collectedSetCookies = <String>[];
    var currentUri = Uri.parse(request.url);
    var currentUrl = request.url;
    var currentMethod = request.method;
    var currentBody = request.body;
    var currentBodyBytes = request.bodyBytes;
    var currentHeaders = Map<String, String>.from(request.headers);
    var followedRedirects = 0;

    void checkCancelled(HttpClientRequest? req) {
      if (!isCancelled()) return;
      _safeAbort(req);
      throw TimeoutException('请求超时，已取消后续请求');
    }

    while (true) {
      // 每次发起新请求前检查：超时后不再进入下一跳。
      checkCancelled(null);
      final req = await client.openUrl(currentMethod, currentUri);
      // 迟到的 openUrl 结果只能中止，不能继续设置请求头/写请求体/close。
      checkCancelled(req);
      onRequest(req);
      // 重定向由本实现手动逐跳处理，以便收集链路中间响应的 Set-Cookie。
      req.followRedirects = false;

      // 请求头
      String? manualCookie;
      for (final entry in currentHeaders.entries) {
        final name = entry.key;
        final lower = name.toLowerCase();
        if (lower == 'cookie') {
          manualCookie = entry.value;
          continue;
        }
        if (_restrictedHeaders.contains(lower)) continue;
        req.headers.set(name, entry.value, preserveHeaderCase: true);
      }

      // Cookie 注入（请求头中的手动 Cookie 与 CookieStore 合并）
      final mergedCookie = _mergeCookies(
        manualCookie,
        cookieStore?.getCookieHeader(currentUrl),
      );
      if (mergedCookie != null) {
        req.headers.set(HttpHeaders.cookieHeader, mergedCookie);
      }

      checkCancelled(req);
      // 请求体（bodyBytes 优先于 body，与契约一致）
      if (currentBodyBytes != null) {
        req.contentLength = currentBodyBytes.length;
        req.add(currentBodyBytes);
      } else if (currentBody != null) {
        final bytes = _encodeBody(currentBody, request.charset);
        req.contentLength = bytes.length;
        req.add(bytes);
        _applyBodyCharset(req, request.charset);
      } else if (_methodAllowsBody(currentMethod)) {
        req.contentLength = 0;
      }

      checkCancelled(req);
      final res = await req.close();
      // close 返回期间若已超时，不再消费响应或写 CookieStore。
      checkCancelled(req);

      // 逐跳收集 Set-Cookie（含中间跳与最终响应）；仅书源开关为 true 时
      // 写入 CookieStore。false 不阻止附带 CookieStore 中已保存的 Cookie。
      final hopSetCookies = res.headers['set-cookie'] ?? const <String>[];
      if (hopSetCookies.isNotEmpty) {
        collectedSetCookies.addAll(hopSetCookies);
        if (request.enabledCookieJar) {
          cookieStore?.saveFromResponse(currentUrl, hopSetCookies);
        }
      }

      final location = res.headers.value(HttpHeaders.locationHeader)?.trim();
      if (request.followRedirects &&
          location != null &&
          location.isNotEmpty &&
          _isRedirectResponse(currentMethod, res.statusCode)) {
        checkCancelled(req);
        await res.drain<void>();
        if (followedRedirects >= _maxRedirects) {
          throw RedirectException(
            '重定向次数超过上限（$_maxRedirects 次）',
            const <RedirectInfo>[],
          );
        }
        followedRedirects++;

        final Uri nextUri;
        try {
          nextUri = currentUri.resolve(location);
        } on FormatException {
          throw RedirectException(
            '无法解析重定向地址: $location',
            const <RedirectInfo>[],
          );
        }
        if (!nextUri.isScheme('http') && !nextUri.isScheme('https')) {
          throw RedirectException(
            '不支持的重定向协议: ${nextUri.scheme}',
            const <RedirectInfo>[],
          );
        }

        final status = res.statusCode;
        final methodUpper = currentMethod.toUpperCase();
        if (status == HttpStatus.seeOther && methodUpper != 'HEAD') {
          currentMethod = 'GET';
        }
        // 301/302/303 不再重发请求体；307/308 保留方法与请求体。
        if (status != HttpStatus.temporaryRedirect &&
            status != HttpStatus.permanentRedirect) {
          currentBody = null;
          currentBodyBytes = null;
        }
        // 跨源重定向时剥离敏感请求头。
        if (!_sameOrigin(currentUri, nextUri)) {
          currentHeaders = <String, String>{
            for (final entry in currentHeaders.entries)
              if (!_sensitiveHeaders.contains(entry.key.toLowerCase()))
                entry.key: entry.value,
          };
        }

        checkCancelled(req);
        currentUri = nextUri;
        currentUrl = nextUri.toString();
        continue;
      }

      checkCancelled(req);
      final bytes = await _readLimitedBody(res, byteLimit);
      stopwatch.stop();

      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        if (name.toLowerCase() == 'set-cookie') return;
        headers[name] = values.join(', ');
      });
      final contentType = res.headers.contentType?.toString();
      final decoded = CharsetDecoder.decode(
        bytes,
        explicitCharset: request.charset,
        contentType: contentType,
      );

      return SourceResponse(
        url: currentUrl,
        statusCode: res.statusCode,
        body: decoded.text,
        headers: headers,
        setCookieHeaders: collectedSetCookies,
        contentType: contentType,
        charset: decoded.charset,
        bodyBytes: bytes,
        duration: stopwatch.elapsed,
      );
    }
  }

  /// 解析请求级响应字节上限。
  ///
  /// `null` 表示不额外限制（保持既有默认行为）；非正值不是“放宽限制”的写法，
  /// 一律明确拒绝，避免 `0`/负数被当成无限制而静默失去上限。
  static int? _resolveByteLimit(int? raw) {
    if (raw == null) return null;
    if (raw <= 0) {
      throw ArgumentError.value(raw, 'maxResponseBytes', '必须是正整数；null 表示不额外限制');
    }
    return raw;
  }

  /// 流式累计响应字节；超过 [limit] 时立即取消订阅并报资源诊断。
  ///
  /// 不把完整响应先拼进内存再判断：一旦累计字节超过上限，立刻
  /// `cancel()` 底层订阅，丢弃已收数据并抛出 [SourceResponseLimitException]
  /// （诊断码沿用既有 `response_too_large`）。[limit] 为 null 时不设上限，
  /// 行为与改动前一致。
  static Future<Uint8List> _readLimitedBody(
    HttpClientResponse res,
    int? limit,
  ) {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    var receivedBytes = 0;

    void cancelSubscription() {
      final sub = subscription;
      if (sub != null) unawaited(sub.cancel());
    }

    void fail(Object error) {
      cancelSubscription();
      if (!completer.isCompleted) {
        // 超限后已收数据不再保留，避免内存继续增长。
        builder.clear();
        completer.completeError(error);
      }
    }

    subscription = res.listen(
      (chunk) {
        receivedBytes += chunk.length;
        if (limit != null && receivedBytes > limit) {
          fail(
            SourceResponseLimitException(
              limit: limit,
              receivedBytes: receivedBytes,
            ),
          );
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        cancelSubscription();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );
    return completer.future;
  }

  static void _safeAbort(HttpClientRequest? req) {
    if (req == null) return;
    try {
      // 迟到 open 被取消时 req 尚未 close，先消费 done 的异常再 abort。
      req.done.ignore();
      req.abort();
    } catch (_) {
      // 请求可能已结束，忽略
    }
  }

  static String? _mergeCookies(String? manual, String? fromStore) {
    final hasManual = manual != null && manual.isNotEmpty;
    final hasStore = fromStore != null && fromStore.isNotEmpty;
    if (hasManual && hasStore) return '$manual; $fromStore';
    if (hasManual) return manual;
    if (hasStore) return fromStore;
    return null;
  }

  /// 与 dart:io 自动重定向一致的可跟随判定：
  /// GET/HEAD 跟随 301/302/303/307/308；POST 仅跟随 303（转为 GET）。
  static bool _isRedirectResponse(String method, int statusCode) {
    final m = method.toUpperCase();
    if (m == 'GET' || m == 'HEAD') {
      return statusCode == HttpStatus.movedPermanently ||
          statusCode == HttpStatus.found ||
          statusCode == HttpStatus.seeOther ||
          statusCode == HttpStatus.temporaryRedirect ||
          statusCode == HttpStatus.permanentRedirect;
    }
    if (m == 'POST') {
      return statusCode == HttpStatus.seeOther;
    }
    return false;
  }

  static bool _sameOrigin(Uri a, Uri b) =>
      a.scheme == b.scheme && a.host == b.host && a.port == b.port;

  /// 将 `proxy` 解析为 `HttpClient.findProxy` 指令（如 `PROXY host:port`）。
  ///
  /// 支持 `http://host:port`、`host:port`（端口默认 80）及
  /// `http://user:password@host:port`；其他协议抛 [UnsupportedError]。
  static String? _buildProxyDirective(String? rawProxy) {
    final trimmed = rawProxy?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;

    var text = trimmed;
    if (!text.contains('://')) {
      text = 'http://$text';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      throw ArgumentError.value(rawProxy, 'proxy', '无法解析代理地址');
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme.startsWith('socks')) {
      throw UnsupportedError('不支持 SOCKS 代理（${uri.scheme}），请使用 HTTP 代理');
    }
    if (scheme == 'https') {
      throw UnsupportedError('不支持到代理服务器的 HTTPS（TLS）连接，请使用 HTTP 代理');
    }
    if (scheme != 'http') {
      throw UnsupportedError('不支持的代理协议: ${uri.scheme}');
    }
    final port = uri.hasPort ? uri.port : 80;
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    final userInfo = uri.userInfo;
    if (userInfo.isEmpty) {
      return 'PROXY $host:$port';
    }
    final colon = userInfo.indexOf(':');
    if (colon <= 0 || colon == userInfo.length - 1) {
      throw ArgumentError.value(rawProxy, 'proxy', '代理认证需要 user:password 格式');
    }
    return 'PROXY $userInfo@$host:$port';
  }

  static String? _normalizeDnsIp(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    return value;
  }

  static InternetAddress _parseIpLiteral(String value) {
    var text = value;
    if (text.startsWith('[') && text.endsWith(']')) {
      text = text.substring(1, text.length - 1);
    }
    final address = InternetAddress.tryParse(text);
    if (address == null) {
      throw ArgumentError.value(value, 'dnsIp', '需要合法的 IP 地址');
    }
    return address;
  }

  /// 直连指定 IP；HTTPS 目标在此完成 TLS 握手，SNI 与证书校验使用原域名。
  static Future<ConnectionTask<Socket>> _connectViaIp(
    InternetAddress address,
    Uri uri,
  ) {
    final port = uri.port;
    return Socket.startConnect(address, port).then((task) {
      if (!uri.isScheme('https')) return task;
      final secure = task.socket.then<Socket>(
        (socket) => SecureSocket.secure(socket, host: uri.host),
      );
      return ConnectionTask.fromSocket<Socket>(secure, task.cancel);
    });
  }

  static bool _methodAllowsBody(String method) {
    final m = method.toUpperCase();
    return m == 'POST' || m == 'PUT' || m == 'PATCH';
  }

  static List<int> _encodeBody(String body, String? charset) {
    final name = charset?.trim().toLowerCase();
    if (name == null || name.isEmpty || name == 'utf-8' || name == 'utf8') {
      return utf8.encode(body);
    }
    try {
      final encoding = Charset.getByName(name);
      if (encoding != null) return encoding.encode(body);
    } catch (_) {
      // 回退 UTF-8
    }
    return utf8.encode(body);
  }

  static void _applyBodyCharset(HttpClientRequest req, String? charset) {
    if (charset == null || charset.trim().isEmpty) return;
    final contentType = req.headers.contentType;
    if (contentType == null) return;
    if (contentType.parameters.containsKey('charset')) return;
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      '$contentType; charset=${charset.trim()}',
    );
  }
}

/// 响应体超过 [SourceRequest.maxResponseBytes] 时的资源诊断。
///
/// 诊断码沿用既有 JS 桥的 `response_too_large`，并实现
/// [JsHttpBridgeException] 的隐式接口：JsHttpBridge 中
/// `on JsHttpBridgeException rethrow` 分支会原样上抛本异常，诊断码不会被
/// 改写成 `transport_failed`。只暴露上限与已收字节数，不含 URL 或响应内容。
class SourceResponseLimitException implements JsHttpBridgeException {
  const SourceResponseLimitException({
    required this.limit,
    required this.receivedBytes,
  });

  @override
  final String code = 'response_too_large';

  /// 允许的最大响应字节数。
  final int limit;

  /// 已累计收到的字节数（触发时已严格大于 [limit]）。
  final int receivedBytes;

  @override
  String toString() =>
      'SourceResponseLimitException($code, limit=$limit, '
      'received=$receivedBytes)';
}
